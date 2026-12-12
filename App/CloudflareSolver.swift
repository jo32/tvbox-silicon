#if os(macOS) || os(iOS)

import TVCore
import WebKit

/// Earns Cloudflare clearances for Python sources (TVCore `CloudflareRelay`). The check page loads out of sight in
/// the sniffer's stage, where most checks pass by themselves within a second or two. A check that wants the viewer
/// (a "Verify you are human" box) comes forward after a few seconds in the sniffer's Cloudflare window; closing that
/// window gives up, and so does a check that hasn't passed after 55 seconds: within the Mac's 60-second source
/// request, so the window never outlasts the request that opened it. Closing the window also quiets later checks
/// for a while (#6118): a search hitting mirror after mirror popped the white page up again seconds after each
/// close, so while quiet a check that can't pass out of sight simply fails instead of coming forward.
final class WKCloudflareSolver: CloudflareSolving {
    func solve(url: URL, userAgent: String) async -> CloudflareClearance? {
        let box = CloudflareCheckBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    let check = CloudflareCheck(url: url, userAgent: userAgent) { continuation.resume(returning: $0) }
                    check.start()
                    // Cancellation can land before the check exists; then it is cancelled as soon as it does,
                    // instead of running out its 55 seconds for a request nobody waits on (#5086).
                    if box.set(check) { check.cancel() }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

/// Hands the check to the cancellation handler, which can fire before the check exists or after it has ended.
private final class CloudflareCheckBox: @unchecked Sendable {
    private let lock = NSLock()
    private var check: CloudflareCheck?
    private var cancelled = false

    /// Records the check; true when cancellation already arrived and the caller must cancel it now.
    func set(_ check: CloudflareCheck) -> Bool {
        lock.lock(); defer { lock.unlock() }
        self.check = check
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; let check = self.check; lock.unlock()
        if let check { Task { @MainActor in check.cancel() } }
    }
}

@MainActor
private final class CloudflareCheck {
    /// One check at a time (#5086): the window a check comes forward in can only be answered once anyway, and a
    /// pile of hidden web views running out their 55 seconds helps no source. Later checks wait in `waiting`,
    /// unloaded and without a stage window, in the order they arrived.
    private static var running: [CloudflareCheck] = []
    private static var waiting: [CloudflareCheck] = []
    /// Until when checks stay out of sight because the viewer closed a check window (#6118). One close covers the
    /// burst of mirrors a search works through; after it, a check may come forward again, so a later deliberate
    /// retry isn't locked out for the session.
    private static var quietUntil: Date?
    private static let quietFor: TimeInterval = 10 * 60
    private static let tick: UInt64 = 500_000_000
    /// Ticks out of sight before a check that is still showing comes forward, and before giving up.
    private static let hiddenTicks = 12, totalTicks = 110

    private let url: URL
    private let host: String
    private let userAgent: String
    /// Made in `begin`, so a check waiting its turn holds no web view at all.
    private var webView: WKWebView?
    private var stage: SniffStage?
    private var challenge: SniffChallenge?
    private var finish: ((CloudflareClearance?) -> Void)?
    private var clock: Task<Void, Never>?

    init(url: URL, userAgent: String, finish: @escaping (CloudflareClearance?) -> Void) {
        self.url = url
        host = url.host?.lowercased() ?? ""
        self.userAgent = userAgent
        self.finish = finish
    }

    func start() {
        if Self.running.isEmpty { begin() } else { Self.waiting.append(self) }
    }

    /// Cancelling ends the check as closing its window does: no clearance, and the next check takes its place.
    func cancel() { end(nil) }

    private func begin() {
        Self.running.append(self)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = userAgent
        self.webView = webView
        let stage = SniffStage()
        self.stage = stage
        stage.attach(webView)
        webView.load(URLRequest(url: url))
        clock = Task { [weak self] in
            for tick in 1...Self.totalTicks {
                try? await Task.sleep(nanoseconds: Self.tick)
                guard let self, self.finish != nil else { return }
                if let clearance = await self.clearance() { return self.end(clearance) }
                if tick == Self.hiddenTicks { await self.comeForward() }
            }
            self?.end(nil)
        }
    }

    /// The site's cookies once Cloudflare has set `cf_clearance` for it.
    private func clearance() async -> CloudflareClearance? {
        guard let webView else { return nil }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let site = cookies.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return host == domain.lowercased() || host.hasSuffix("." + domain.lowercased())
        }
        guard let pass = site.first(where: { $0.name == "cf_clearance" }) else { return nil }
        let domain = pass.domain.hasPrefix(".") ? String(pass.domain.dropFirst()) : pass.domain
        var values: [String: String] = [:]
        for cookie in site { values[cookie.name] = cookie.value }
        return CloudflareClearance(domain: domain.lowercased(), cookies: values, userAgent: webView.customUserAgent ?? CloudflareRelay.userAgent,
                                   expires: pass.expiresDate ?? Date().addingTimeInterval(30 * 60))
    }

    /// Shows the check when it is still on screen; a page that isn't a check by now won't give a clearance. While
    /// quiet after the viewer closed a window, a check still showing fails here instead of coming forward: it had
    /// its seconds out of sight, and one that wants the viewer won't pass without them (#6118).
    private func comeForward() async {
        guard let webView else { return }
        let script = "!!(window._cf_chl_opt || document.querySelector('#challenge-form, #challenge-stage, .cf-turnstile, [name=\"cf-turnstile-response\"]'))"
        let checking = (try? await webView.evaluateJavaScript(script)) as? Bool ?? false
        guard finish != nil else { return }
        guard checking else { return end(nil) }
        if let quietUntil = Self.quietUntil, quietUntil > Date() { return end(nil) }
        // `onClose` fires only when the viewer closes the window themselves, never on `dismiss`.
        challenge = SniffChallenge(webView: webView) { [weak self] in
            Self.quietUntil = Date().addingTimeInterval(Self.quietFor)
            self?.end(nil)
        }
    }

    private func end(_ result: CloudflareClearance?) {
        guard let finish else { return }
        self.finish = nil
        clock?.cancel()
        clock = nil
        challenge?.dismiss()
        challenge = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        stage?.close()
        stage = nil
        let wasRunning = Self.running.contains { $0 === self }
        Self.running.removeAll { $0 === self }
        Self.waiting.removeAll { $0 === self }
        // Only a running check frees the place; a waiting one that is cancelled leaves the queue as it was.
        if wasRunning, let next = Self.waiting.first {
            Self.waiting.removeFirst()
            next.begin()
        }
        finish(result)
    }
}

#endif

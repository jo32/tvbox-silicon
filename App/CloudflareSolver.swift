#if os(macOS) || os(iOS)

import TVCore
import WebKit

/// Earns Cloudflare clearances for Python sources (TVCore `CloudflareRelay`). The check page loads out of sight in
/// the sniffer's stage, where most checks pass by themselves within a second or two. A check that wants the viewer
/// (a "Verify you are human" box) comes forward after a few seconds in the sniffer's Cloudflare window; closing that
/// window gives up, and so does a check that hasn't passed after 55 seconds: within the Mac's 60-second source
/// request, so the window never outlasts the request that opened it. A site whose window the viewer closed twice in a
/// few minutes is offered a mute (`CloudflareMuteOffer`, #6118); while muted, its checks fail out of sight.
/// A global search's checks never come forward at all (#8126): they pass out of sight or fail there. Neither does any
/// check while Show Cloudflare Checks is off in Settings (`CloudflareCheckWindows`).
final class WKCloudflareSolver: CloudflareSolving {
    func solve(url: URL, userAgent: String, present: Bool) async -> CloudflareClearance? {
        let box = CloudflareCheckBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { @MainActor in
                    let check = CloudflareCheck(url: url, userAgent: userAgent, present: present) { continuation.resume(returning: $0) }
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
    /// The sites whose check windows the viewer muted, and how often each one's window was closed lately (#6118).
    private static var mutes = CloudflareCheckMutes()
    private static let tick: UInt64 = 500_000_000
    /// Ticks out of sight before a check that is still showing comes forward, and before giving up.
    private static let hiddenTicks = 12, totalTicks = 110

    private let url: URL
    private let host: String
    private let userAgent: String
    /// Whether the window may come forward. A global search's checks may not (#8126).
    private let present: Bool
    /// Made in `begin`, so a check waiting its turn holds no web view at all.
    private var webView: WKWebView?
    private var stage: SniffStage?
    private var challenge: SniffChallenge?
    private var finish: ((CloudflareClearance?) -> Void)?
    private var clock: Task<Void, Never>?

    init(url: URL, userAgent: String, present: Bool, finish: @escaping (CloudflareClearance?) -> Void) {
        self.url = url
        host = url.host?.lowercased() ?? ""
        self.userAgent = userAgent
        self.present = present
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

    /// Shows the check when it is still on screen; a page that isn't a check by now won't give a clearance.
    /// A global search's check never shows (#8126): by now it has had its out-of-sight chance, so it fails here
    /// and that source simply has no answer for this search.
    private func comeForward() async {
        guard present, CloudflareCheckWindows.shown else { return end(nil) }
        guard let webView else { return }
        let script = "!!(window._cf_chl_opt || document.querySelector('#challenge-form, #challenge-stage, .cf-turnstile, [name=\"cf-turnstile-response\"]'))"
        let checking = (try? await webView.evaluateJavaScript(script)) as? Bool ?? false
        guard finish != nil else { return }
        guard checking else { return end(nil) }
        // A site the viewer muted: its check fails here instead of coming forward; other sites' still come forward.
        guard !Self.mutes.isMuted(host) else { return end(nil) }
        challenge = SniffChallenge(webView: webView) { [weak self] in self?.closedByViewer() }
    }

    /// The viewer closed the window: the check gives up, and a site whose window keeps coming back after being closed
    /// is offered a mute (a search working through a source's pages asked again and again, #6118).
    private func closedByViewer() {
        let host = host
        end(nil)
        guard Self.mutes.closed(host) else { return }
        CloudflareMuteOffer.present(site: CloudflareCheckMutes.site(host)) { duration in
            if let duration { Self.mutes.mute(host, for: duration) }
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

/// Asks whether to mute a site's Cloudflare check windows for a while, after the viewer closed them twice in a few
/// minutes (#6118): Mute for 10 Minutes, Mute for 1 Hour, or Don't Mute. `choose` gets the duration, or nil.
/// Its own alert-level window on iPhone and iPad, as the check window is, so it shows over whatever page is open;
/// a sheet on the Mac's main window, else a dialog of its own. Apple TV has no check windows (no WebKit).
@MainActor
enum CloudflareMuteOffer {
    private static func title(_ site: String) -> String { L10n.text("Mute checks from “%@”?", site) }
    private static var message: String {
        L10n.text("Its human check came up again. While muted, its check windows stay hidden and sources on that site may not load.")
    }
    #if os(iOS)
    private static var window: UIWindow?
    #endif

    static func present(site: String, choose: @escaping (TimeInterval?) -> Void) {
        let titles = [L10n.text("Mute for 10 Minutes"), L10n.text("Mute for 1 Hour")]
        #if os(macOS)
        let alert = NSAlert()
        alert.messageText = title(site)
        alert.informativeText = message
        for title in titles { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: L10n.text("Don't Mute"))
        func answer(_ response: NSApplication.ModalResponse) {
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            choose(CloudflareCheckMutes.durations.indices.contains(index) ? CloudflareCheckMutes.durations[index] : nil)
        }
        if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            alert.beginSheetModal(for: window, completionHandler: answer)
        } else {
            answer(alert.runModal())
        }
        #else
        guard window == nil, let scene = UIApplication.shared.appWindowScene else { return choose(nil) }
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.windowLevel = .alert
        window.makeKeyAndVisible()
        Self.window = window
        let alert = UIAlertController(title: title(site), message: message, preferredStyle: .alert)
        func finish(_ duration: TimeInterval?) {
            Self.window?.isHidden = true
            Self.window = nil
            choose(duration)
        }
        for (title, duration) in zip(titles, CloudflareCheckMutes.durations) {
            alert.addAction(UIAlertAction(title: title, style: .default) { _ in finish(duration) })
        }
        alert.addAction(UIAlertAction(title: L10n.text("Don't Mute"), style: .cancel) { _ in finish(nil) })
        root.present(alert, animated: true)
        #endif
    }
}

#endif

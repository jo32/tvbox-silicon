#if os(macOS) || os(iOS)

import TVCore
import WebKit

/// Earns Cloudflare clearances for Python sources (TVCore `CloudflareRelay`). The check page loads out of sight in
/// the sniffer's stage, where most checks pass by themselves within a second or two. A check that wants the viewer
/// (a "Verify you are human" box) comes forward after a few seconds in the sniffer's Cloudflare window; closing that
/// window gives up, and so does a check that hasn't passed after 55 seconds: within the Mac's 60-second source
/// request, so the window never outlasts the request that opened it.
final class WKCloudflareSolver: CloudflareSolving {
    func solve(url: URL, userAgent: String) async -> CloudflareClearance? {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                CloudflareCheck(url: url, userAgent: userAgent) { continuation.resume(returning: $0) }.start()
            }
        }
    }
}

@MainActor
private final class CloudflareCheck {
    private static var running: [CloudflareCheck] = []
    private static let tick: UInt64 = 500_000_000
    /// Ticks out of sight before a check that is still showing comes forward, and before giving up.
    private static let hiddenTicks = 12, totalTicks = 110

    private let url: URL
    private let host: String
    private let webView: WKWebView
    private let stage = SniffStage()
    private var challenge: SniffChallenge?
    private var finish: ((CloudflareClearance?) -> Void)?
    private var clock: Task<Void, Never>?

    init(url: URL, userAgent: String, finish: @escaping (CloudflareClearance?) -> Void) {
        self.url = url
        host = url.host?.lowercased() ?? ""
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = userAgent
        self.finish = finish
    }

    func start() {
        Self.running.append(self)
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
    private func comeForward() async {
        let script = "!!(window._cf_chl_opt || document.querySelector('#challenge-form, #challenge-stage, .cf-turnstile, [name=\"cf-turnstile-response\"]'))"
        let checking = (try? await webView.evaluateJavaScript(script)) as? Bool ?? false
        guard finish != nil else { return }
        guard checking else { return end(nil) }
        challenge = SniffChallenge(webView: webView) { [weak self] in self?.end(nil) }
    }

    private func end(_ result: CloudflareClearance?) {
        guard let finish else { return }
        self.finish = nil
        clock?.cancel()
        challenge?.dismiss()
        challenge = nil
        webView.stopLoading()
        webView.removeFromSuperview()
        stage.close()
        Self.running.removeAll { $0 === self }
        finish(result)
    }
}

#endif

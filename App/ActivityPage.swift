import os
import SwiftUI
import TVCore
#if !os(tvOS)
import WebKit
#endif

// Tabs the website adds (`tabs` in website/public/festivals.json): the viewer's Year in Review, which is the app's own page
// (RecapViews.swift; RecapTV.swift on Apple TV, which has only this one), or an activity: one web page, which can ask the app who is signed in (Docs/DEVELOPMENT.md, "Website tabs").

extension AppSection {
    /// The slots the website's tabs fill, in the feed's order.
    static let activities: [AppSection] = [.activity1, .activity2, .activity3]
    /// The tabs in those slots, which `Festivals` sets; here so a section can name and draw itself anywhere.
    static let shownActivities = OSAllocatedUnfairLock<[FestivalFeed.WebTab]>(initialState: [])
    var activity: FestivalFeed.WebTab? {
        guard let slot = Self.activities.firstIndex(of: self) else { return nil }
        return Self.shownActivities.withLock { $0.indices.contains(slot) ? $0[slot] : nil }
    }
    /// A website tab's symbol, Kubai artwork and colour, by the feed's `icon`.
    var activityLook: (symbol: String, kubai: String, tint: Color) {
        switch activity?.icon {
        case "calendar": ("calendar", "k-calendar-red", Color(red: 0.93, green: 0.27, blue: 0.27))
        case "star": ("star.fill", "k-star-amber", Brand.amber)
        case "party": ("party.popper.fill", "k-party-popper-amber", Brand.amber)
        case "gift": ("gift.fill", "k-gift-red", Color(red: 0.90, green: 0.22, blue: 0.27))
        case "megaphone": ("megaphone.fill", "k-megaphone-orange", Color(red: 1.0, green: 0.60, blue: 0.20))
        default: ("sparkles", "k-sparkles-indigo", Color(red: 0.39, green: 0.40, blue: 0.95))
        }
    }
}

/// The page of the website tab in `section`.
struct ActivitySectionPage: View {
    let section: AppSection
    var body: some View {
        #if os(tvOS)
        if let activity = Festivals.shared.activity(in: section) {
            RecapTVPage().id(activity.id).onAppear { Festivals.shared.markOpened(activity) }
        } else {
            Color.clear.screenBackdrop()
        }
        #else
        if let activity = Festivals.shared.activity(in: section) {
            Group {
                if activity.isYearInReview {
                    RecapEditor(request: RecapRequest(kind: .year, year: RecapStore.tabYear), tab: activity.title.text())
                } else {
                    ActivityPage(activity: activity)
                }
            }
            .id(activity.id).onAppear { Festivals.shared.markOpened(activity) }
        } else {
            // Only for the moment the tab ends.
            Color.clear.screenBackdrop()
        }
        #endif
    }
}

#if !os(tvOS)
private struct ActivityPage: View {
    let activity: FestivalFeed.WebTab
    @State private var loading = true
    @State private var failure: String?
    @State private var attempt = 0
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            if let address = activity.address(local: Festivals.shared.testsLocally) {
                ActivityWebView(activity: activity, address: address, user: ActivityUser.current, loading: $loading, failure: $failure,
                                open: { openURL($0) }, signIn: { openRoute?(Route { AnyView(AccountView()) }) })
                    .id(attempt)
                    // Nothing of an empty web view shows, which would flash white in Dark Mode.
                    .opacity(failure == nil && !loading ? 1 : 0)
                    .ignoresSafeArea(edges: .bottom)
            }
            if let failure {
                ContentUnavailableView {
                    Label(activity.title.text(), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button(L10n.text("Try Again")) { self.failure = nil; loading = true; attempt += 1 }.buttonStyle(.bordered)
                }
            } else if loading {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackdrop()
        .musicPlayerInset()
        .screenTitle(activity.title.text())
    }
}

/// What a page may learn about who is signed in: what others already see of them, whether they are Pro, and the
/// server's signature over who they are, for the website's server to check. Never the session token, an email address
/// or a Telegram account.
struct ActivityUser: Equatable {
    var id: String?
    var name: String
    var avatar: String?
    var tier: String
    var proof: Account.Entitlement?

    @MainActor static var current: ActivityUser? {
        let store = AccountStore.shared
        guard let account = store.account else { return nil }
        return ActivityUser(id: account.social?.id, name: account.name, avatar: account.social?.avatar?.absoluteString,
                            tier: store.isPro ? "pro" : store.isCore ? "core" : "member", proof: account.entitlement)
    }
    var message: [String: Any] {
        var message: [String: Any] = ["name": name, "tier": tier]
        message["id"] = id
        message["avatar"] = avatar
        if let proof { message["proof"] = ["payload": proof.payload, "signature": proof.signature] }
        return message
    }
}

#if os(macOS)
private typealias WebViewRepresentable = NSViewRepresentable
#else
private typealias WebViewRepresentable = UIViewRepresentable
#endif

private struct ActivityWebView: WebViewRepresentable {
    let activity: FestivalFeed.WebTab
    let address: URL
    let user: ActivityUser?
    @Binding var loading: Bool
    @Binding var failure: String?
    let open: (URL) -> Void
    let signIn: () -> Void

    static let channel = "yingxia"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func make(_ context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: Self.channel)
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        #if DEBUG
        view.isInspectable = true
        #endif
        view.load(URLRequest(url: address))
        return view
    }
    /// Signing in or out while the page is open tells it to ask again.
    private func update(_ view: WKWebView, _ context: Context) {
        let changed = context.coordinator.parent.user != user
        context.coordinator.parent = self
        if changed { view.evaluateJavaScript("window.dispatchEvent(new Event('yingxiauser'))", completionHandler: nil) }
    }
    private static func dismantle(_ view: WKWebView) {
        view.stopLoading()
        view.configuration.userContentController.removeAllScriptMessageHandlers()
    }
    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { make(context) }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context) }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
    #else
    func makeUIView(context: Context) -> WKWebView { make(context) }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context) }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { dismantle(view) }
    #endif

    /// `window.yingxia`, for the page. It only carries questions: who is signed in is answered by `Coordinator`, which
    /// checks who asks, so nothing about the person is in the page until then.
    @MainActor private static var script: String {
        let build = MessageFeed.Build.app()
        let app: [String: Any] = ["platform": build.platform, "version": build.version, "build": build.number, "language": L10n.resolvedLanguage(nil)]
        let json = (try? JSONSerialization.data(withJSONObject: app)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        (function () {
          var ask = function (type, more) { return window.webkit.messageHandlers.\(channel).postMessage(Object.assign({ type: type }, more)); };
          Object.defineProperty(window, "yingxia", { value: Object.freeze({
            app: Object.freeze(\(json)),
            user: function () { return ask("user"); },
            signIn: function () { return ask("signIn"); },
            open: function (url) { return ask("open", { url: String(url) }); }
          }) });
        })();
        """
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
        var parent: ActivityWebView
        init(_ parent: ActivityWebView) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            let origin = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, origin.host == parent.address.host(), origin.protocol == parent.address.scheme,
                  let body = message.body as? [String: Any], let type = body["type"] as? String else { return replyHandler(nil, "refused") }
            switch type {
            case "user":
                guard parent.activity.mayAskWho(scheme: origin.protocol, host: origin.host, port: origin.port, local: Festivals.shared.testsLocally)
                else { return replyHandler(nil, "refused") }
                // The account as it is now, not as the view last drew it. Null: nobody is signed in.
                replyHandler(ActivityUser.current?.message ?? NSNull(), nil)
            case "signIn":
                parent.signIn()
                replyHandler(true, nil)
            case "open":
                guard let url = (body["url"] as? String).flatMap(URL.init(string:)), url.scheme?.lowercased() == "https" else { return replyHandler(nil, "refused") }
                parent.open(url)
                replyHandler(true, nil)
            default:
                replyHandler(nil, "unknown")
            }
        }

        /// The tab stays on its own site: links elsewhere open in the browser, and only over https.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url else { return decisionHandler(.allow) }
            if action.targetFrame != nil, url.scheme == parent.address.scheme, url.host() == parent.address.host() { return decisionHandler(.allow) }
            if url.scheme?.lowercased() == "https", action.navigationType == .linkActivated || action.targetFrame == nil { parent.open(url) }
            decisionHandler(.cancel)
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
        private func failed(_ error: Error) {
            parent.loading = false
            // A page that moves on before it finished loading, or a link this tab doesn't follow, isn't a failure.
            let error = error as NSError
            if (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
            parent.failure = error.localizedDescription
        }
    }
}
#endif

#if os(iOS)
import SwiftUI
import WebKit

/// A recap's page. With `film`, the app draws the 3D scenes of its film (App/RecapFilm.swift) under the page, which is
/// clear there and keeps the words, the buttons, the scrolling and the trailers.
struct RecapWebView: UIViewRepresentable {
    let address: URL
    var film = false
    @Binding var loading: Bool
    @Binding var failure: String?
    let open: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // The page leaves out its own bar and its invitation to get the app where it finds this.
        configuration.userContentController.addUserScript(WKUserScript(source: "window.yingxia = Object.freeze({\(film ? "film: 1" : "")});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if film { configuration.userContentController.add(Messages(context.coordinator), name: "film") }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isOpaque = false
        view.backgroundColor = film ? .clear : .black
        #if DEBUG
        view.isInspectable = true
        #endif
        let stage = UIView()
        stage.backgroundColor = .black
        view.frame = stage.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        stage.addSubview(view)
        context.coordinator.web = view
        view.load(URLRequest(url: address))
        return stage
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.web?.stopLoading()
        coordinator.web?.configuration.userContentController.removeAllScriptMessageHandlers()
        coordinator.endFilm()
    }

    /// The page's controller would otherwise keep the coordinator, and through it the page.
    private final class Messages: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?
        init(_ coordinator: Coordinator) { self.coordinator = coordinator }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            coordinator?.film(body)
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: RecapWebView
        weak var web: WKWebView?
        private var film: RecapFilmView?
        init(_ parent: RecapWebView) { self.parent = parent }

        /// The page's film begins, or it says where everything in it is now.
        func film(_ message: [String: Any]) {
            if let shot = message["draw"] as? String {
                film?.draw(shot)
                // The last scene leaves with the page.
                film?.transform = CGAffineTransform(translationX: 0, y: message["rise"] as? Double ?? 0)
            }
            guard let data = message["open"] as? String, let web, let stage = web.superview, let address = web.url else { return }
            endFilm()
            let view = RecapFilmView(frame: stage.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.failed = { [weak self] _ in self?.drawInPage() }
            stage.insertSubview(view, belowSubview: web)
            film = view
            view.open(data, from: address)
        }
        func endFilm() {
            film?.close()
            film?.removeFromSuperview()
            film = nil
        }
        /// The app can't draw it after all: the same page again, drawing its film itself.
        private func drawInPage() {
            endFilm()
            guard let web else { return }
            let scripts = web.configuration.userContentController
            scripts.removeAllScriptMessageHandlers()
            scripts.removeAllUserScripts()
            scripts.addUserScript(WKUserScript(source: "window.yingxia = Object.freeze({});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
            web.reload()
        }

        /// Titles on the page link to TMDB; those open in the browser, and the recap stays.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url, action.targetFrame == nil || url.host() != parent.address.host() else { return decisionHandler(.allow) }
            if url.scheme == "https", action.navigationType == .linkActivated { parent.open(url) }
            decisionHandler(.cancel)
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.loading = false
            parent.failure = error.localizedDescription
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { endFilm(); webView.reload() }
    }
}
#elseif os(macOS)
import SwiftUI
import WebKit

/// A recap's page in the Mac's window. The page draws its own film, as in Safari.
struct RecapWebView: NSViewRepresentable {
    let address: URL
    var film = false
    @Binding var loading: Bool
    @Binding var failure: String?
    let open: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The page leaves out its own bar and its invitation to get the app where it finds this.
        configuration.userContentController.addUserScript(WKUserScript(source: "window.yingxia = Object.freeze({});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .black
        #if DEBUG
        view.isInspectable = true
        #endif
        view.load(URLRequest(url: address))
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.parent = self }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) { view.stopLoading() }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: RecapWebView
        init(_ parent: RecapWebView) { self.parent = parent }

        /// Titles on the page link to TMDB; those open in the browser, and the recap stays.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            guard action.targetFrame?.isMainFrame != false, let url = action.request.url, action.targetFrame == nil || url.host() != parent.address.host() else { return decisionHandler(.allow) }
            if url.scheme == "https", action.navigationType == .linkActivated { parent.open(url) }
            decisionHandler(.cancel)
        }
        /// Shown as soon as it starts to draw, as on iPhone: finishing waits for every picture and trailer on it (#10340).
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // The arrow keys move through the film without a click on it first.
            webView.window?.makeFirstResponder(webView)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
        private func failed(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            parent.loading = false
            parent.failure = error.localizedDescription
        }
    }
}
#endif

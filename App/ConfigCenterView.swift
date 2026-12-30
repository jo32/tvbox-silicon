#if os(macOS)
import SwiftUI
import TVCore
import WebKit

/// A source's config center (`ConfigCenter`), opened in the app on the Mac. The source serves it from inside the app,
/// so it stays available even when it only answers on loopback. `address` asks the source for it again in case the
/// bundle chose a new port.
struct ConfigCenterView: View {
    let onDriveOrder: ((SourceDriveOrder) -> Void)?
    let address: () async -> URL?

    init(onDriveOrder: ((SourceDriveOrder) -> Void)? = nil, address: @escaping () async -> URL?) {
        self.onDriveOrder = onDriveOrder
        self.address = address
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    @State private var page: URL?
    @State private var error: String?
    @State private var loading = true
    /// The page's address, shown above it (#3458): the page can be any the source names, or one it links to.
    @State private var shown: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let shown {
                    Label(ConfigCenter.shown(shown), systemImage: shown.scheme == "https" ? "lock.fill" : "network")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .accessibilityIdentifier("configCenter.address")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(Brand.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                }
                ConfigCenterBrowser(webView: webView, error: $error, loading: $loading, shown: $shown)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) { if loading { ProgressView().padding(12) } }
            }
            .navigationTitle(L10n.text("Config Center"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } }
                if let onDriveOrder {
                    ToolbarItem(placement: .automatic) {
                        ImportDriveOrder(webView: webView, page: page, save: onDriveOrder)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await open(reload: true) } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel(L10n.text("Refresh"))
                }
            }
        }
        .frame(minWidth: 900, idealWidth: 1100, minHeight: 680, idealHeight: 800)
        .task { await open(reload: true) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await open(reload: false) } } }
    }

    private func open(reload: Bool) async {
        guard let fresh = await address() else {
            loading = false
            error = L10n.text("The plugin returned no content. Try another source.")
            return
        }
        guard let page, var current = webView.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              current.host == fresh.host() else {
            let first = page == nil
            self.page = fresh
            if reload || first { webView.load(URLRequest(url: fresh)) }
            return
        }
        guard current.port == page.port else {
            self.page = fresh
            if reload { webView.load(URLRequest(url: fresh)) }
            return
        }
        let moved = page.port != fresh.port
        current.port = fresh.port
        self.page = fresh
        if moved, let url = current.url { webView.load(URLRequest(url: url)) } else if reload { webView.reload() }
    }
}

private struct ConfigCenterBrowser: NSViewRepresentable {
    let webView: WKWebView
    @Binding var error: String?
    @Binding var loading: Bool
    @Binding var shown: URL?

    func makeCoordinator() -> Coordinator { Coordinator(error: $error, loading: $loading, shown: $shown) }
    func makeNSView(context: Context) -> WKWebView {
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        return webView
    }
    func updateNSView(_ view: WKWebView, context: Context) {}

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var error: String?
        @Binding var loading: Bool
        @Binding var shown: URL?
        init(error: Binding<String?>, loading: Binding<Bool>, shown: Binding<URL?>) {
            _error = error; _loading = loading; _shown = shown
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true; error = nil }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { shown = webView.url }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false; shown = webView.url }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError failure: Error) { failed(failure) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError failure: Error) { failed(failure) }
        private func failed(_ failure: Error) {
            loading = false
            let code = (failure as NSError).code, domain = (failure as NSError).domain
            if (domain == NSURLErrorDomain && code == NSURLErrorCancelled) || (domain == "WebKitErrorDomain" && code == 102) { return }
            error = failure.localizedDescription
        }

        /// Wex's config center redirects to the plugin's proxy at this device's network address, where nothing listens:
        /// the proxy only answers on loopback (#360).
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url,
               let local = ConfigCenter.local(url), local != url {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: local))
                return
            }
            decisionHandler(.allow)
        }

        /// Links that open a new window open here.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        // A web view shows no alert, confirm or prompt of its own; config pages ask with them ("确定删除？").
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
            ask(message, on: webView, confirm: false, input: false) { _ in completionHandler() }
        }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
            ask(message, on: webView, confirm: true, input: false) { answer in completionHandler(answer != nil) }
        }
        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
            ask(prompt, on: webView, confirm: true, input: true, defaultText: defaultText, completionHandler: completionHandler)
        }

        private func ask(_ message: String, on webView: WKWebView, confirm: Bool, input: Bool,
                         defaultText: String? = nil, completionHandler: @escaping @MainActor (String?) -> Void) {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: L10n.text("OK"))
            if confirm { alert.addButton(withTitle: L10n.text("Cancel")) }
            var field: NSTextField?
            if input {
                let text = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
                text.stringValue = defaultText ?? ""
                field = text
                alert.accessoryView = text
            }
            let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
                if confirm && response != .alertFirstButtonReturn { completionHandler(nil); return }
                completionHandler(input ? (field?.stringValue ?? "") : "")
            }
            if let window = webView.window {
                Task { @MainActor in
                    let response = await alert.beginSheetModal(for: window)
                    finish(response)
                }
            } else {
                Task { @MainActor in finish(alert.runModal()) }
            }
        }
    }
}
#endif

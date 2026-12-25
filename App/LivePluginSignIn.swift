import SwiftUI
import TVCore
#if !os(tvOS)
import WebKit
#endif

/// A live plugin's account, on its page in Settings › Live Plugins: signed in or not, signing in on the
/// platform's own web page (iPhone, iPad, Mac), pasting a cookie (any device, the only way on Apple TV),
/// and signing out. The cookie stays in the Keychain; the plugin gets it only on requests to its own sites.
struct LivePluginAccountSection: View {
    let plugin: LivePlugins.Installed
    @State private var signedIn = false
    @State private var flow: LivePluginLoginFlow?
    @State private var checking = false
    /// What `validateCredential` said about the saved cookie: nil until asked, or when the plugin can't tell.
    @State private var valid: Bool?
    @State private var webSignIn = false
    @State private var qr: LivePluginQRPlan?
    @State private var qrSignIn = false
    /// The plugin signs in with a code entered on the platform's page (Twitch).
    @State private var device = false
    @State private var deviceSignIn = false

    // Shown only for plugins with an account (`LivePluginPage` decides): this view's `.task` reads the sign-ins,
    // and a view that hid itself until they were read never ran it, so Douyu's sign-in never showed.
    var body: some View {
        #if os(tvOS)
        hosting(content)
        #else
        content
        #endif
    }

    /// What the section listens to and presents, on one view of it. On the Section itself, a form hands these to every row:
    /// each opened a sign-in page of its own, and each checked and saved its own cookies (#9221).
    private func hosting(_ view: some View) -> some View {
        view
            .task { await refresh(check: true) }
            .onReceive(NotificationCenter.default.publisher(for: LivePluginAccounts.changed).receive(on: RunLoop.main)) { note in
                if note.object as? String == plugin.pluginId { Task { await refresh(check: true) } }
            }
            #if !os(tvOS)
            .sheet(isPresented: $webSignIn) {
                if let flow { LivePluginWebSignIn(plugin: plugin, flow: flow) }
            }
            .sheet(isPresented: $qrSignIn) {
                if let qr { LivePluginQRPage(plugin: plugin, plan: qr) }
            }
            .sheet(isPresented: $deviceSignIn) { LivePluginDevicePage(plugin: plugin) }
            #endif
    }

    private var status: String {
        guard signedIn else { return L10n.text("Not Signed In") }
        if checking { return L10n.text("Checking…") }
        return valid == false ? L10n.text("Sign-In Expired") : L10n.text("Signed In")
    }

    private var footer: String {
        [flow?.hint, L10n.text("Some platforms show more, or better quality, once you sign in. The sign-in stays on this device.")]
            .compactMap { $0 }.joined(separator: "\n")
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        TVSettingsSection(title: L10n.text("Account"), footer: footer) {
            TVSettingsRowLabel(title: L10n.text("Status"), value: status, warning: valid == false) { EmptyView() }
            if let qr { TVSettingsLink(title: L10n.text("Sign In by QR Code")) { LivePluginQRPage(plugin: plugin, plan: qr) } }
            if device { TVSettingsLink(title: signedIn ? L10n.text("Sign In Again") : L10n.text("Sign In")) { LivePluginDevicePage(plugin: plugin) } }
            // A device-code platform has no cookie to paste.
            if !device { TVSettingsLink(title: L10n.text("Paste a Cookie")) { LivePluginCookiePage(plugin: plugin) } }
            if signedIn { TVSettingsAction(title: L10n.text("Sign Out"), destructive: true) { LivePluginAccounts.signOut(plugin.pluginId) } }
        }
        #else
        Section {
            hosting(LabeledContent {
                Text(status).foregroundStyle(valid == false ? Brand.amber : .secondary)
            } label: {
                FormLabel(symbol: signedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle",
                          tint: valid == false ? Brand.amber : signedIn ? .green : .gray, title: L10n.text("Status"))
            })
            if flow != nil {
                SettingsActionRow(symbol: "person.crop.circle", title: signedIn ? L10n.text("Sign In Again") : L10n.text("Sign In")) { webSignIn = true }
            }
            if qr != nil {
                SettingsActionRow(symbol: "qrcode", title: L10n.text("Sign In by QR Code")) { qrSignIn = true }
            }
            if device {
                SettingsActionRow(symbol: "person.crop.circle", title: signedIn ? L10n.text("Sign In Again") : L10n.text("Sign In")) { deviceSignIn = true }
            } else {
                RouteLink { LivePluginCookiePage(plugin: plugin) } label: { FormLabel(symbol: "key.fill", tint: .orange, title: L10n.text("Paste a Cookie")) }
            }
            if signedIn {
                SettingsActionRow(symbol: "rectangle.portrait.and.arrow.right", title: L10n.text("Sign Out"), destructive: true) {
                    LivePluginAccounts.signOut(plugin.pluginId)
                }
            }
        } header: {
            Text(L10n.text("Account"))
        } footer: {
            Text(footer)
        }
        #endif
    }

    private func refresh(check: Bool) async {
        signedIn = LivePluginAccounts.isSignedIn(plugin.pluginId)
        if flow == nil { flow = await LivePlugins.shared.loginFlow(plugin.pluginId) }
        if qr == nil { qr = await LivePlugins.shared.qrLogin(plugin.pluginId) }
        if !device { device = await LivePlugins.shared.signsInByDeviceCode(plugin.pluginId) }
        guard check, signedIn else { valid = nil; return }
        checking = true
        valid = await LivePlugins.shared.checkSignIn(plugin.pluginId)
        checking = false
    }
}

/// A cookie copied from a signed-in browser, for platforms (and devices) without a web sign-in here.
struct LivePluginCookiePage: View {
    let plugin: LivePlugins.Installed
    @Environment(\.dismiss) private var dismiss
    @State private var cookie = ""

    private var trimmed: String { cookie.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static var note: String { L10n.text("In a browser signed in to the platform, copy the Cookie header of one of its requests and paste it here.") }

    var body: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "key", title: L10n.text("Paste a Cookie"), subtitle: plugin.name) {
            TVSettingsSection(footer: Self.note) {
                TVSettingsField(title: L10n.text("Cookie"), text: $cookie)
                TVSettingsAction(title: L10n.text("Save")) { save() }.disabled(trimmed.isEmpty)
            }
        }
        #else
        Form {
            Section {
                TextField(L10n.text("Cookie"), text: $cookie, prompt: Text("name=value; name2=value2"), axis: .vertical)
                    .lineLimit(3...8)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SettingsActionRow(symbol: "checkmark.circle.fill", tint: .green, title: L10n.text("Save")) { save() }.disabled(trimmed.isEmpty)
            } footer: {
                Text(Self.note)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L10n.text("Paste a Cookie"))
        #endif
    }

    private func save() {
        // People paste the whole header line too.
        var value = trimmed
        if value.lowercased().hasPrefix("cookie:") { value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        LivePluginAccounts.setCookie(plugin.pluginId, value)
        dismiss()
    }
}

#if !os(tvOS)
/// Signs in on the platform's own page in a private web view, and keeps its cookies once they show a sign-in
/// (`loginFlow.authSignalCookies`). The sheet closes by itself then.
struct LivePluginWebSignIn: View {
    let plugin: LivePlugins.Installed
    let flow: LivePluginLoginFlow
    @Environment(\.dismiss) private var dismiss
    @State private var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        #if os(iOS)
        configuration.ignoresViewportScaleLimits = true
        #endif
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    @State private var loading = true

    var body: some View {
        NavigationStack {
            LivePluginBrowser(webView: webView, flow: flow, loading: $loading)
                .overlay(alignment: .top) { if loading { ProgressView().padding(12) } }
                .navigationTitle(L10n.text("Sign In to %@", plugin.name))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 720, minHeight: 600, idealHeight: 760)
        #endif
        .task { await watch() }
    }

    /// Checks the page's cookies every second until they show a sign-in. A page can give every visitor a cookie the plugin
    /// takes for a sign-in, before anyone has signed in: when the plugin says the cookies don't sign in, the page stays
    /// open until they change (#9221).
    private func watch() async {
        var refused: String?
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(refused == nil ? 1 : 2))
            let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
            guard !Task.isCancelled, let header = flow.header(from: cookies) else { continue }
            let shown = flow.signature(of: cookies)
            guard shown != refused else { continue }
            // On its own task: closing the page mid-check must not leave cookies nobody has vouched for.
            let id = plugin.pluginId
            guard await Task(operation: { await LivePlugins.shared.keepSignIn(id, cookie: header) }).value else {
                refused = shown
                Diagnostics.shared.record(.info, "plugins", "\(id) page's cookies are not a sign-in yet (\(cookies.count) cookies)")
                continue
            }
            Diagnostics.shared.record(.info, "plugins", "\(id) signed in on its page (\(cookies.count) cookies)")
            dismiss()
            return
        }
    }
}

#if os(iOS)
private typealias Representable = UIViewRepresentable
#else
private typealias Representable = NSViewRepresentable
#endif

private struct LivePluginBrowser: Representable {
    let webView: WKWebView
    let flow: LivePluginLoginFlow
    @Binding var loading: Bool

    func makeCoordinator() -> Coordinator { Coordinator(loading: $loading) }
    #if os(iOS)
    func makeUIView(context: Context) -> WKWebView { make(context) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    #else
    func makeNSView(context: Context) -> WKWebView { make(context) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    #endif

    private func make(_ context: Context) -> WKWebView {
        if let agent = flow.userAgent, !agent.isEmpty { webView.customUserAgent = agent }
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.load(URLRequest(url: flow.page))
        return webView
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        @Binding var loading: Bool
        init(loading: Binding<Bool>) { _loading = loading }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            // The pages offer to open their own apps (bilibili://, kwai://); signing in stays here.
            if let scheme = navigationAction.request.url?.scheme?.lowercased(), !["http", "https", "about", "blob", "data", "javascript"].contains(scheme) {
                return decisionHandler(.cancel)
            }
            decisionHandler(.allow)
        }
        /// Sign-in pop-ups (QR codes, third-party accounts) open in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false }
    }
}
#endif

import SwiftUI
import TVCore
#if os(macOS)
import WebKit

struct CloudDriveView: View {
    @Environment(Store.self) private var store
    @State private var accounts = CloudDriveAccounts()
    @State private var login: CloudProvider?
    /// Baidu and Aliyun sign in with a code to scan, as on Apple TV.
    @State private var scan: CloudProvider?
    /// Xunlei signs in with a code texted to the phone.
    @State private var texting = false
    @State private var notice: String?
    @State private var error: String?
    @State private var saving = false
    @State private var showsManual = false
    /// The drive whose saved sign-in it refused, opened from that drive's page (#8208): its row says so and offers Sign In
    /// Again, which replaces the sign-in without signing out first. Cleared once a new one is saved.
    @State private var expired: CloudProvider?
    init(expired: CloudProvider? = nil) { _expired = State(initialValue: expired) }
    var body: some View {
        SettingsPage(title: L10n.text("Cloud Drive Accounts"), symbol: "externaldrive") {
            SettingsGroup(footer: store.extrasUnlocked ? L10n.text("Sign in to Quark and UC on their official page, and to Baidu and Aliyun by scanning a code with their phone app. Yingxia stores the login on this Mac and supplies it to the plugins you run.")
                            : L10n.text("Sign in to Quark and UC on their official page. Yingxia stores the login on this Mac.")) {
                ForEach(CloudProvider.shown(store)) { provider in
                    let signedIn = provider.isSignedIn(accounts)
                    let stale = signedIn && provider == expired
                    SettingsRow(symbol: provider.symbol, tint: provider.tint, title: provider.name,
                                subtitle: stale ? L10n.text("Sign-In Expired") : L10n.text(signedIn ? "Signed In" : "Not Signed In")) {
                        if stale {
                            Button(L10n.text("Sign In Again")) { signIn(provider) }.settingsButton(prominent: true)
                        } else if signedIn {
                            Button(L10n.text("Sign Out")) {
                                provider.clear(&accounts)
                                EmbeddedJarHost.forgetPluginSignIns(provider.pluginFiles)
                                save()
                            }.settingsButton()
                        } else {
                            Button(L10n.text("Sign In")) { signIn(provider) }.settingsButton(prominent: true)
                        }
                    }
                }
            }
            DriveTVSignInGroup(accounts: accounts)
            DriveAccessGroup()
            if CloudProvider.baidu.isSignedIn(accounts) { BaiduQualityGroup() }
            if store.extrasUnlocked {
            SettingsGroup(title: L10n.text("Advanced"),
                          footer: L10n.text("You can also paste existing credentials. They are stored locally and supplied to the subscription plugins you run. Saving restarts plugin sessions.")) {
                DisclosureGroup(isExpanded: $showsManual) {
                    SecureField(L10n.text("Quark Cookie"), text: $accounts.quarkCookie)
                    SecureField(L10n.text("Quark Mobile Ticket (optional)"), text: Binding(get: { accounts.quarkServiceTicket ?? "" }, set: { accounts.quarkServiceTicket = $0.isEmpty ? nil : $0 }))
                    SecureField(L10n.text("UC Cookie"), text: $accounts.ucCookie)
                    SecureField(L10n.text("UC Token (optional)"), text: $accounts.ucToken)
                    SecureField(L10n.text("Aliyun Refresh Token"), text: $accounts.token)
                    SecureField(L10n.text("Baidu Cookie (BDUSS, STOKEN)"), text: Binding(get: { accounts.baiduCookie ?? "" }, set: { accounts.baiduCookie = $0.isEmpty ? nil : $0 }))
                    SecureField(L10n.text("115 Cookie (UID, CID, SEID)"), text: Binding(get: { accounts.pan115Cookie ?? "" }, set: { accounts.pan115Cookie = $0.isEmpty ? nil : $0 }))
                    HStack { Spacer(); Button(L10n.text("Save Accounts")) { save() }.settingsButton(prominent: true).disabled(saving) }
                } label: {
                    FormLabel(symbol: "key.fill", tint: .orange, title: L10n.text("Paste Credentials Manually"))
                }
            }
            }
            if let notice { Label(notice, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green) }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose) }
        }
        .task { do { accounts = try CloudDriveAccounts.load() } catch { self.error = error.localizedDescription } }
        .sheet(item: $login) { provider in
            CloudLoginView(provider: provider) { cookie, ticket in
                try await provider.saveLogin(cookie, ticket: ticket)
                accounts = (try? CloudDriveAccounts.load()) ?? accounts
                notice = L10n.text("Accounts saved. Retry the video source.")
                error = nil
                if expired == provider { expired = nil }
            }
        }
        .sheet(item: $scan) { provider in
            CloudCodeSignIn(provider: provider) {
                accounts = (try? CloudDriveAccounts.load()) ?? accounts
                if expired == provider { expired = nil }
                save()
            }
        }
        .sheet(isPresented: $texting) {
            XunleiSignInView {
                accounts = (try? CloudDriveAccounts.load()) ?? accounts
                notice = L10n.text("Accounts saved. Retry the video source.")
                error = nil
                if expired == .xunlei { expired = nil }
            }
        }
    }
    private func signIn(_ provider: CloudProvider) {
        if provider == .xunlei { texting = true } else if provider.signsInOnWeb { login = provider } else { scan = provider }
    }
    private func save() {
        saving = true; notice = nil; error = nil
        Task {
            defer { saving = false }
            do {
                try accounts.save()
                await LocalJarHost.shared.reloadCloudAccounts()
                await EmbeddedJarHost.shared.reloadCloudAccounts()
                notice = L10n.text("Accounts saved. Retry the video source.")
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct CloudLoginView: View {
    let provider: CloudProvider
    /// Cookie text, and Quark's approved sign-in ticket when the page opened one.
    let save: (String, String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var webView: PageFittingWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return PageFittingWebView(frame: .zero, configuration: configuration)
    }()
    @State private var error: String?
    @State private var loading = true
    @State private var saving = false
    /// Quark's approved sign-in ticket. FTY's player needs the mobile ticket derived from it.
    @State private var ticket: String?
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: provider.symbol)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(provider.tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider == .yun139 ? L10n.text("Sign In to %@", provider.name) : L10n.text(provider == .quark ? "Sign In to Quark" : "Sign In to UC")).font(.headline)
                    Text(provider.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                }
                if loading {
                    ProgressView().appControlSize(.small).padding(.leading, 4)
                    ElapsedTime().font(.caption)
                }
                Spacer()
                Button { error = nil; loading = true; ticket = nil; webView.load(URLRequest(url: provider.url)) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .settingsButton().help(L10n.text("Retry")).accessibilityLabel(L10n.text("Retry"))
                Button(L10n.text("Cancel")) { dismiss() }.settingsButton().keyboardShortcut(.cancelAction)
                Button(L10n.text("Save Login")) { Task { await commit() } }
                .settingsButton(prominent: true).keyboardShortcut(.defaultAction).disabled(saving)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Brand.amber)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider()
            CloudLoginBrowser(webView: webView, provider: provider, error: $error, loading: $loading, ticket: $ticket)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // The drive's page is a desktop site: the sheet opens at 900 × 680 and can be made bigger (#498).
        .frame(minWidth: 640, idealWidth: 900, maxWidth: .infinity, minHeight: 480, idealHeight: 680, maxHeight: .infinity)
        .background { ResizableSheet(size: CGSize(width: 900, height: 680)) }
    }

    /// Saves once the page has a drive cookie. Quark also waits briefly for the sign-in ticket the page
    /// sends in the background. Without it the cookie still saves; only FTY asks to sign in again.
    private func commit() async {
        saving = true
        defer { saving = false }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let now = Date()
        let selected = cookies.filter { cookie in
            let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return (domain == provider.domain || domain.hasSuffix("." + provider.domain)) && (cookie.expiresDate == nil || cookie.expiresDate! > now)
        }
        if provider == .yun139 {
            // Its page keeps the sign-in as "authorization", in a cookie or the page's storage.
            let stored = (try? await webView.evaluateJavaScript("localStorage.getItem('authorization')")) as? String
            guard case .cookie(let value)? = provider.webSignIn.result(cookies: selected, stored: stored) else {
                error = L10n.text("Finish signing in before saving the login.")
                return
            }
            do { try await save(value, nil); dismiss() } catch { self.error = error.localizedDescription }
            return
        }
        guard selected.contains(where: { $0.name == "__pus" && !$0.value.isEmpty }) else {
            error = L10n.text("Finish signing in before saving the login.")
            return
        }
        var found = ticket
        if provider == .quark, found == nil {
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(1))
                if let ticket { found = ticket; break }
            }
        }
        var fields: [String: String] = [:]
        for cookie in selected where !cookie.value.isEmpty { fields[cookie.name] = cookie.value }
        let cookie = fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        do {
            try await save(cookie, found)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
/// Lets the person resize the sheet it is in. SwiftUI's sheets on the Mac keep the size they open at, even when the content
/// could grow; this opens the window at `size` and gives it a resize edge. (SwiftUI keeps the window's minimum at zero, so
/// the content's own minimum frame is what stops it shrinking.)
private struct ResizableSheet: NSViewRepresentable {
    let size: CGSize
    func makeNSView(context: Context) -> NSView { WindowFinder(size: size) }
    func updateNSView(_ view: NSView, context: Context) {}
    private final class WindowFinder: NSView {
        let size: CGSize
        private var done = false
        init(size: CGSize) { self.size = size; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !done else { return }
            done = true
            // After SwiftUI has set the sheet up: it sets the window's style and size as it presents it.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.styleMask.insert(.resizable)
                window.setContentSize(self.size)
            }
        }
    }
}

/// A web view that zooms a page out until its width fits, and back in as the view grows. UC's sign-in page is 1,260
/// points wide with the sign-in box and its code at the right, so in the 900-point sheet the code was off screen (#498).
final class PageFittingWebView: WKWebView {
    /// The page's width in CSS pixels, once it turned out wider than the view; nil fits nothing.
    var pageWidth: CGFloat? { didSet { fit() } }
    override func layout() {
        super.layout()
        fit()
    }
    /// A new page lays out at full size and is measured again.
    func reset() {
        pageWidth = nil
        if pageZoom != 1 { pageZoom = 1 }
    }
    private func fit() {
        guard let pageWidth, pageWidth > 0, bounds.width > 0 else { return }
        let zoom = max(0.5, min(1, bounds.width / pageWidth))
        if abs(pageZoom - zoom) > 0.005 { pageZoom = zoom }
    }
}

private struct CloudLoginBrowser: NSViewRepresentable {
    let webView: PageFittingWebView
    let provider: CloudProvider
    @Binding var error: String?
    @Binding var loading: Bool
    @Binding var ticket: String?
    func makeCoordinator() -> Coordinator { Coordinator(provider: provider, error: $error, loading: $loading, ticket: $ticket) }
    func makeNSView(context: Context) -> WKWebView {
        webView.customUserAgent = provider.webSignIn.userAgent
        if provider == .quark {
            let content = webView.configuration.userContentController
            content.add(context.coordinator, name: Self.ticketMessage)
            content.addUserScript(WKUserScript(source: Self.catchTicket, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let content = webView.configuration.userContentController
        content.removeScriptMessageHandler(forName: Self.widthMessage)
        content.add(context.coordinator, name: Self.widthMessage)
        content.addUserScript(WKUserScript(source: Self.measureWidth, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: provider.url))
        return webView
    }
    func updateNSView(_ view: WKWebView, context: Context) {}

    static let ticketMessage = "signInTicket"
    static let widthMessage = "pageWidth"

    /// Reports how wide the page is and how wide its window is, in CSS pixels, once it has loaded and drawn.
    static let measureWidth = """
    (function () {
      var tries = 0;
      var timer = setInterval(function () {
        if (document.readyState !== 'complete' && ++tries < 80) return;
        clearInterval(timer);
        setTimeout(function () {
          window.webkit.messageHandlers.\(widthMessage).postMessage({ page: document.documentElement.scrollWidth, view: window.innerWidth });
        }, 600);
      }, 250);
    })();
    """

    /// Reports Quark's sign-in ticket from the sign-in frame, or from the page's request to /account/info?st=.
    static let catchTicket = """
    (function () {
      function report(st) { if (st) window.webkit.messageHandlers.\(ticketMessage).postMessage(String(st)); }
      function check(address) {
        try { var url = new URL(String(address), location.href); if (/\\/account\\/info$/.test(url.pathname)) report(url.searchParams.get('st')); } catch (e) {}
      }
      var open = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, address) { check(address); return open.apply(this, arguments); };
      if (window.fetch) {
        var fetch = window.fetch;
        window.fetch = function (input) { check(typeof input === 'string' ? input : input && input.url); return fetch.apply(this, arguments); };
      }
      window.addEventListener('message', function (event) {
        if (event.data && typeof event.data === 'object' && typeof event.data.st === 'string') report(event.data.st);
      });
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let provider: CloudProvider
        @Binding var error: String?
        @Binding var loading: Bool
        @Binding var ticket: String?
        init(provider: CloudProvider, error: Binding<String?>, loading: Binding<Bool>, ticket: Binding<String?>) {
            self.provider = provider; _error = error; _loading = loading; _ticket = ticket
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url, let found = WebSignIn.quark.serviceTicket(in: url) { ticket = found }
            decisionHandler(.allow)
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == CloudLoginBrowser.widthMessage {
                // Wider than its window: zoom out to the page's width (a page that fits stays as it is).
                guard let body = message.body as? [String: Any], let web = message.webView as? PageFittingWebView,
                      let page = (body["page"] as? NSNumber)?.doubleValue, let view = (body["view"] as? NSNumber)?.doubleValue,
                      page > view + 1 else { return }
                web.pageWidth = max(web.pageWidth ?? 0, page)
                return
            }
            guard message.name == CloudLoginBrowser.ticketMessage, let found = message.body as? String, !found.isEmpty, found != ticket else { return }
            ticket = found
            Diagnostics.shared.record(.info, "cloud.signin", "\(provider.rawValue) page passed its sign-in ticket")
        }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { (webView as? PageFittingWebView)?.reset() }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError failure: Error) { loading = false; error = failure.localizedDescription }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError failure: Error) { loading = false; error = failure.localizedDescription }
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
                loading = false
                error = L10n.text("The source %@ returned HTTP %lld.", response.url?.host ?? "", response.statusCode)
            }
            decisionHandler(.allow)
        }
    }
}
#else
/// Cloud drive sign-ins on iPhone, iPad and Apple TV. Apple TV has no browser: it shows a code to
/// scan with the drive's phone app. iPhone and iPad can't scan their own screen, so they open the
/// drive's own sign-in page, with the code for another phone as the alternative. Plugins read the
/// saved sign-in on their next request.
struct CloudDriveView: View {
    @Environment(Store.self) private var store
    @State private var accounts = CloudDriveAccounts()
    @State private var login: CloudProvider?
    @State private var error: String?
    /// The drive whose saved sign-in it refused, opened from that drive's page (#8208): its row says so and offers Sign In
    /// Again, which replaces the sign-in without signing out first, and Apple TV focuses it. Cleared once a new one is saved.
    @State private var expired: CloudProvider?
    #if os(tvOS)
    @FocusState private var focused: CloudProvider?
    #endif
    init(expired: CloudProvider? = nil) { _expired = State(initialValue: expired) }
    var body: some View {
        SettingsPage(title: L10n.text("Cloud Drive Accounts"), symbol: "externaldrive") {
            SettingsGroup(footer: footer) {
                ForEach(CloudProvider.shown(store)) { provider in
                    let signedIn = provider.isSignedIn(accounts)
                    let stale = signedIn && provider == expired
                    SettingsRow(symbol: provider.symbol, tint: provider.tint, title: provider.name,
                                subtitle: stale ? L10n.text("Sign-In Expired") : L10n.text(signedIn ? "Signed In" : "Not Signed In")) {
                        if stale {
                            Button(L10n.text("Sign In Again")) { login = provider }.settingsButton(prominent: true)
                                #if os(tvOS)
                                .focused($focused, equals: provider)
                                #endif
                        } else if signedIn {
                            Button(L10n.text("Sign Out")) { signOut(provider) }.settingsButton()
                        } else {
                            Button(L10n.text("Sign In")) { login = provider }.settingsButton(prominent: true)
                        }
                    }
                }
            }
            DriveTVSignInGroup(accounts: accounts)
            DriveAccessGroup()
            if CloudProvider.baidu.isSignedIn(accounts) { BaiduQualityGroup() }
            if store.extrasUnlocked {
                // The Mac's Advanced group, as a page per drive (#8755): a code to scan needs another phone, and a
                // cookie put in Source Variables never reaches this sign-in. Guangya and Xunlei keep structured
                // tokens only their own sign-in makes, so they have no paste page.
                SettingsGroup(title: L10n.text("Advanced")) {
                    ForEach(CloudProvider.shown(store).filter(\.acceptsPastedCredential)) { provider in
                        SettingsLinkRow(symbol: "key.fill", tint: provider.tint, title: provider.name,
                                        subtitle: L10n.text("Paste Credentials Manually")) {
                            CloudPasteCredentialView(provider: provider) { signedIn(provider) }
                        }
                        .accessibilityIdentifier("cloud.paste.\(provider.rawValue)")
                    }
                }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose) }
        }
        .task { reload() }
        #if os(tvOS)
        .defaultFocus($focused, expired)
        #endif
        #if os(iOS)
        .sheet(item: $login) { provider in
            if provider == .xunlei { XunleiSignInView(signedIn: { signedIn(provider) }) }
            else if [.pan115, .tianyi, .pan123, .guangya].contains(provider) {
                // 115, Tianyi Cloud, 123pan and Guangya have no sign-in page here, only the code to scan with their app on another phone.
                NavigationStack {
                    CloudCodeSignIn(provider: provider) { signedIn(provider) }
                        .navigationTitle(L10n.text("Sign In to %@", provider.name))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { login = nil } } }
                }
            } else if provider.qrDrive == nil {
                WebSignInView(service: provider.webSignIn, signedIn: { signedIn(provider) })
            } else {
                WebSignInView(service: provider.webSignIn, signedIn: { signedIn(provider) }) {
                    CloudCodeSignIn(provider: provider) { signedIn(provider) }
                }
            }
        }
        #else
        .fullScreenCover(item: $login) { provider in
            if provider == .xunlei { XunleiSignInView(signedIn: { signedIn(provider) }) }
            else { CloudCodeSignIn(provider: provider) { signedIn(provider) } }
        }
        #endif
    }
    /// A sign-in was saved: the row shows it, and an expired one no longer says so.
    private func signedIn(_ provider: CloudProvider) {
        if expired == provider { expired = nil }
        reload()
    }
    private var footer: String {
        #if os(iOS)
        store.extrasUnlocked ? L10n.text("Sign in on the drive's own page, or scan a code with the drive's app on another phone. Yingxia keeps the sign-in on this device and supplies it to the plugins you run.")
            : L10n.text("Sign in on the drive's own page, or scan a code with the drive's app on another phone. Yingxia keeps the sign-in on this device.")
        #else
        store.extrasUnlocked ? L10n.text("Sign in by scanning a code with the drive's phone app. Yingxia keeps the sign-in on this device and supplies it to the plugins you run.")
            : L10n.text("Sign in by scanning a code with the drive's phone app. Yingxia keeps the sign-in on this device.")
        #endif
    }
    private func reload() {
        do { accounts = try CloudDriveAccounts.load(); error = nil } catch { self.error = error.localizedDescription }
    }
    private func signOut(_ provider: CloudProvider) {
        var updated = accounts
        provider.clear(&updated)
        // The plugin keeps its own copy of a Baidu or Aliyun sign-in; it goes too.
        EmbeddedJarHost.forgetPluginSignIns(provider.pluginFiles)
        do { try updated.save(); accounts = updated; error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Pastes a drive's cookie or token instead of signing in (#8755), into the same `CloudDriveAccounts` the
/// sign-in page and code write, so plugins and Cloud Files read it the same way and the viewer's iCloud
/// Keychain choice for sign-ins applies to it too. The saved value is never shown back or logged; the field
/// starts empty and is cleared on save. A page, not a sheet: a sheet on a pushed page hangs tvOS 27.
private struct CloudPasteCredentialView: View {
    let provider: CloudProvider
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        SettingsPage(title: provider.name, symbol: provider.symbol) {
            SettingsGroup(title: L10n.text("Paste Credentials Manually"), footer: error) {
                TextField(L10n.text("Paste a Cookie"), text: $text, axis: .vertical).lineLimit(3...8)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    #if os(tvOS)
                    .padding(.horizontal, 12)
                    #endif
                    .accessibilityIdentifier("cloud.paste.text")
            }
            SettingsGroup {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Save"), action: save).disabled(!canSave)
                #else
                Button(L10n.text("Save"), action: save).disabled(!canSave)
                    .accessibilityIdentifier("cloud.paste.save")
                #endif
            }
        }
    }

    private var value: String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A whole header pasted from a browser's developer tools: "Cookie: name=value; …".
        if value.lowercased().hasPrefix("cookie:") {
            value = String(value.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value
    }
    private var canSave: Bool { !value.isEmpty }

    private func save() {
        do {
            var accounts = try CloudDriveAccounts.loadForChange()
            provider.set(value, in: &accounts)
            try accounts.save()
            text = ""
            saved()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
#endif

extension CloudProvider {
    /// The account drive behind a drive source, to sign in to again when it refused the saved sign-in (#8208). Nil for
    /// other sources and for servers (their password is kept with the server, not in Cloud Drive Accounts), and for a
    /// drive this device's Cloud Drive Accounts doesn't list (China Mobile Cloud on Apple TV).
    @MainActor static func expired(_ site: Site, _ store: Store) -> CloudProvider? {
        guard let drive = CloudFilesSource.drive(of: site) else { return nil }
        return expired(drive, store)
    }

    /// The same, for a drive opened as a folder in Cloud Files (#8208).
    @MainActor static func expired(_ drive: CloudFilesDrive, _ store: Store) -> CloudProvider? {
        guard drive.isAccount, let provider = CloudProvider(rawValue: drive.key),
              shown(store).contains(provider) else { return nil }
        return provider
    }
}

enum CloudProvider: String, Identifiable, CaseIterable {
    case quark, uc, pan115, tianyi, pan123, guangya, yun139, baidu, aliyun, xunlei
    var id: String { rawValue }
    var name: String {
        switch self {
        case .quark: L10n.text("Quark")
        case .uc: "UC"
        case .pan115: L10n.text("115 Cloud")
        case .tianyi: L10n.text("Tianyi Cloud")
        case .pan123: L10n.text("123pan")
        case .guangya: L10n.text("Guangya Cloud")
        case .yun139: L10n.text("China Mobile Cloud")
        case .baidu: L10n.text("Baidu Netdisk")
        case .aliyun: L10n.text("Aliyun Drive")
        case .xunlei: L10n.text("Xunlei")
        }
    }
    var symbol: String {
        switch self {
        case .quark: "icloud.fill"
        case .uc: "externaldrive.fill"
        case .pan115: "archivebox.fill"
        case .tianyi: "cloud.sun.fill"
        case .pan123: "123.rectangle.fill"
        case .guangya: "sun.max.fill"
        case .yun139: "cloud.circle.fill"
        case .baidu: "cloud.fill"
        case .aliyun: "shippingbox.fill"
        case .xunlei: "bolt.fill"
        }
    }
    var tint: Color {
        switch self {
        case .quark: .blue
        case .uc: .orange
        case .pan115: .mint
        case .tianyi: .red
        case .pan123: .green
        case .guangya: .yellow
        case .yun139: .teal
        case .baidu: .indigo
        case .aliyun: .purple
        case .xunlei: .cyan
        }
    }
    /// Aliyun Drive and Xunlei came for plugins, so an App Store build lists them once a subscription is added; every
    /// drive, these two included, is browsed in Cloud Files too.
    /// China Mobile Cloud signs in only on its own page, which Apple TV has no browser for.
    @MainActor static func shown(_ store: Store) -> [CloudProvider] {
        let shown: [CloudProvider] = store.extrasUnlocked ? allCases : [.quark, .uc, .pan115, .baidu, .tianyi, .pan123, .guangya, .yun139]
        #if os(tvOS)
        // China Mobile Cloud signs in only on its web page, which Apple TV has no browser
        // for — but a sign-in transferred from another device already browses and plays
        // here (#5972), so its row shows once signed in (state and sign-out), and stays
        // hidden while signed out rather than offering a sign-in that cannot run.
        let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        return shown.filter { $0 != .yun139 || $0.isSignedIn(accounts) }
        #else
        return shown
        #endif
    }

    /// Quark, UC and China Mobile Cloud sign in on their web page on a Mac; Xunlei with a texted code; every other sign-in
    /// is a code to scan.
    var signsInOnWeb: Bool { self == .quark || self == .uc || self == .yun139 }
    var domain: String { self == .quark ? "quark.cn" : self == .yun139 ? "139.com" : "uc.cn" }
    /// The code to scan; China Mobile Cloud has none here, only its page.
    var qrDrive: CloudDriveQRLogin.Drive? { CloudDriveQRLogin.Drive(rawValue: rawValue) }
    var webSignIn: WebSignIn { WebSignIn(rawValue: rawValue)! }
    var url: URL { webSignIn.page }
    /// Where FTY plugins keep their own copy of the sign-in.
    var pluginFiles: [String] {
        switch self {
        case .baidu: ["mybd_cookie"]
        case .aliyun: ["ali_user", "ali_oauth", "ali_info"]
        case .quark, .uc, .pan115, .tianyi, .pan123, .guangya, .yun139, .xunlei: []
        }
    }
    func isSignedIn(_ accounts: CloudDriveAccounts) -> Bool {
        let value: String
        switch self {
        case .quark: value = accounts.quarkCookie
        case .uc: value = accounts.ucCookie
        case .baidu: value = accounts.baiduCookie ?? ""
        case .pan115: value = accounts.pan115Cookie ?? ""
        case .tianyi: value = accounts.tianyiToken ?? ""
        case .pan123: value = accounts.pan123Token ?? ""
        case .yun139: value = accounts.yun139Authorization ?? ""
        case .guangya: value = accounts.guangya?.refreshToken ?? ""
        case .aliyun: value = accounts.token
        case .xunlei: value = accounts.xunlei?.refreshToken ?? ""
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func set(_ cookie: String, in accounts: inout CloudDriveAccounts) {
        switch self {
        case .quark:
            if accounts.quarkCookie != cookie { accounts.quarkServiceTicket = nil }
            accounts.quarkCookie = cookie
        case .uc: accounts.ucCookie = cookie
        case .baidu: accounts.baiduCookie = cookie.isEmpty ? nil : cookie
        case .pan115: accounts.pan115Cookie = cookie.isEmpty ? nil : cookie
        case .tianyi: accounts.tianyiToken = cookie.isEmpty ? nil : cookie
        case .pan123: accounts.pan123Token = cookie.isEmpty ? nil : cookie
        case .yun139: accounts.yun139Authorization = cookie.isEmpty ? nil : cookie
        case .aliyun: accounts.token = cookie
        // Guangya's is made only by its code, and Xunlei's only by XunleiSignInView; this only clears them.
        case .guangya: if cookie.isEmpty { accounts.guangya = nil }
        case .xunlei: if cookie.isEmpty { accounts.xunlei = nil }
        }
    }
    /// Whether pasting a cookie or token can stand in for signing in: every drive whose sign-in is one
    /// string. Guangya's and Xunlei's are structured tokens only their own sign-in makes.
    var acceptsPastedCredential: Bool { self != .guangya && self != .xunlei }
    func clear(_ accounts: inout CloudDriveAccounts) {
        set("", in: &accounts)
        if self == .uc { accounts.ucToken = "" }
    }
    /// "Signed In · Quark" style summary for the Settings row.
    static func summary() -> String {
        let accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        let names = allCases.filter { $0.isSignedIn(accounts) }.map(\.name)
        return names.isEmpty ? L10n.text("Not Signed In") : L10n.text("Signed In") + " · " + names.joined(separator: ", ")
    }
}

#if os(macOS)
extension CloudProvider {
    /// Saves a login captured outside the accounts page and restarts plugin sessions.
    /// `ticket` is Quark's approved sign-in ticket. FTY's player needs the mobile ticket exchanged from it.
    func saveLogin(_ cookie: String, ticket: String? = nil) async throws {
        var accounts = (try? CloudDriveAccounts.load()) ?? CloudDriveAccounts()
        set(cookie, in: &accounts)
        if self == .quark {
            // The cookie is the login every other plugin uses, so a missing or failed ticket does not stop the save.
            if let ticket, !ticket.isEmpty {
                do {
                    accounts.quarkServiceTicket = try await CloudDriveQRLogin.quarkMobileTicket(ticket, cookie: cookie)
                } catch {
                    Diagnostics.shared.record(.warning, "cloud.signin", "quark mobile ticket exchange failed: \(error.localizedDescription)")
                }
            }
            Diagnostics.shared.record(.info, "cloud.signin", "quark login saved mobileTicket=\(accounts.quarkServiceTicket != nil)")
        }
        try accounts.save()
        if self == .quark { await CloudDriveAccounts.completeQuarkSignIn() }
        await LocalJarHost.shared.reloadCloudAccounts()
        await EmbeddedJarHost.shared.reloadCloudAccounts()
    }
}
#endif

extension View {
    /// Signs in to the drive in `provider` the way its own row in Cloud Drive Accounts does: its page or a code on
    /// iPhone and iPad, a code to scan on Apple TV, the page or a code on the Mac, and a texted code for Xunlei.
    /// `done` runs once a sign-in is saved.
    func cloudSignIn(_ provider: Binding<CloudProvider?>, done: @escaping () -> Void) -> some View {
        modifier(CloudSignInPresenter(provider: provider, done: done))
    }
}

private struct CloudSignInPresenter: ViewModifier {
    @Binding var provider: CloudProvider?
    let done: () -> Void
    func body(content: Content) -> some View {
        #if os(iOS)
        content.sheet(item: $provider) { provider in
            if provider == .xunlei { XunleiSignInView(signedIn: done) }
            else if [.pan115, .tianyi, .pan123, .guangya].contains(provider) {
                // These have no sign-in page here, only the code to scan with their app on another phone.
                NavigationStack {
                    CloudCodeSignIn(provider: provider) { done() }
                        .navigationTitle(L10n.text("Sign In to %@", provider.name))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { self.provider = nil } } }
                }
            } else if provider.qrDrive == nil {
                WebSignInView(service: provider.webSignIn, signedIn: done)
            } else {
                WebSignInView(service: provider.webSignIn, signedIn: done) {
                    CloudCodeSignIn(provider: provider) { done() }
                }
            }
        }
        #elseif os(tvOS)
        content.fullScreenCover(item: $provider) { provider in
            if provider == .xunlei { XunleiSignInView(signedIn: done) }
            else { CloudCodeSignIn(provider: provider) { done() } }
        }
        #else
        content.sheet(item: $provider) { provider in
            if provider == .xunlei { XunleiSignInView(signedIn: done) }
            else if provider.signsInOnWeb {
                CloudLoginView(provider: provider) { cookie, ticket in
                    try await provider.saveLogin(cookie, ticket: ticket)
                    done()
                }
            } else {
                CloudCodeSignIn(provider: provider) {
                    Task {
                        await LocalJarHost.shared.reloadCloudAccounts()
                        await EmbeddedJarHost.shared.reloadCloudAccounts()
                    }
                    done()
                }
            }
        }
        #endif
    }
}

/// The code to scan with the drive's app for `provider`'s sign-in. China Mobile Cloud has none: it signs in on its own page,
/// on iPhone, iPad and Mac.
struct CloudCodeSignIn: View {
    let provider: CloudProvider
    let signedIn: () -> Void
    init(provider: CloudProvider, signedIn: @escaping () -> Void) { self.provider = provider; self.signedIn = signedIn }
    var body: some View {
        if let drive = provider.qrDrive {
            CloudQRLoginView(drive: drive, signedIn: signedIn)
        } else {
            ContentUnavailableView(provider.name, systemImage: provider.symbol,
                                   description: Text(L10n.text("Signing in to %@ isn't available on this device yet.", provider.name)))
        }
    }
}

/// Original quality for Quark and UC files (`QuarkTV`): free accounts get only a compressed copy of a large video through
/// the web sign-in, and the drive's TV sign-in plays the file itself. The words and checks the accounts page, the sign-in
/// code and the player share.
enum DriveTVSignIn {
    static func title(_ drive: CloudDriveQRLogin.Drive) -> String {
        drive == .ucTV ? L10n.text("Original Quality (UC TV Sign-In)") : L10n.text("Original Quality (Quark TV Sign-In)")
    }
    static func drive(_ service: QuarkTV.Service) -> CloudDriveQRLogin.Drive { service == .quark ? .quarkTV : .ucTV }
    /// The row's name under Original Quality.
    static func row(_ service: QuarkTV.Service) -> String { service == .quark ? L10n.text("Quark TV Sign-In") : L10n.text("UC TV Sign-In") }
    static let explanation = "Yingxia signs in as the drive's TV app, which plays original files for free accounts too."
    static let footer = "Free Quark and UC accounts get only a compressed copy of large videos through the web sign-in: lower resolution, without HDR, extra sound tracks or subtitles. Sign in as the drive's TV app too, and Cloud Files plays the original file. That sign-in goes through the TV app's partner service."

    /// The drives whose TV sign-in is offered: those with a web sign-in or a TV sign-in already.
    static func shown(_ accounts: CloudDriveAccounts) -> [QuarkTV.Service] {
        #if DEBUG
        // `-qaShowDriveTV 1` lists both without a web sign-in, for checking the pages.
        let every = UserDefaults.standard.bool(forKey: "qaShowDriveTV")
        #else
        let every = false
        #endif
        return QuarkTV.Service.allCases.filter { service in
            every || QuarkTV.isSignedIn(service) || !(service == .quark ? accounts.quarkCookie : accounts.ucCookie).isEmpty
        }
    }

    /// The TV sign-in that would play `channel`'s original: a Quark or UC file of Cloud Files, without one yet.
    static func offered(for channel: Channel) -> CloudDriveQRLogin.Drive? {
        guard let context = channel.historyContext, context.sourceKey == CloudFiles.sourceKey,
              let service = QuarkTV.Service(rawValue: context.episodeFlag), !QuarkTV.isSignedIn(service) else { return nil }
        return drive(service)
    }
}

/// Settings › Cloud Drive Accounts › Original Quality: the TV sign-ins of Quark and UC, for a drive that has its web
/// sign-in (or already a TV one). Kept apart from the plugins' accounts: only Cloud Files uses them.
struct DriveTVSignInGroup: View {
    let accounts: CloudDriveAccounts
    @State private var signIn: CloudDriveQRLogin.Drive?
    @State private var revision = 0
    @State private var error: String?

    var body: some View {
        let _ = revision
        let signedIn = Set(QuarkTV.Service.allCases.filter(QuarkTV.isSignedIn))
        let shown = DriveTVSignIn.shown(accounts)
        Group {
            if !shown.isEmpty {
                SettingsGroup(title: L10n.text("Original Quality"),
                              footer: L10n.text(DriveTVSignIn.footer)) {
                    ForEach(shown, id: \.self) { service in
                        let on = signedIn.contains(service)
                        SettingsRow(symbol: "4k.tv.fill", tint: .orange, title: DriveTVSignIn.row(service),
                                    subtitle: L10n.text(on ? "Signed In" : "Not Signed In")) {
                            if on {
                                Button(L10n.text("Sign Out")) { signOut(service) }.settingsButton()
                            } else {
                                Button(L10n.text("Sign In")) { signIn = DriveTVSignIn.drive(service) }.settingsButton(prominent: true)
                                    .accessibilityIdentifier("cloud.tvSignIn.\(service.rawValue)")
                            }
                        }
                    }
                    if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Brand.rose) }
                }
                .id("cloud.originalQuality") // `-qaScrollTo cloud.originalQuality`
            }
        }
        .driveTVSignIn($signIn) { revision += 1 }
    }

    private func signOut(_ service: QuarkTV.Service) {
        do { try QuarkTV.signOut(service); error = nil } catch { self.error = error.localizedDescription }
        revision += 1
    }
}

extension View {
    /// Shows the code for a drive's TV sign-in (`DriveTVSignIn`): a sheet on iPhone, iPad and Mac, the whole screen on
    /// Apple TV. `done` runs once it is saved.
    func driveTVSignIn(_ drive: Binding<CloudDriveQRLogin.Drive?>, done: @escaping () -> Void) -> some View {
        modifier(DriveTVSignInPresenter(drive: drive, done: done))
    }
}

private struct DriveTVSignInPresenter: ViewModifier {
    @Binding var drive: CloudDriveQRLogin.Drive?
    let done: () -> Void
    func body(content: Content) -> some View {
        #if os(iOS)
        content.sheet(item: $drive) { drive in
            NavigationStack {
                CloudQRLoginView(drive: drive, signedIn: done)
                    .navigationTitle(DriveTVSignIn.title(drive))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { self.drive = nil } } }
            }
        }
        #elseif os(tvOS)
        content.fullScreenCover(item: $drive) { drive in CloudQRLoginView(drive: drive, signedIn: done) }
        #else
        content.sheet(item: $drive) { drive in CloudQRLoginView(drive: drive, signedIn: done) }
        #endif
    }
}

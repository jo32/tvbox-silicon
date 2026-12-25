import SwiftUI
import TVCore

/// The question a source's first read of a drive sign-in brings up (`DriveAccess`): may its subscription use it?
/// The answer is kept for that subscription and drive; Cloud Drive Accounts lists them to revoke.
struct DriveAccessDialog: ViewModifier {
    private var prompt: DriveAccessPrompt { .shared }

    func body(content: Content) -> some View {
        // On a view of its own: the root's other alert stays independent of this one.
        content.background {
            Color.clear
                .alert(title, isPresented: Binding(get: { prompt.request != nil }, set: { if !$0 { prompt.answer(nil) } }),
                       presenting: prompt.request) { _ in
                    Button(L10n.text("Allow")) { prompt.answer(true) }
                    Button(L10n.text("Don't Allow"), role: .cancel) { prompt.answer(false) }
                } message: { request in
                    if request.isMusicExtension {
                        Text(L10n.text("This music extension asked for a value or a site's cookies you saved in Source Variables for all subscriptions. If you allow it, it can read those values, and the app sends your cookies only to their own sites. You can change this on the extension's page."))
                    } else if request.isAccount {
                        Text(L10n.text("%@ asked about your Yingxia account: whether you are Pro or Core, your points, your Telegram ID and which Pro you bought. Sources in this subscription that get it can see them. You can change this in Source Variables.", request.source))
                    } else {
                        Text(L10n.text("%@ asked for your drive account. Sources in this subscription that get it can use your account. You can revoke this in Cloud Drive Accounts.", request.source))
                    }
                }
                .onAppear { prompt.available = true }
        }
    }

    private var title: String {
        guard let request = prompt.request else { return "" }
        if request.isMusicExtension { return L10n.text("Allow “%@” to Use Your Source Variables and Cookies?", request.name) }
        if request.isAccount { return L10n.text("Allow “%@” to See Your Yingxia Account?", request.name) }
        return L10n.text("Allow “%@” to Use Your %@ Sign-In?", request.name, DriveKind.names(request.drives))
    }
}

extension View {
    func driveAccessDialog() -> some View { modifier(DriveAccessDialog()) }
}

/// Cloud Drive Accounts' list of subscriptions that were asked for a sign-in, with what the viewer answered.
struct DriveAccessGroup: View {
    @State private var grants: [DriveGrant] = []

    var body: some View {
        Group {
            if !grants.isEmpty {
                SettingsGroup(title: L10n.text("Subscription Access"),
                              footer: L10n.text("A source asks the first time it reads a drive sign-in, and the answer applies to its whole subscription. Revoke an answer to be asked again.")) {
                    ForEach(grants) { grant in
                        SettingsRow(symbol: grant.allowed.isEmpty ? "lock.fill" : "key.fill", tint: grant.allowed.isEmpty ? .gray : .orange,
                                    title: grant.name, subtitle: Self.summary(grant)) {
                            Button(L10n.text("Revoke")) {
                                Task {
                                    await DriveAccess.shared.revoke(config: grant.config)
                                    await reload()
                                }
                            }
                            .settingsButton()
                            .accessibilityIdentifier("driveAccess.revoke")
                        }
                    }
                }
            }
        }
        .task { await reload() }
        .onReceive(NotificationCenter.default.publisher(for: DriveAccess.changed).receive(on: RunLoop.main)) { _ in
            Task { await reload() }
        }
    }

    private func reload() async {
        grants = await DriveAccess.shared.grants()
    }

    /// "Allowed: Quark and UC · Not Allowed: Baidu Netdisk".
    static func summary(_ grant: DriveGrant) -> String {
        var parts: [String] = []
        if !grant.allowed.isEmpty { parts.append(L10n.text("Allowed: %@", DriveKind.names(Array(grant.allowed)))) }
        if !grant.denied.isEmpty { parts.append(L10n.text("Not Allowed: %@", DriveKind.names(Array(grant.denied)))) }
        return parts.joined(separator: " · ")
    }
}

/// Baidu's playback quality cap (#1527), in Cloud Drive Accounts while Baidu is signed in.
struct BaiduQualityGroup: View {
    @AppStorage(BaiduQuality.key) private var cap = ""

    var body: some View {
        SettingsGroup(title: L10n.text("Baidu Playback Quality"),
                      footer: L10n.text("The sharpest copy Baidu streams. Automatic takes the best your account allows; a lower quality starts sooner on a slow connection. An SVIP account still plays the original file.")) {
            #if os(tvOS)
            // This page's rows are buttons on Apple TV: each press takes the next quality.
            SettingsRow(symbol: "play.rectangle.fill", tint: .blue, title: L10n.text("Quality")) {
                Button(cap.isEmpty ? L10n.text("Automatic") : cap + "p") {
                    let all = [""] + BaiduQuality.heights
                    cap = all[((all.firstIndex(of: cap) ?? 0) + 1) % all.count]
                }
                .settingsButton()
                .accessibilityIdentifier("baidu.quality")
            }
            #else
            Picker(selection: $cap) {
                Text(L10n.text("Automatic")).tag("")
                ForEach(BaiduQuality.heights, id: \.self) { Text(verbatim: $0 + "p").tag($0) }
            } label: {
                FormLabel(symbol: "play.rectangle.fill", tint: .blue, title: L10n.text("Quality"))
            }
            .accessibilityIdentifier("baidu.quality")
            #endif
        }
    }
}

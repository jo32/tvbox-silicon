import SwiftUI
import TVCore

/// Connect Agents, from the assistant's ⋯ menu and Settings › Assistant: lets agents such as Claude Code control
/// the app (`AssistantServer`), and hands over the prompt that tells one how.
struct AssistantServerView: View {
    private let server = AssistantServer.shared
    #if !os(tvOS)
    /// The text last copied.
    @State private var copied: String?
    #endif

    var body: some View {
        page
            // The network changes while the page is open: Tailscale is turned on, another Wi-Fi is joined.
            .task { while !Task.isCancelled { server.look(); try? await Task.sleep(for: .seconds(3)) } }
            #if os(iOS)
            // While the page is open the agent stays connected, also with another app in front.
            .onAppear { server.isShown = true }
            .onChange(of: server.isOn, initial: true) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; server.isShown = false }
            #endif
    }

    private var isOn: Binding<Bool> {
        Binding(get: { server.isOn }, set: { on in withAnimation(ContinuousMotion.settle) { server.turn(on) } })
    }
    private var asks: Binding<Bool> { Binding(get: { server.asks }, set: { server.asks = $0 }) }

    /// Yingxia's server takes only people with an account.
    private var needsSignIn: Bool { !AccountStore.shared.signedIn || server.relayState == .signedOut }
    private var fromAnywhere: Binding<Bool> {
        Binding(get: { server.usesRelay }, set: { on in withAnimation(ContinuousMotion.settle) { server.usesRelay = on } })
    }

    private static var about: String {
        L10n.text("Claude Code, Codex, Cursor and other agents can control Yingxia on this device: search, play, change settings and manage sources. They need no model set up here.")
    }
    private static var asksNote: String {
        L10n.text("An agent's changes are asked about on this device. When this is off, they aren't until Yingxia closes; removing things and overwriting scripts always is.")
    }
    private static var promptNote: String {
        L10n.text("Paste the prompt to your agent, such as Claude Code, Codex or Cursor, on your computer. It holds the key to this app: give it only to your own agent.")
    }
    private static var networkNote: String {
        L10n.text("With your Yingxia account, the computer can be on any network. Messages go through Yingxia's server, which keeps none of them. Otherwise it has to be on the same Wi-Fi.")
    }
    private static var wifiNote: String {
        L10n.text("For MCP clients that connect to the Wi-Fi address themselves. Others on the Wi-Fi could read the key, so turn this on only at home. The prompt works without it and never sends the key.")
    }

    private var status: String {
        if server.isReady {
            if server.isAsking { return L10n.text("Waiting for Your Answer") }
            return server.current.map { AssistantActivity($0.call).running } ?? L10n.text("Ready")
        }
        if case .failed = server.state { return L10n.text("Not Available") }
        return L10n.text("Starting…")
    }
    private var problem: String? {
        guard !server.isReady, case .failed(let why) = server.state else { return nil }
        return L10n.text("It couldn't start (%@). Turn it off and on again.", why)
    }

    #if os(tvOS)
    private var page: some View {
        TVSettingsSubpage(title: L10n.text("Connect Agents"), subtitle: server.isOn ? L10n.text("Scan with your phone to get the prompt for your agent.") : Self.about) {
            if server.isOn, let link = server.link, let image = QRCode.image(link) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 340, height: 340).padding(22)
                    .background(.white, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            } else {
                TVSettingsSymbol(name: "point.3.connected.trianglepath.dotted")
            }
        } content: {
            TVSettingsSection(footer: problem ?? (server.isOn ? status : nil)) {
                TVSettingsToggle(title: L10n.text("Let Other Agents In"), isOn: isOn)
            }
            if server.isOn {
                TVSettingsSection(footer: Self.asksNote) {
                    TVSettingsToggle(title: L10n.text("Ask Before Changes"), isOn: asks)
                }
                TVSettingsSection(title: L10n.text("MCP Server"), footer: Self.networkNote) {
                    TVSettingsToggle(title: L10n.text("Connect from Anywhere"), isOn: fromAnywhere)
                    if server.usesRelay, needsSignIn { TVSettingsLink(title: L10n.text("Sign In to Yingxia")) { AccountView() } }
                    TVSettingsAction(title: L10n.text("New Key")) { server.renewKey() }
                }
                if !server.visits.isEmpty {
                    TVSettingsSection(title: L10n.text("Recent")) {
                        ForEach(server.visits.prefix(6)) { AssistantServerVisit(visit: $0).padding(.horizontal, 24).padding(.vertical, 8) }
                    }
                }
            }
        }
    }
    #else
    private var page: some View {
        SettingsPage(title: L10n.text("Connect Agents"), glassCards: true) {
            SettingsGroup(footer: Self.about) {
                Toggle(isOn: isOn) {
                    FormLabel(symbol: "point.3.connected.trianglepath.dotted", tint: .indigo, title: L10n.text("Let Other Agents In"),
                              subtitle: server.isOn ? problem ?? status : nil, warning: problem != nil)
                }
                .settingsSwitch()
                .accessibilityIdentifier("assistant.server.on")
            }
            if server.isOn {
                SettingsGroup(footer: Self.promptNote + Self.openNote) {
                    copyRow("doc.on.doc", .blue, L10n.text("Copy Prompt"), nil, server.prompt).accessibilityIdentifier("assistant.server.prompt")
                    ShareLink(item: server.prompt) { BackupActionLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share…")) }
                        .tint(.primary)
                }
                if !server.visits.isEmpty {
                    SettingsGroup(title: L10n.text("Recent")) {
                        ForEach(server.visits.prefix(6)) { AssistantServerVisit(visit: $0) }
                    }
                }
                SettingsGroup(footer: Self.asksNote) {
                    Toggle(isOn: asks) { FormLabel(symbol: "hand.raised.fill", tint: .orange, title: L10n.text("Ask Before Changes")) }
                        .settingsSwitch()
                }
                SettingsGroup(title: L10n.text("MCP Server"), footer: Self.networkNote) {
                    Toggle(isOn: fromAnywhere) { FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Connect from Anywhere")) }
                        .settingsSwitch()
                        .accessibilityIdentifier("assistant.server.relay")
                    if server.usesRelay, needsSignIn {
                        FormLink(symbol: "person.crop.circle", tint: .blue, title: L10n.text("Sign In to Yingxia")) { AccountView() }
                    } else if let url = server.relayAddress {
                        copyRow("link", .indigo, L10n.text("Internet Address"), L10n.text(server.relayState == .connected ? "Connected" : "Connecting…"), url)
                    }
                    if let host = server.addresses.tailnet { addressRow("network", .indigo, "Tailscale", host) }
                    #if os(macOS)
                    addressRow("desktopcomputer", .blue, L10n.text("This Mac"), "127.0.0.1")
                    #endif
                    if server.takesKeyOnWiFi { ForEach(server.addresses.local, id: \.self) { addressRow("wifi", .blue, "Wi-Fi", $0) } }
                    copyRow("key.fill", .orange, L10n.text("Key"), "••••••••", server.key)
                    Button { withAnimation(ContinuousMotion.settle) { server.renewKey(); copied = nil } } label: {
                        BackupActionLabel(symbol: "arrow.clockwise", tint: .green, title: L10n.text("New Key"))
                    }
                    .formRowButton().tint(.primary)
                }
                SettingsGroup(footer: Self.wifiNote) {
                    Toggle(isOn: Binding(get: { server.takesKeyOnWiFi }, set: { on in withAnimation(ContinuousMotion.settle) { server.takesKeyOnWiFi = on } })) {
                        FormLabel(symbol: "wifi", tint: .blue, title: L10n.text("Accept the Key over Wi-Fi"))
                    }
                    .settingsSwitch()
                }
            }
        }
        .animation(ContinuousMotion.settle, value: server.visits.first?.id)
    }

    /// iOS stops the server with the app unless it is kept running (`BackgroundRun`); the Mac doesn't.
    private static var openNote: String {
        #if os(iOS)
        " " + L10n.text("Leave this page open and you can use other apps: the agent stays connected, which uses more battery.")
        #else
        ""
        #endif
    }

    private func addressRow(_ symbol: String, _ tint: Color, _ title: String, _ host: String) -> some View {
        let url = AgentServerAddresses.url(host)
        return copyRow(symbol, tint, title, url, url)
    }

    /// A row that copies `text`; `shown` is its value until then.
    private func copyRow(_ symbol: String, _ tint: Color, _ title: String, _ shown: String?, _ text: String) -> some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            // Also on the viewer's Mac, through Universal Clipboard: the agent is usually there.
            UIPasteboard.general.string = text
            #endif
            withAnimation(ContinuousMotion.settle) { copied = text }
        } label: {
            BackupActionLabel(symbol: symbol, tint: tint, title: title, value: copied == text ? L10n.text("Copied") : shown)
        }
        .formRowButton().tint(.primary)
    }
    #endif
}

/// One call of an agent, as the assistant's chat words it.
private struct AssistantServerVisit: View {
    let visit: AssistantServer.Visit
    var body: some View {
        let activity = AssistantActivity(visit.call)
        HStack(spacing: 10) {
            Image(systemName: activity.symbol).frame(width: 26).foregroundStyle(.secondary)
            Text(visit.ended && !visit.failed ? activity.done : activity.running).lineLimit(1)
            Spacer(minLength: 8)
            if visit.failed { Text(L10n.text(visit.refused ? "Not Allowed" : "Failed")).foregroundStyle(Brand.amber) }
            else if visit.ended { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityHidden(true) }
            else { ProgressView().appControlSize(.small) }
        }
        .font(AssistantMetrics.detail)
        .accessibilityElement(children: .combine)
    }
}

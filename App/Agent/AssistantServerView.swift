import SwiftUI
import TVCore

/// Connect Agents, from the assistant's ⋯ menu and Settings › Assistant: lets agents such as Claude Code control
/// the app (`AssistantServer`), and hands over the prompt that tells one how.
struct AssistantServerView: View {
    private let server = AssistantServer.shared

    var body: some View {
        page
            .modifier(AssistantServerPage())
    }

    private var isOn: Binding<Bool> {
        Binding(get: { server.isOn }, set: { on in withAnimation(ContinuousMotion.settle) { server.turn(on) } })
    }
    private var asks: Binding<Bool> { Binding(get: { server.asks }, set: { server.asks = $0 }) }
    private var readOnly: Binding<Bool> { Binding(get: { server.readOnly }, set: { server.readOnly = $0 }) }

    private var needsSignIn: Bool { server.needsSignIn }
    private var fromAnywhere: Binding<Bool> {
        Binding(get: { server.usesRelay }, set: { on in withAnimation(ContinuousMotion.settle) { server.usesRelay = on } })
    }

    private var throughCloudflare: Binding<Bool> {
        Binding(get: { server.usesTunnel }, set: { on in withAnimation(ContinuousMotion.settle) { server.usesTunnel = on } })
    }

    private static var about: String {
        L10n.text("Claude Code, Codex, Cursor and other agents can control Yingxia on this device: search, play, change settings and manage sources. They need no model set up here.")
    }
    private static var readOnlyNote: String {
        L10n.text("Agents can search, open and play, but can't change or remove anything: the tools that would aren't offered to them at all.")
    }
    private static var asksNote: String {
        L10n.text("An agent's changes are asked about on this device. When this is off, they aren't until Yingxia closes; removing things and overwriting scripts always is.")
    }
    private static var promptNote: String {
        L10n.text("Paste the prompt to your agent, such as Claude Code, Codex or Cursor, on your computer. It holds the key to this app: give it only to your own agent.")
    }
    private var networkNote: String {
        if server.usesRelay, server.usesTunnel {
            return L10n.text("The computer can be on any network. Messages go through Cloudflare's free tunnel, whose address can take 20 minutes to work. Copy the prompt once it's connected, and again if the address changes. With Cloudflare Tunnel off, messages go through Yingxia's server, which needs your Yingxia account.")
        }
        return L10n.text("With your Yingxia account, the computer can be on any network. Messages go through Yingxia's server, which keeps none of them. Otherwise it has to be on the same Wi-Fi.")
    }
    private var status: String {
        if server.isReady {
            if server.isAsking { return L10n.text("Waiting for Your Answer") }
            // What an agent is doing is under Activity, on one line: here it could wrap and move the page.
            return L10n.text("Ready")
        }
        if case .failed = server.state { return L10n.text("Not Available") }
        return L10n.text("Starting…")
    }
    /// Whether the relay is up.
    private var reach: String {
        if !server.usesRelay { return L10n.text("Off") }
        if needsSignIn { return L10n.text("Not Signed In") }
        if server.usesTunnel {
            if server.tunnelState == .connected { return L10n.text(server.hasNewAddress ? "New address: copy the prompt again" : "Connected through Cloudflare") }
            switch server.tunnelStep {
            case .asking: return L10n.text("Getting an address…")
            case .dialing: return L10n.text("Connecting to Cloudflare…")
            case .waiting(let minutes): return L10n.text("Waiting for the address to work (%@ min)…", String(minutes))
            case .checking: return L10n.text("Checking the address…")
            case .failed(let why): return L10n.text("Couldn't connect (%@). Trying again…", why)
            case .resting(let until): return L10n.text("Cloudflare has no address for now. Trying again at %@.", until.formatted(date: .omitted, time: .shortened))
            case nil: break
            }
        }
        if server.relayState == .connected { return L10n.text("Connected through Yingxia") }
        return L10n.text("Connecting…")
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
                // Up here, where it is seen: the remote can't rest on it.
                TVSettingsSection(title: L10n.text("Activity")) {
                    AssistantServerLatest().padding(.horizontal, 28)
                }
                TVSettingsSection(footer: server.readOnly ? Self.readOnlyNote : Self.asksNote) {
                    TVSettingsToggle(title: L10n.text("Read-Only Mode"), isOn: readOnly)
                    if !server.readOnly { TVSettingsToggle(title: L10n.text("Ask Before Changes"), isOn: asks) }
                }
                TVSettingsSection(title: L10n.text("MCP Server"), footer: reach + "\n" + networkNote) {
                    TVSettingsToggle(title: L10n.text("Connect from Anywhere"), isOn: fromAnywhere)
                    if server.usesRelay { TVSettingsToggle(title: L10n.text("Cloudflare Tunnel"), isOn: throughCloudflare) }
                    if server.usesRelay, needsSignIn { TVSettingsLink(title: L10n.text("Sign In to Yingxia")) { AccountView() } }
                    TVSettingsAction(title: L10n.text("New Key")) { server.renewKey() }
                }
            }
        }
    }
    #else
    /// Every row here keeps its place while agents work: the latest activity has room for three from the start, and all of
    /// it and the server's details are pages of their own.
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
                    AssistantCopyRow(symbol: "doc.on.doc", tint: .blue, title: L10n.text("Copy Prompt"), text: server.prompt)
                        .accessibilityIdentifier("assistant.server.prompt")
                    ShareLink(item: server.prompt) { BackupActionLabel(symbol: "square.and.arrow.up", tint: .green, title: L10n.text("Share…")) }
                        .tint(.primary)
                }
                SettingsGroup(title: L10n.text("Activity")) {
                    AssistantServerLatest()
                    FormLink(symbol: "clock.arrow.circlepath", tint: .orange, title: L10n.text("All Activity")) { AssistantServerActivityView() }
                        .accessibilityIdentifier("assistant.server.activity")
                }
                SettingsGroup(footer: server.readOnly ? Self.readOnlyNote : Self.asksNote) {
                    Toggle(isOn: readOnly) { FormLabel(symbol: "lock.fill", tint: .orange, title: L10n.text("Read-Only Mode")) }
                        .settingsSwitch()
                        .accessibilityIdentifier("assistant.server.readOnly")
                    if !server.readOnly {
                        Toggle(isOn: asks) { FormLabel(symbol: "hand.raised.fill", tint: .orange, title: L10n.text("Ask Before Changes")) }
                            .settingsSwitch()
                            .accessibilityIdentifier("assistant.server.asks")
                    }
                }
                SettingsGroup(footer: networkNote) {
                    Toggle(isOn: fromAnywhere) { FormLabel(symbol: "globe", tint: .blue, title: L10n.text("Connect from Anywhere"), subtitle: reach) }
                        .settingsSwitch()
                        .accessibilityIdentifier("assistant.server.relay")
                    if server.usesRelay {
                        Toggle(isOn: throughCloudflare) {
                            FormLabel(symbol: "cloud.fill", tint: .blue, title: L10n.text("Cloudflare Tunnel"))
                        }
                        .settingsSwitch()
                        .accessibilityIdentifier("assistant.server.tunnel")
                    }
                    if server.usesRelay, needsSignIn {
                        FormLink(symbol: "person.crop.circle", tint: .blue, title: L10n.text("Sign In to Yingxia")) { AccountView() }
                    }
                    FormLink(symbol: "server.rack", tint: .blue, title: L10n.text("MCP Server")) { AssistantServerDetailsView() }
                        .accessibilityIdentifier("assistant.server.details")
                }
            }
        }
    }

    /// iOS stops the server with the app unless it is kept running (`BackgroundRun`); the Mac doesn't.
    private static var openNote: String {
        #if os(iOS)
        " " + L10n.text("Leave this page open and you can use other apps: the agent stays connected, which uses more battery.")
        #else
        ""
        #endif
    }
    #endif
}

/// Connect Agents and the pages it leads to: while one is open the agent stays connected, also with another app in front.
private struct AssistantServerPage: ViewModifier {
    private let server = AssistantServer.shared
    func body(content: Content) -> some View {
        content
            // The network changes while the page is open: another Wi-Fi is joined.
            .task { while !Task.isCancelled { server.look(); try? await Task.sleep(for: .seconds(3)) } }
            #if os(iOS)
            .onAppear { server.page(opens: true) }
            .onDisappear { server.page(opens: false) }
            #endif
    }
}

/// What agents did last, newest first, always as tall as three: a new one comes in at the top and the oldest leaves.
private struct AssistantServerLatest: View {
    private let server = AssistantServer.shared
    private static let count = 3
    #if os(tvOS)
    private let height: CGFloat = 56
    #else
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 40
    #endif

    var body: some View {
        let visits = Array(server.visits.prefix(Self.count))
        VStack(spacing: 0) {
            ForEach(visits) { visit in
                AssistantServerVisit(visit: visit).frame(height: height)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .frame(height: height * CGFloat(Self.count), alignment: .top)
        .clipped()
        .overlay { if visits.isEmpty { Text(L10n.text("Nothing Yet")).foregroundStyle(.secondary).transition(.opacity) } }
        .animation(ContinuousMotion.rows, value: visits.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant.server.latest")
    }
}

#if !os(tvOS)
/// Connect Agents › Activity: what agents did since Yingxia opened, newest first.
private struct AssistantServerActivityView: View {
    private let server = AssistantServer.shared
    var body: some View {
        SettingsPage(title: L10n.text("Activity"), glassCards: true) {
            SettingsGroup(footer: L10n.text("The last 20 things agents did since Yingxia opened.")) {
                if server.visits.isEmpty { Text(L10n.text("Nothing Yet")).foregroundStyle(.secondary) }
                ForEach(server.visits) { AssistantServerVisit(visit: $0) }
            }
        }
        .animation(ContinuousMotion.rows, value: server.visits.first?.id)
        .modifier(AssistantServerPage())
    }
}

/// Connect Agents › MCP Server: for MCP clients that connect to an address themselves.
private struct AssistantServerDetailsView: View {
    private let server = AssistantServer.shared

    var body: some View {
        SettingsPage(title: L10n.text("MCP Server"), glassCards: true) {
            SettingsGroup(footer: L10n.text("For MCP clients that take an address: send the key as a bearer token. The prompt needs none of this.")) {
                if let url = server.farAddress {
                    AssistantCopyRow(symbol: "link", tint: .indigo, title: L10n.text("Internet Address"),
                                     shown: L10n.text(server.isFarReady ? "Connected" : "Connecting…"), text: url)
                }
                #if os(macOS)
                address("desktopcomputer", L10n.text("This Mac"), "127.0.0.1")
                #endif
                if server.takesKeyOnWiFi { ForEach(server.addresses.local, id: \.self) { address("wifi", "Wi-Fi", $0) } }
                AssistantCopyRow(symbol: "key.fill", tint: .orange, title: L10n.text("Key"), shown: "••••••••", text: server.key)
            }
            SettingsGroup(footer: L10n.text("Others on the Wi-Fi could read the key, so turn this on only at home. The prompt works without it and never sends the key.")) {
                Toggle(isOn: Binding(get: { server.takesKeyOnWiFi }, set: { on in withAnimation(ContinuousMotion.settle) { server.takesKeyOnWiFi = on } })) {
                    FormLabel(symbol: "wifi", tint: .blue, title: L10n.text("Accept the Key over Wi-Fi"))
                }
                .settingsSwitch()
            }
            SettingsGroup(footer: L10n.text("Agents that have the old key or address can no longer connect. Copy the prompt again for yours.")) {
                Button { withAnimation(ContinuousMotion.settle) { server.renewKey() } } label: {
                    BackupActionLabel(symbol: "arrow.clockwise", tint: .green, title: L10n.text("New Key"))
                }
                .formRowButton().tint(.primary)
            }
        }
        .modifier(AssistantServerPage())
    }

    private func address(_ symbol: String, _ title: String, _ host: String) -> some View {
        let url = AgentServerAddresses.url(host)
        return AssistantCopyRow(symbol: symbol, tint: .blue, title: title, shown: url, text: url)
    }
}

/// A row that copies `text` and says so for a moment; `shown` is its value otherwise.
private struct AssistantCopyRow: View {
    let symbol: String
    let tint: Color
    let title: String
    var shown: String?
    let text: String
    @State private var copies = 0
    @State private var copied = false

    var body: some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            // Also on the viewer's Mac, through Universal Clipboard: the agent is usually there.
            UIPasteboard.general.string = text
            #endif
            copies += 1
            withAnimation(ContinuousMotion.settle) { copied = true }
        } label: {
            BackupActionLabel(symbol: symbol, tint: tint, title: title, value: copied ? L10n.text("Copied") : shown)
        }
        .formRowButton().tint(.primary)
        .task(id: copies) {
            guard copies > 0, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            withAnimation(ContinuousMotion.settle) { copied = false }
        }
    }
}
#endif

/// One call of an agent, as the assistant's chat words it.
private struct AssistantServerVisit: View {
    let visit: AssistantServer.Visit
    static func words(_ visit: AssistantServer.Visit) -> String {
        let activity = AssistantActivity(visit.call)
        return visit.ended && !visit.failed ? activity.done : activity.running
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AssistantActivity(visit.call).symbol).frame(width: 26).foregroundStyle(.secondary)
            Text(Self.words(visit)).lineLimit(1)
            Spacer(minLength: 8)
            if visit.failed { Text(L10n.text(visit.refused ? "Not Allowed" : "Failed")).foregroundStyle(Brand.amber) }
            else if visit.ended { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityHidden(true) }
            else { ProgressView().appControlSize(.small) }
        }
        .font(AssistantMetrics.detail)
        .accessibilityElement(children: .combine)
    }
}

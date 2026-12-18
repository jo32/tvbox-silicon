#if !os(tvOS)
import SwiftUI
import TVCore

/// The service and display controls over the playing video, and the service ones on Settings › Danmaku.
/// Sections rather than another form, so playback can add matching, timing and file controls.
struct DanmakuServiceSettings: View {
    /// Settings › Danmaku Settings has its own display rows, and Show Danmaku is the switch right above its link (#1117).
    var showsSwitch = true
    var showsDisplay = true
    @AppStorage(DanmakuPreference.key) private var enabled = true
    @AppStorage(DanmakuService.serverKey) private var server = CatalogDanmakuClient.defaultServer
    @AppStorage(DanmakuService.automaticKey) private var automatic = true
    @AppStorage(DanmakuService.preferredSourceKey) private var preferredSource = ""
    @AppStorage(DanmakuService.officialLookupKey) private var officialLookup = true; @AppStorage(DanmakuService.titleMatchingModeKey) private var titleMatchingMode = DanmakuTitleMatchingMode.smart.rawValue
    /// The servers asked in order (#1408), and an address being added. Adding saves without a forced test (#4492).
    @State private var servers = DanmakuService.servers()
    @State private var address = ""
    @State private var checking: String?
    @State private var tested: String?
    @State private var failure: String?
    @State private var saved = false

    var body: some View {
        Group {
        SettingsCardSection {
            if showsSwitch {
                Toggle(isOn: $enabled) {
                    FormLabel(symbol: "text.bubble.fill", tint: .teal, title: L10n.text("Show Danmaku"))
                }
                    .settingsSwitch().accessibilityIdentifier("danmaku.enabled")
            }
            Toggle(isOn: Binding(
                get: { automatic },
                set: { save(server: server, source: source, automatic: $0) })) {
                FormLabel(symbol: "wand.and.stars", tint: .purple, title: L10n.text("Automatically match the current episode"))
            }
                .settingsSwitch().accessibilityIdentifier("danmaku.automatic")
            Picker(selection: Binding(
                get: { source },
                set: { save(server: server, source: $0, automatic: automatic) })) {
                ForEach(DanmakuProvider.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            } label: {
                FormLabel(symbol: "star.fill", tint: .orange, title: L10n.text("Preferred Source Platform"))
            }
            .accessibilityIdentifier("danmaku.preferredSource")
                Picker(selection: Binding(
                    get: { titleMatchingMode },
                    set: { mode in titleMatchingMode = mode; NotificationCenter.default.post(name: DanmakuService.changed, object: nil) })) {
                    Text(L10n.text("Smart Matching")).tag(DanmakuTitleMatchingMode.smart.rawValue)
                    Text(L10n.text("Precise Matching")).tag(DanmakuTitleMatchingMode.precise.rawValue)
                } label: {
                    FormLabel(symbol: "scope", tint: .teal, title: L10n.text("Title Matching"))
                }
                .accessibilityIdentifier("danmaku.titleMatchingMode")
        } header: { Text(L10n.text("Danmaku Service")) }
          footer: { Text(L10n.text("Matching comments appear automatically. If none match or the service is unavailable, the video stays clear.")) }

        // The official server's fallback sends episode pages to other services; say so, and let it be turned off.
        if servers.contains(CatalogDanmakuClient.defaultServer) {
            SettingsCardSection {
                Toggle(isOn: $officialLookup) {
                    FormLabel(symbol: "magnifyingglass", tint: .blue, title: L10n.text("Find official episodes for dmku"))
                }
                    .settingsSwitch().accessibilityIdentifier("danmaku.officialLookup")
            } header: {
                EmptyView()
            } footer: { Text(DanmakuService.officialLookupNote) }
        }

        SettingsCardSection {
            ForEach(Array(servers.enumerated()), id: \.element) { index, server in
                HStack {
                    Label { Text(DanmakuService.title(for: server)) } icon: { SettingsIcon(symbol: "server.rack", tint: .indigo) }
                    Spacer()
                    // #4492: test on demand instead of before adding. The built-in service needs no probe.
                    if server != CatalogDanmakuClient.defaultServer {
                        Button {
                            Task { await test(server) }
                        } label: {
                            if checking == server {
                                ProgressView().controlSize(.small)
                            } else {
                                // A word, not an icon: the servers note tells people to "use Test" on a server.
                                Text(L10n.text("Test")).accessibilityLabel(L10n.text("Test Server"))
                            }
                        }
                        #if os(iOS)
                        // In a form row a default-style button takes a tap anywhere in the row (#1053): only the word runs the test.
                        .buttonStyle(.borderless)
                        #endif
                        .disabled(checking != nil)
                        .accessibilityIdentifier("danmaku.server.test.\(index)")
                    }
                    if servers.count > 1 {
                        Menu {
                            Button(L10n.text("Move Up")) { change { try DanmakuService.move(server, to: index - 1) } }.disabled(index == 0)
                            Button(L10n.text("Move Down")) { change { try DanmakuService.move(server, to: index + 1) } }.disabled(index == servers.count - 1)
                            Button(L10n.text("Remove"), role: .destructive) { change { try DanmakuService.remove(server) } }
                        } label: {
                            Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.text("Order"))
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        #endif
                        .accessibilityIdentifier("danmaku.server.menu.\(index)")
                    }
                }
            }
            TextField(L10n.text("Danmaku server URL"), text: $address,
                      prompt: Text(L10n.text("Danmaku server URL")))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never).keyboardType(.URL)
                #endif
                .onSubmit(add)
                .accessibilityIdentifier("danmaku.server")
            HStack {
                Button(L10n.text("Add Server"), action: add)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("danmaku.server.save")
                if !servers.contains(CatalogDanmakuClient.defaultServer) {
                    Button(L10n.text("Add Built-in Services")) {
                        change { try DanmakuService.save(servers: servers + [CatalogDanmakuClient.defaultServer]) }
                    }
                    .accessibilityIdentifier("danmaku.server.reset")
                }
            }
            #if os(iOS)
            // Two buttons in one form row: with the row's default style a tap anywhere in it ran both (#1053).
            // Borderless buttons each take only their own taps.
            .buttonStyle(.borderless)
            #endif
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("danmaku.server.error")
            } else if let tested {
                Text(tested).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("danmaku.server.tested")
            } else if saved {
                Text(L10n.text("Danmaku service settings saved."))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("danmaku.server.saved")
            }
        } header: { Text(L10n.text("Danmaku Servers")) }
          footer: { Text(DanmakuService.serversNote) }

        if showsDisplay {
            SettingsCardSection {
                DanmakuDisplaySettings()
            } header: {
                Text(L10n.text("Danmaku Display"))
            } footer: {
                EmptyView()
            }
        }
        }
        .onChange(of: address) { _, _ in failure = nil; tested = nil; saved = false }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in servers = DanmakuService.servers() }
    }

    private var source: DanmakuProvider { DanmakuProvider(rawValue: preferredSource) ?? .automatic }

    /// Save the address after a local format check only (#4492). A slow or cold-starting server must still be
    /// addable; testing is a separate, manual action on the row below.
    private func add() {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        do {
            let added = try DanmakuService.normalized(typed)
            try DanmakuService.save(servers: DanmakuService.servers() + [added])
            address = ""; failure = nil; tested = nil; saved = true
        } catch {
            failure = error.localizedDescription; saved = false
        }
    }

    /// #4492: probe a saved server only when asked, so a slow first response can't stop it being saved.
    private func test(_ server: String) async {
        guard checking == nil else { return }
        checking = server; failure = nil; tested = nil; saved = false
        do {
            _ = try await DanmakuService.check(server)
            tested = L10n.text("Server responded to the test.")
        } catch {
            failure = error.localizedDescription
        }
        checking = nil
    }

    private func change(_ edit: () throws -> Void) {
        do { try edit(); failure = nil; tested = nil; saved = true } catch { failure = error.localizedDescription; saved = false }
    }

    private func save(server address: String, source: DanmakuProvider, automatic: Bool) {
        do {
            try DanmakuService.save(server: address, preferredSource: source, automatic: automatic)
            failure = nil; saved = true
        } catch {
            failure = error.localizedDescription; saved = false
        }
    }
}
#endif

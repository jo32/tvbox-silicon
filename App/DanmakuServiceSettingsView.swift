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
    @AppStorage(DanmakuService.officialLookupKey) private var officialLookup = true
    /// The servers asked in order (#1408), and an address being added. Adding saves without a forced test (#4492).
    @State private var servers = DanmakuService.servers()
    @AppStorage(ViewerDanmaku.enabledKey) private var viewers = true
    @AppStorage(ViewerDanmaku.openKey) private var viewersOpen = false
    @State private var hiddenPeople = ViewerDanmaku.hiddenPeople.count
    /// The names given to them (#5546): read again with the list, since renaming leaves the list as it was.
    @State private var names = DanmakuService.names()
    @State private var address = ""
    @State private var checking: String?
    @State private var tested: String?
    @State private var failure: String?
    @State private var saved = false
    @State private var copied = false
    /// The server being named (#5546), and the name typed for it.
    @State private var renaming: String?
    @State private var draftName = ""
    #if os(iOS)
    /// iPhone and iPad show the drag handles only under Edit, as the Settings pages that arrange rows do (#5546).
    @State private var editMode: EditMode = .inactive
    #endif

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
        } header: { Text(L10n.text("Danmaku Service")) }
          footer: { Text(L10n.text("Matching comments appear automatically. If none match or the service is unavailable, the video stays clear.")) }

        // Only once the server has said it is open.
        if viewersOpen {
            SettingsCardSection {
                Toggle(isOn: $viewers) {
                    FormLabel(symbol: "person.2.fill", tint: .teal, title: L10n.text("Comments from Yingxia Viewers"))
                }
                    .settingsSwitch().accessibilityIdentifier("danmaku.viewers")
                if hiddenPeople > 0 {
                    Button {
                        ViewerDanmaku.hiddenPeople = []
                        withAnimation(ContinuousMotion.rows) { hiddenPeople = 0 }
                    } label: {
                        FormLabel(symbol: "eye.slash", tint: .teal, title: L10n.text("Show Hidden People Again: %lld", hiddenPeople))
                    }
                }
            } header: { EmptyView() } footer: { Text(ViewerDanmaku.note) }
        }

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
                    Label {
                        // A named server shows its host under the name, so two on one host can still be told apart (#5546).
                        if let given = names[server] {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(given).lineLimit(1)
                                Text(DanmakuService.host(for: server)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } else {
                            Text(DanmakuService.host(for: server))
                        }
                    } icon: { SettingsIcon(symbol: "server.rack", tint: .indigo) }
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
                    // Naming and copying apply to a lone server too (#5546); moving and removing need another.
                    Menu {
                        Button(L10n.text("Rename Server")) { draftName = names[server] ?? ""; renaming = server }
                            .accessibilityIdentifier("danmaku.server.rename.\(index)")
                        Button(L10n.text("Copy Address")) { copy(server) }
                            .accessibilityIdentifier("danmaku.server.copy.\(index)")
                        if servers.count > 1 {
                            Divider()
                            Button(L10n.text("Move to Top")) { change { try DanmakuService.move(server, to: 0) } }.disabled(index == 0)
                            Button(L10n.text("Move Up")) { change { try DanmakuService.move(server, to: index - 1) } }.disabled(index == 0)
                            Button(L10n.text("Move Down")) { change { try DanmakuService.move(server, to: index + 1) } }.disabled(index == servers.count - 1)
                            Button(L10n.text("Move to Bottom")) { change { try DanmakuService.move(server, to: servers.count - 1) } }
                                .disabled(index == servers.count - 1)
                            Button(L10n.text("Remove"), role: .destructive) { change { try DanmakuService.remove(server) } }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.text("More"))
                    }
                    #if os(macOS)
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    #endif
                    .accessibilityIdentifier("danmaku.server.menu.\(index)")
                }
            }
            // #5546: a drag puts a server where it goes in one move, instead of Move Up again and again.
            .onMove { offsets, destination in change { try DanmakuService.move(fromOffsets: offsets, toOffset: destination) } }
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
            } else if copied {
                Text(L10n.text("Copied")).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("danmaku.server.copied")
            } else if saved {
                Text(L10n.text("Danmaku service settings saved."))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("danmaku.server.saved")
            }
        } header: {
            #if os(iOS)
            HStack(spacing: 8) {
                Text(L10n.text("Danmaku Servers"))
                Spacer()
                // #5546: without Edit the form row has no drag handle, so the drag couldn't be reached.
                if servers.count > 1 {
                    Button(editMode.isEditing ? L10n.text("Done") : L10n.text("Edit")) {
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("danmaku.server.edit")
                }
            }
            #else
            Text(L10n.text("Danmaku Servers"))
            #endif
        } footer: { Text(DanmakuService.serversNote) }
        #if os(iOS)
        .environment(\.editMode, $editMode)
        .onChange(of: servers.count) { _, count in if count <= 1 { editMode = .inactive } }
        #endif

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
        .onChange(of: address) { _, _ in failure = nil; tested = nil; saved = false; copied = false }
        .alert(L10n.text("Rename Server"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.text("Name"), text: $draftName)
            Button(L10n.text("Cancel"), role: .cancel) { renaming = nil }
            Button(L10n.text("Save")) {
                if let server = renaming { DanmakuService.rename(server, to: draftName); failure = nil; tested = nil; copied = false; saved = true }
                renaming = nil
            }
        } message: {
            Text(L10n.text("Leave the name empty to show the server's address again."))
        }
        .onReceive(NotificationCenter.default.publisher(for: DanmakuService.changed)) { _ in
            servers = DanmakuService.servers(); names = DanmakuService.names()
        }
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
        copied = false
        do { try edit(); failure = nil; tested = nil; saved = true } catch { failure = error.localizedDescription; saved = false }
    }

    /// The whole saved address, token included, put on the pasteboard only when asked (#5546): to add the same server
    /// on another device. It isn't shown or logged.
    private func copy(_ server: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(server, forType: .string)
        #else
        UIPasteboard.general.string = server
        #endif
        failure = nil; tested = nil; saved = false; copied = true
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

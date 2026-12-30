import SwiftUI
import TVCore

/// The server being added or edited on Sources › Music › Music Servers, and signing in to it.
@MainActor @Observable final class MusicServerDraft {
    var name = ""
    var address = ""
    var username = ""
    var password = ""
    var quality = MusicServerQuality.original
    var cellularQuality = MusicServerQuality.original
    private(set) var busy = false
    var message: String?
    /// The server edited; nil while adding one.
    let editing: MusicServer?

    init(_ server: MusicServer? = nil) {
        editing = server
        if let server {
            name = server.name; address = server.address; username = server.username
            quality = server.quality; cellularQuality = server.cellularQuality
        }
    }

    var canSave: Bool {
        !busy && MusicServer.normalized(address: address) != nil && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (editing != nil || !password.isEmpty)
    }

    /// Signs in and saves; true when it worked. An edit that changes only the name or qualities saves without asking.
    func save() async -> Bool {
        var server = editing ?? MusicServer(address: address, username: username)
        server.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        server.quality = quality; server.cellularQuality = cellularQuality
        let address = MusicServer.normalized(address: self.address) ?? self.address
        if let editing, editing.address == address, editing.username == username.trimmingCharacters(in: .whitespaces), password.isEmpty {
            MusicServerLibrary.shared.update(server)
            return true
        }
        server.address = address; server.username = username
        busy = true; message = nil
        defer { busy = false }
        do {
            try await MusicServerLibrary.shared.save(server, password: password.isEmpty ? nil : password)
            password = ""
            return true
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    static var note: String {
        L10n.text("Navidrome, Airsonic, gonic, LMS, Ampache and other servers with the Subsonic API. Songs you like here are starred on the server, and plays count there.")
    }
    static var cellularNote: String {
        L10n.text("On cellular data, songs stream as the second quality. MP3 needs the server to convert songs.")
    }
}

#if os(tvOS)
/// Music Servers on Apple TV (Sources › Music): each server's qualities and Remove; a new one from its address,
/// user name and password, then Connect.
struct MusicServersSection: View {
    @State private var draft = MusicServerDraft()
    var body: some View {
        let own = MusicOwnModel.shared
        TVSettingsSection(footer: [draft.message, MusicServerDraft.note].compactMap { $0 }.joined(separator: "\n\n")) {
            ForEach(own.servers) { server in
                TVSettingsAction(title: server.displayName, value: server.quality.name) {
                    var changed = server
                    let all = MusicServerQuality.allCases
                    changed.quality = all[((all.firstIndex(of: server.quality) ?? 0) + 1) % all.count]
                    MusicServerLibrary.shared.update(changed)
                }
                TVSettingsAction(title: L10n.text("Remove “%@”", server.displayName), destructive: true) { MusicServerLibrary.shared.remove(server.id) }
            }
            TVSettingsField(title: L10n.text("Server Address"), text: $draft.address, placeholder: "http://192.168.1.2:4533")
            TVSettingsField(title: L10n.text("User Name"), text: $draft.username)
            TVSettingsField(title: L10n.text("Password"), text: $draft.password, secret: true)
            TVSettingsAction(title: L10n.text("Connect"), busy: draft.busy) {
                Task { if await draft.save() { draft = MusicServerDraft() } }
            }
            .disabled(!draft.canSave)
        }
        .id("music.settings.servers")
    }
}
#else
/// Music Servers (Sources › Music): each server opens its editor; Add Server opens an empty one.
struct MusicServersSection: View {
    @State private var editing: MusicServerDraft?
    var body: some View {
        let own = MusicOwnModel.shared
        Section {
            ForEach(own.servers) { server in
                Button { editing = MusicServerDraft(server) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.displayName).foregroundStyle(.primary)
                            Text([server.summary, server.username].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("music.settings.server.\(server.id)")
            }
            // The sheet hangs off this one row: a Form spreads a Section's modifiers over every row in it.
            Button(L10n.text("Add Server…")) { editing = MusicServerDraft() }
                .accessibilityIdentifier("music.settings.addServer")
                .id("music.settings.addServer")
                .sheet(item: $editing) { MusicServerEditor(draft: $0) }
                #if DEBUG
                .task {
                    // After Music Settings has come up, and the QA server is in (MusicView's own task adds it).
                    guard MusicOwnQA.opensEditor else { return }
                    try? await Task.sleep(for: .seconds(2))
                    editing = MusicServerDraft(MusicOwnModel.shared.servers.first)
                }
                #endif
        } footer: {
            Text(MusicServerDraft.note)
        }
    }
}

extension MusicServerDraft: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// Adding or editing a server: its address, account and stream qualities.
struct MusicServerEditor: View {
    @Bindable var draft: MusicServerDraft
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MusicSheet(title: draft.editing == nil ? L10n.text("Add Server") : draft.editing?.displayName ?? "", symbol: "server.rack") {
            Form {
                Section {
                    field(L10n.text("Server Address"), text: $draft.address, prompt: "http://192.168.1.2:4533", url: true)
                    field(L10n.text("User Name"), text: $draft.username, prompt: "")
                    SecureField(L10n.text("Password"), text: $draft.password,
                                prompt: Text(draft.editing == nil ? L10n.text("Required") : L10n.text("Unchanged")))
                        .accessibilityIdentifier("music.server.password")
                    field(L10n.text("Name"), text: $draft.name, prompt: MusicServer.normalized(address: draft.address).flatMap { URL(string: $0)?.host() } ?? "")
                } footer: {
                    if let message = draft.message {
                        Text(message).foregroundStyle(Brand.amber)
                    } else {
                        Text(MusicServerDraft.note)
                    }
                }
                Section {
                    Picker(L10n.text("Stream Quality"), selection: $draft.quality) {
                        ForEach(MusicServerQuality.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    #if os(iOS)
                    Picker(L10n.text("On Cellular Data"), selection: $draft.cellularQuality) {
                        ForEach(MusicServerQuality.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    #endif
                } footer: {
                    #if os(iOS)
                    Text(MusicServerDraft.cellularNote)
                    #endif
                }
                Section {
                    Button {
                        Task { if await draft.save() { dismiss() } }
                    } label: {
                        HStack {
                            Text(draft.editing == nil ? L10n.text("Connect") : L10n.text("Save"))
                            if draft.busy { Spacer(); ProgressView().appControlSize(.small) }
                        }
                    }
                    .disabled(!draft.canSave)
                    .accessibilityIdentifier("music.server.save")
                    if let server = draft.editing {
                        Button(L10n.text("Remove Server"), role: .destructive) {
                            MusicServerLibrary.shared.remove(server.id)
                            dismiss()
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #else
            // Opened from Sources › Music › Music Servers, whose page hides its Form's background: the sheet's own Form
            // inherited that, white rows on a white sheet on iOS 17 (#6665).
            .scrollContentBackground(.visible)
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, url: Bool = false) -> some View {
        TextField(title, text: text, prompt: prompt.isEmpty ? nil : Text(prompt))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never).keyboardType(url ? .URL : .default)
            #endif
    }
}

/// Local Music (Sources › Music): the folders indexed, Add Folder and Rescan.
struct MusicLocalFoldersSection: View {
    @State private var picking = false
    @State private var failure: String?
    var body: some View {
        let own = MusicOwnModel.shared
        Section {
            ForEach(own.folders) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder.name)
                        Text(MusicCount.songs(folder.songs)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !folder.isDocuments {
                        Button(role: .destructive) { own.removeFolder(folder.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("Remove “%@”", folder.name))
                    }
                }
            }
            // The importer hangs off this one row: a Form spreads a Section's modifiers over every row in it.
            Button(L10n.text("Add Folder…")) { picking = true }
                .accessibilityIdentifier("music.settings.addFolder")
                .id("music.settings.addFolder")
                .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                    switch result {
                    case .success(let url):
                        do { try own.addFolder(url); failure = nil } catch { failure = error.localizedDescription }
                    case .failure(let error): failure = error.localizedDescription
                    }
                }
            HStack {
                Button(L10n.text("Rescan")) { Task { await own.scanLocal(force: true) } }.disabled(own.scan != nil)
                if let scan = own.scan {
                    Spacer()
                    Text(L10n.text("Indexing… %lld songs found", scan.found)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(Brand.amber) }
        } footer: {
            Text(MusicLocalView.emptyMessage)
        }
    }
}
#endif

// MARK: Music on the Sources page

/// Where songs come from, each a page off Sources › Music with the app's other sources. They were sections of Music
/// Settings, which now only links to Sources (`MusicSettingsView.openSources`).
enum MusicSourceKind: String, CaseIterable, Identifiable {
    /// Play Order leads (owner 12-16): every source that can play another song's audio, in one order the listener
    /// drags. Then the recommended subscription's channels, asked first unless the listener reorders them.
    case order, channels, lx, extensions, spiders, radio, servers, local
    var id: String { rawValue }

    /// The kinds this device has: Apple TV has no folders of its own.
    static var shown: [MusicSourceKind] {
        #if os(tvOS)
        [.order, .channels, .lx, .extensions, .spiders, .radio, .servers]
        #else
        allCases
        #endif
    }

    var title: String {
        switch self {
        case .order: L10n.text("Play Order")
        case .channels: L10n.text("Recommended Channels")
        case .lx: L10n.text("LX Music Sources")
        case .extensions: L10n.text("Music Extensions")
        case .spiders: L10n.text("Spider Sources")
        case .radio: L10n.text("Radio Sources")
        case .servers: L10n.text("Music Servers")
        case .local: L10n.text("Local Music")
        }
    }
    /// The row's Kubai artwork on the Sources page (Assets.xcassets/Kubai).
    var icon: String {
        switch self {
        case .order: "k-sort-indigo"
        case .channels: "k-radio-tower-coral"
        case .lx: "k-music-pink"
        case .extensions: "k-package-purple"
        case .spiders: "k-playlist-indigo"
        case .radio: "k-radio-tower-red"
        case .servers: "k-server-teal"
        case .local: "k-folder-blue"
        }
    }
    var tint: Color {
        switch self {
        case .order: .indigo
        case .channels: .orange
        case .lx: .pink
        case .extensions: .purple
        case .spiders: .indigo
        case .radio: .red
        case .servers: .teal
        case .local: .blue
        }
    }
    /// One line under the page's title: what this kind of source does.
    var subtitle: String {
        switch self {
        case .order: L10n.text("The order every music source is tried in for a song's audio.")
        case .channels: L10n.text("Music services the recommended subscription uses to find a song's audio.")
        case .lx: L10n.text("Scripts that find a song's audio when the channels can't.")
        case .extensions: L10n.text("Scripts with their own charts, playlists and search.")
        case .spiders: L10n.text("Sources from your subscriptions, used for music.")
        case .radio: L10n.text("Stations and radio playlists, played live in Music.")
        case .servers: L10n.text("Your own music on Navidrome and other Subsonic servers.")
        case .local: L10n.text("Music files in folders on this device.")
        }
    }
    /// The page's symbol on Apple TV.
    var symbol: String {
        switch self {
        case .order: "arrow.up.arrow.down"
        case .channels: "antenna.radiowaves.left.and.right"
        case .lx: "music.note"
        case .extensions: "puzzlepiece.extension.fill"
        case .spiders: "ant.fill"
        case .radio: "radio.fill"
        case .servers: "server.rack"
        case .local: "folder.fill"
        }
    }
}

/// One kind of music source on its own page. On iPhone, iPad and Mac LX Music sources and music extensions are cards
/// with their own pages and an Add sheet; Apple TV keeps its settings list.
struct MusicSourcesPage: View {
    @Environment(Store.self) private var store
    let kind: MusicSourceKind
    /// Radio, opened to add the first station.
    var adds = false
    var body: some View {
        page
            #if os(iOS)
            // Play Order is a reorderable list: in edit mode its rows show the grab handle (`MusicOrderSection`).
            .environment(\.editMode, kind == .order ? .constant(.active) : nil)
            #endif
    }

    private var page: some View {
        SettingsPage(title: kind.title, symbol: kind.symbol, subtitle: kind.subtitle, glassCards: true) {
            switch kind {
            case .order:
                #if os(tvOS)
                MusicSearchOrderTVSections()
                #else
                MusicPlayOrderSections()
                #endif
            case .channels: MusicChannelsSection()
            #if os(tvOS)
            case .lx: MusicLXSourcesSection()
            case .extensions: MusicExtensionsSection()
            #else
            case .lx: MusicLXSourcesPageContent()
            case .extensions: MusicExtensionsPageContent()
            #endif
            case .spiders: MusicSpiderSourcesSection()
            case .radio: MusicRadioSourcesSection(adds: adds)
            case .servers: MusicServersSection()
            case .local:
                #if os(tvOS)
                EmptyView()
                #else
                MusicLocalFoldersSection()
                #endif
            }
            // A music source that stopped working is usually its subscription's copy gone stale (#5794): the
            // refresh the Sources library has, on the pages whose sources come from subscriptions. LX Music sources and
            // extensions have an Update All of their own, and servers and folders have nothing to fetch.
            if kind == .channels || kind == .spiders, !store.subscriptions.isEmpty {
                SettingsGroup(footer: L10n.text("Fetches every subscription again, so a music source that stopped working picks up its new address.")) {
                    SettingsActionRow(symbol: "arrow.clockwise", tint: .blue, title: L10n.text("Refresh Subscriptions"), busy: store.importing) {
                        Task { await store.refreshSubscriptions() }
                    }
                    .disabled(store.importing)
                    .accessibilityIdentifier("musicSources.refreshSubscriptions")
                }
            }
        }
    }
}

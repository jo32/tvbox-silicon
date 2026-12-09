import SwiftUI
import TVCore

/// The server being added or edited in Music Settings, and signing in to it.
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
/// Music Servers in Music Settings on Apple TV: each server's qualities and Remove; a new one from its address,
/// user name and password, then Connect.
struct MusicServersSection: View {
    @State private var draft = MusicServerDraft()
    #if DEBUG
    /// `-qaMusicSettingsScroll` focuses Server Address, which scrolls the page down to this section.
    @FocusState private var qaFocused: Bool
    #endif
    var body: some View {
        let own = MusicOwnModel.shared
        TVSettingsSection(title: L10n.text("Music Servers"), footer: [draft.message, MusicServerDraft.note, MusicServerDraft.cellularNote].compactMap { $0 }.joined(separator: "\n\n")) {
            ForEach(own.servers) { server in
                TVSettingsAction(title: server.displayName, value: server.quality.name) {
                    var changed = server
                    let all = MusicServerQuality.allCases
                    changed.quality = all[((all.firstIndex(of: server.quality) ?? 0) + 1) % all.count]
                    MusicServerLibrary.shared.update(changed)
                }
                TVSettingsAction(title: L10n.text("Remove “%@”", server.displayName), destructive: true) { MusicServerLibrary.shared.remove(server.id) }
            }
            TVSettingsField(title: L10n.text("Server Address"), text: $draft.address, emptyValue: "http://192.168.1.2:4533")
                #if DEBUG
                .focused($qaFocused)
                #endif
            TVSettingsField(title: L10n.text("User Name"), text: $draft.username)
            TVSettingsField(title: L10n.text("Password"), text: $draft.password, secret: true)
            TVSettingsAction(title: L10n.text("Connect"), busy: draft.busy) {
                Task { if await draft.save() { draft = MusicServerDraft() } }
            }
            .disabled(!draft.canSave)
        }
        #if DEBUG
        .task {
            guard UserDefaults.standard.string(forKey: "qaMusicSettingsScroll") != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            qaFocused = true
        }
        #endif
    }
}
#else
/// Music Servers in Music Settings: each server opens its editor; Add Server opens an empty one.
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
            Button(L10n.text("Add Server…")) { editing = MusicServerDraft() }
                .accessibilityIdentifier("music.settings.addServer")
                .id("music.settings.addServer")
        } header: {
            Text(L10n.text("Music Servers"))
        } footer: {
            Text(MusicServerDraft.note)
        }
        .sheet(item: $editing) { MusicServerEditor(draft: $0) }
        #if DEBUG
        .task {
            if MusicOwnQA.opensEditor {
                await MusicOwnQA.setUp()
                editing = MusicServerDraft(MusicOwnModel.shared.servers.first)
            }
        }
        #endif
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

/// Local Music in Music Settings: the folders indexed, Add Folder and Rescan.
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
                        Text(L10n.text("%lld songs", folder.songs)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !folder.isDocuments {
                        Button(role: .destructive) { own.removeFolder(folder.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.text("Remove “%@”", folder.name))
                    }
                }
            }
            Button(L10n.text("Add Folder…")) { picking = true }
                .accessibilityIdentifier("music.settings.addFolder")
                .id("music.settings.addFolder")
            HStack {
                Button(L10n.text("Rescan")) { Task { await own.scanLocal(force: true) } }.disabled(own.scan != nil)
                if let scan = own.scan {
                    Spacer()
                    Text(L10n.text("Indexing… %lld songs found", scan.found)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(Brand.amber) }
        } header: {
            Text(L10n.text("Local Music"))
        } footer: {
            Text(MusicLocalView.emptyMessage)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                do { try own.addFolder(url); failure = nil } catch { failure = error.localizedDescription }
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }
}
#endif

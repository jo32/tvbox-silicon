import SwiftUI
import TVCore
import UniformTypeIdentifiers

// Import Playlist (#3121, #4792 and the requests with them): a playlist link from a music app, or a list of songs, read
// and matched against the app's catalogs, reviewed, then saved as one of the listener's own playlists. Reached from My
// Playlists, the Music page and a playlist link pasted into Music's search field.

/// Import Playlist's file drop (#8533): on Apple TV while the input page shows, elsewhere once asked for, a small web page on the local network
/// (`LANDropServer`, as Add from Another Device) where a phone or computer browser picks a songs file — the way in on
/// Apple TV, which has no file picker, and for a file that lives on another computer. What arrives is read at once;
/// a good file waits for Use or Don't Use here, a bad one tells both sides why. The server stops when the import
/// starts, when the page closes or the app goes to the background, or after `LANDrop.lifetime`.
@MainActor @Observable final class MusicFileDropSession {
    enum Phase: Equatable {
        /// Not asked for: nothing listens.
        case idle
        case starting
        case listening(URL)
        case stopped(String)
    }

    private(set) var phase = Phase.idle
    private(set) var deadline: Date?
    /// A file that read as songs, waiting for Use or Don't Use.
    private(set) var received: (name: String, songs: [MusicImportSong])?
    /// A file that didn't read, as the page says why; the browser is told the same.
    private(set) var failure: String?
    @ObservationIgnored private var server: LANDropServer?
    @ObservationIgnored private var serverID = UUID()

    var address: URL? { if case .listening(let url) = phase { url } else { nil } }
    var isStopped: Bool { if case .stopped = phase { true } else { false } }

    func start() {
        guard server == nil else { return }
        failure = nil; deadline = nil
        guard let host = LANDrop.networkAddress() else {
            phase = .stopped(L10n.text("Connect this device to Wi-Fi or Ethernet first."))
            return
        }
        phase = .starting
        var code = LANDrop.newCode()
        #if DEBUG
        // `-qaLANCode 123456`: a known code, so QA can post to the page with curl.
        if let fixed = UserDefaults.standard.string(forKey: "qaLANCode"), fixed.count == 6, fixed.allSatisfy(\.isNumber) { code = fixed }
        #endif
        let id = UUID()
        serverID = id
        let onStop: @Sendable (LANDropServer.Stop) -> Void = { [weak self] reason in
            Task { @MainActor in self?.stopped(reason, id: id) }
        }
        let server = LANDropServer(code: code, onFile: { [weak self] name, data in
            Task { @MainActor in self?.receive(name, data: data, id: id) }
        }, onStop: onStop)
        self.server = server
        Task {
            do {
                let port = try await server.start()
                guard serverID == id, self.server != nil else { return }
                phase = .listening(URL(string: "http://\(host):\(port)/\(server.code)")!)
                deadline = .now.addingTimeInterval(server.lifetime)
                Diagnostics.shared.record(.info, "lan-drop", "listening port=\(port) purpose=songsFile")
            } catch {
                guard serverID == id else { return }
                self.server = nil
                phase = .stopped(L10n.text("Couldn't start: %@", error.localizedDescription))
            }
        }
    }

    /// Stops listening; `reason` is shown with Start Again.
    func stop(_ reason: String = "") {
        server?.stop()
        server = nil
        serverID = UUID()
        received = nil
        guard !isStopped, phase != .idle else { return }
        phase = .stopped(reason)
    }

    private func stopped(_ reason: LANDropServer.Stop, id: UUID) {
        guard id == serverID, server != nil else { return }
        server = nil
        switch reason {
        case .closed: phase = .stopped("")
        case .expired: phase = .stopped(L10n.text("Stopped after %lld minutes.", Int(LANDrop.lifetime / 60)))
        case .wrongCodes: phase = .stopped(L10n.text("Stopped after too many wrong codes."))
        case .failed(let message): phase = .stopped(L10n.text("Couldn't start: %@", message))
        }
    }

    /// A file arrived: read it at once. Songs wait for the viewer's answer here; anything else is a failure both
    /// sides can read, the browser's status page through the server.
    private func receive(_ name: String, data: Data, id: UUID) {
        guard id == serverID, server != nil else { return }
        failure = nil
        let ext = (name as NSString).pathExtension
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try MusicPlaylistFile.songs(from: data, kind: ext) } }.value
            guard id == serverID, server != nil else { return }
            switch result {
            case .success(let songs): received = (name, songs)
            case .failure(let error):
                let text = MusicPlaylistImportView.fileFailure(error)
                failure = text
                server?.update(.failed(text))
            }
        }
    }

    /// The viewer says Use: the browser is told it's in, and the server stops a few seconds later — long enough for
    /// the page's refresh to show it. Returns the file's name and songs for the import.
    func use() -> (name: String, songs: [MusicImportSong])? {
        guard let answer = received else { return nil }
        received = nil
        // The server leaves the session and stops itself in a few seconds, long enough for the browser's refreshing
        // status page to read the outcome; the input page is about to disappear, and its stop() must not find it.
        let closing = server
        server = nil
        closing?.update(.added(L10n.text("Importing %lld songs.", answer.songs.count)))
        Task {
            try? await Task.sleep(for: .seconds(5))
            closing?.stop()
        }
        phase = .stopped("")
        return answer
    }

    func decline() {
        guard received != nil else { return }
        received = nil
        server?.update(.declined)
    }

    /// The footer: when it stops, or why it stopped.
    var note: String {
        switch phase {
        case .idle: ""
        case .starting: L10n.text("Starting…")
        case .listening:
            L10n.text("Stops at %@, or when you leave this page. Nothing listens in the background.",
                      (deadline ?? .now).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
        case .stopped(let reason): reason
        }
    }
}

/// The page: what to import, then the review.
struct MusicPlaylistImportView: View {
    var initialText = ""
    /// The playlist the songs go to unless another is chosen: the one being synced from its link again (#6234).
    var into: String?
    /// Shown in a sheet (#7152) rather than pushed as a page: adds a Done button to close it.
    var isSheet = false
    /// Closes the sheet by clearing the presenter's binding (#9646): on the Mac the Done
    /// button's `dismiss()` left the sheet up, with Esc and the backdrop doing nothing either,
    /// so the only way out was quitting the app. Nil on a pushed page, where Done isn't shown.
    var onClose: (() -> Void)?
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// The text the songs on review were read from; nil when they came from a file.
    @State private var importedText: String?
    @State private var session = MusicPlaylistImportSession()
    @State private var filter: MusicImportMatchState?
    @State private var name = ""
    /// The review name was seeded from the playlist once; clearing it afterwards must stick.
    @State private var didSeedName = false
    @State private var saving = false
    @State private var saved: MusicPlaylist?
    /// Where the songs go: nil makes a new playlist, as before; an existing one takes them on top, skipping what it
    /// already has (`MusicPlaylists.add`). Chosen in the review's destination menu.
    @State private var target: MusicPlaylist?
    @State private var started = false
    /// On Apple TV the focused control goes away as the page moves on (Import, then Stop, then Save); focus is put on
    /// the next one, or it falls back to the sidebar.
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focus: ImportFocus?
    private enum ImportFocus: Hashable { case text, cancel, save, stop, startOver, open, useFile, declineFile }
    /// The local network's file drop (#8533), running while the input page shows.
    @State private var drop = MusicFileDropSession()
    #if !os(tvOS)
    @State private var pickingFile = false
    @State private var fileError: String?
    @State private var readingFile = false
    #endif
    #if DEBUG
    @State private var qaChoice: Int?
    #endif

    static var title: String { L10n.text("Import Playlist") }

    #if !os(tvOS)
    /// The sheet's close button; the pushed page uses the stack's Back button instead (#7152).
    @ToolbarContentBuilder private var sheetDoneButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(L10n.text("Done")) { if let onClose { onClose() } else { dismiss() } }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("music.import.done")
        }
    }
    #endif

    #if !os(tvOS)
    /// The types Choose File offers (#8533): Excel workbooks, CSV and TSV tables, plain lists.
    static let fileTypes: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText]
        + [UTType("org.openxmlformats.spreadsheetml.sheet")].compactMap { $0 }
    #endif

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                Text(Self.title).font(.largeTitle.weight(.bold)).padding(.bottom, 14)
                #endif
                if let saved {
                    savedState(saved)
                } else {
                    switch session.phase {
                    case .idle: input(failure: nil)
                    case .failed(let message): input(failure: message)
                    case .reading: reading
                    case .matching, .finished: review
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        #if !os(tvOS)
        .toolbar { if isSheet { sheetDoneButton } }
        #endif
        .musicImportInset(isSheet: isSheet)
        // Never listens in the background; iOS and tvOS would take the socket back anyway.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, drop.phase != .idle, !drop.isStopped { drop.stop(L10n.text("Stopped while Yingxia was in the background.")) }
        }
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        .onChange(of: focusTarget) { _, target in
            Task { try? await Task.sleep(for: .milliseconds(150)); focus = target }
        }
        #endif
        #if DEBUG
        .navigationDestination(item: $qaChoice) { MusicImportChoiceView(id: $0, session: session) }
        #endif
        .task {
            guard !started else { return }
            started = true
            var initial = initialText
            #if DEBUG
            // `-qaImportText "…"` fills the box and starts, for screenshots.
            if initial.isEmpty, let sample = UserDefaults.standard.string(forKey: "qaImportText") { initial = sample }
            // `-qaImportDemo review|matching|choice|saved` shows made-up results, with no request.
            if let demo = UserDefaults.standard.string(forKey: "qaImportDemo"), demo != "input" {
                let (playlist, matches) = MusicImportQADemo.make()
                session.showForQA(playlist, matches: demo == "matching" ? matches.enumerated().map { $0 < 7 ? $1 : .pending } : matches,
                                  finished: demo != "matching")
                if UserDefaults.standard.bool(forKey: "qaImportDemoSave") { await save(playlist) }
                if demo == "choice" { qaChoice = 6 }
                if demo == "saved" { saved = store.playlists.playlists.first ?? MusicPlaylist(name: playlist.name, tracks: session.tracksToSave) }
                return
            }
            #endif
            if let into { target = store.playlists.playlists.first { $0.id == into } }
            if !initial.isEmpty { text = initial; start() }
        }
    }

    /// Where Apple TV's focus belongs in the page's current state.
    private var focusTarget: ImportFocus {
        if saved != nil { return .open }
        if drop.received != nil {
            switch session.phase {
            case .idle, .failed: return .useFile
            default: break
            }
        }
        switch session.phase {
        case .idle, .failed: return .text
        case .reading: return .cancel
        case .matching: return .stop
        case .finished: return session.tracksToSave.isEmpty ? .startOver : .save
        }
    }

    private func start() {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        filter = nil; name = ""
        #if !os(tvOS)
        fileError = nil
        #endif
        importedText = input
        session.start(input)
    }

    #if !os(tvOS)
    /// A picked songs file (#8533): its rows go straight into matching, its name seeds the playlist's.
    private func importFile(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        fileError = nil
        readingFile = true
        Task {
            defer { readingFile = false }
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[MusicImportSong], Error>? in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Refused by size before it is read whole, as a danmaku file is.
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > MusicPlaylistFile.maximumBytes {
                    return .failure(MusicPlaylistFile.Failure.tooLarge)
                }
                guard let data = try? Data(contentsOf: url) else { return nil }
                return Result { try MusicPlaylistFile.songs(from: data, kind: url.pathExtension) }
            }.value
            switch result {
            case .success(let songs):
                filter = nil; name = ""
                importedText = nil
                session.start(songs: songs, named: url.deletingPathExtension().lastPathComponent)
            case .failure(let error): fileError = Self.fileFailure(error)
            case nil: fileError = L10n.text("The file couldn't be opened.")
            }
        }
    }
    #endif

    /// A file from the drop the viewer said Use to: its songs start matching, its name seeds the playlist's.
    private func useFile() {
        guard let answer = drop.use() else { return }
        filter = nil; name = ""
        importedText = nil
        session.start(songs: answer.songs, named: (answer.name as NSString).deletingPathExtension)
    }

    /// Why a file gave no songs, for this page and the browser that sent it.
    static func fileFailure(_ error: Error) -> String {
        switch error as? MusicPlaylistFile.Failure {
        case .noSongs:
            L10n.text("No songs were found in this file. The first columns of each row should be the song and its artist.")
        case .tooLarge:
            L10n.text("This file is too large to import.")
        default:
            L10n.text("This file couldn't be read. Choose an Excel workbook (.xlsx), a CSV or TSV table, or a text list.")
        }
    }

    private var isReadingFile: Bool {
        #if os(tvOS)
        false
        #else
        readingFile
        #endif
    }

    // MARK: Input

    @ViewBuilder private func input(failure: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("Paste a playlist's share link from NetEase Cloud Music, QQ Music, Kugou, Kuwo, Migu, Qishui, Apple Music, Spotify or YouTube Music. Or paste a list of songs, one “song - artist” per line."))
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                TextField(L10n.text("Playlist link or songs"), text: $text,
                          prompt: Text(L10n.text("Link, share text or a list of songs")), axis: .vertical)
                    .lineLimit(4...10)
                    #if !os(tvOS)
                    .textFieldStyle(.plain)
                    #endif
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(start)
                    .focused($focus, equals: .text)
                    .accessibilityIdentifier("music.import.text")
                #if !os(tvOS)
                HStack {
                    detected
                    Spacer(minLength: 0)
                    if text.isEmpty {
                        PasteButton(payloadType: String.self) { strings in if let pasted = strings.first { text = pasted } }
                            .labelStyle(.titleAndIcon).buttonBorderShape(.capsule).appControlSize(.small)
                    } else {
                        Button { text = "" } label: { Label(L10n.text("Clear"), systemImage: "xmark.circle") }
                            .buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Button { pickingFile = true } label: { Label(L10n.text("Choose File…"), systemImage: "doc") }
                        .disabled(readingFile)
                        .buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityIdentifier("music.import.file")
                }
                #endif
            }
            #if !os(tvOS)
            .padding(14)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
            #endif
            #if os(tvOS)
            detected
            #endif
            if let failure { StatusNotice(text: failure) }
            #if !os(tvOS)
            if let fileError { StatusNotice(text: fileError) }
            #endif
            Button(action: start) { Label(L10n.text("Import"), systemImage: "square.and.arrow.down").padding(.horizontal, 8) }
                .controlButton(prominent: true)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isReadingFile)
                .accessibilityIdentifier("music.import.start")
            #if os(tvOS)
            Text(L10n.text("On Apple TV, type the link, or paste it with the keyboard on your iPhone or iPad when it offers to help (Continuity Keyboard). A list of songs fits on one line with “;” between songs."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            #else
            Text(L10n.text("Or choose an Excel workbook (.xlsx), a CSV table or a text file with the list. Each row's first columns are the song and its artist."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            #endif
            Text(L10n.text("Songs are matched by name with the music sources Yingxia searches; you check the matches before the playlist is saved."))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .tvFocusSection()
        #if !os(tvOS)
        .copyingFileImporter(isPresented: $pickingFile, allowedContentTypes: Self.fileTypes, onCompletion: importFile)
        #endif
        fileDrop
    }

    /// The local network's file drop (#8533): a QR code and address where a browser on another device picks the file,
    /// then what arrived with Use and Don't Use. On Apple TV this is the way a file gets here at all.
    @ViewBuilder private var fileDrop: some View {
        VStack(alignment: .leading, spacing: 14) {
            if drop.phase == .idle {
                // Nothing listens until asked: here the file is usually at hand.
                Button { drop.start() } label: { Label(L10n.text("Send a File from Another Device"), systemImage: "qrcode") }
                    .buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            } else {
                Text(L10n.text("Send a File from Another Device")).font(.subheadline.weight(.semibold))
            }
            if drop.phase == .idle {
            } else if let received = drop.received {
                receivedFile(received)
            } else {
                HStack(alignment: .center, spacing: MusicLayout.gap) {
                    LANQRCode(address: drop.address, side: qrSide)
                    VStack(alignment: .leading, spacing: 8) {
                        if let address = drop.address {
                            Text(address.absoluteString.replacingOccurrences(of: "http://", with: ""))
                                #if os(tvOS)
                                .font(.footnote.monospaced().weight(.semibold))
                                #else
                                .font(.callout.monospaced().weight(.semibold))
                                #endif
                                #if !os(tvOS)
                                .textSelection(.enabled)
                                #endif
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(L10n.text("Scan the code with your phone's camera, or open the address in a browser on a device on the same network."))
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Text(drop.note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if drop.isStopped {
                            Button { drop.start() } label: { Text(L10n.text("Start Again")).padding(.horizontal, 8) }
                                .controlButton()
                        }
                    }
                }
            }
            if let failure = drop.failure { StatusNotice(text: failure) }
        }
        .tvFocusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("music.import.drop")
        #if os(tvOS)
        .task { drop.start() }
        #endif
        .onDisappear { drop.stop() }
    }

    #if os(tvOS)
    private let qrSide: CGFloat = 260
    #else
    private let qrSide: CGFloat = 120
    #endif

    /// A file that read as songs, waiting for the viewer's answer.
    @ViewBuilder private func receivedFile(_ received: (name: String, songs: [MusicImportSong])) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(received.name).font(.callout.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(L10n.text("%lld songs", received.songs.count)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing: 10) {
                Button(action: useFile) { Label(L10n.text("Use This File"), systemImage: "checkmark").padding(.horizontal, 8) }
                    .controlButton(prominent: true)
                    .focused($focus, equals: .useFile)
                    .accessibilityIdentifier("music.import.usefile")
                Button { drop.decline() } label: { Text(L10n.text("Don't Use")).padding(.horizontal, 8) }
                    .controlButton()
                    .focused($focus, equals: .declineFile)
                    .accessibilityIdentifier("music.import.declinefile")
            }
        }
        #if !os(tvOS)
        .padding(14)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 1) }
        #endif
    }

    /// What the box holds, as it will be read: a playlist link and its app, or a number of songs.
    @ViewBuilder private var detected: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = MusicPlaylistLinks.find(in: trimmed) {
            Label(L10n.text("%@ playlist", link.service.name), systemImage: "link").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        } else if !trimmed.isEmpty, !MusicPlaylistLinks.hasLink(trimmed) {
            let count = MusicPlaylistText.songs(from: trimmed, limit: 10_000).count
            if count > 0 {
                Label(MusicCount.songs(count), systemImage: "list.bullet").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    // MARK: Reading

    private var reading: some View {
        VStack(spacing: 18) {
            ProgressView()
            Text(L10n.text("Reading the playlist…")).font(.headline)
            Button { session.cancel() } label: { Text(L10n.text("Cancel")).padding(.horizontal, 8) }.controlButton()
                .focused($focus, equals: .cancel)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
        .tvFocusSection()
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        if let playlist = session.playlist {
            header(playlist).padding(.bottom, 16)
            notices(playlist)
            progress.padding(.bottom, 12)
            chips.padding(.bottom, 8)
            let shown = session.items.filter { filter == nil || $0.match.state == filter }
            if shown.isEmpty, !session.isWorking {
                EmptyResults(symbol: "music.note.list", title: L10n.text("No Songs Here"), message: nil)
            }
            ForEach(shown) { item in
                MusicImportRow(item: item, session: session, matching: session.isWorking)
            }
        }
    }

    private func header(_ playlist: MusicImportedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: MusicLayout.gap) {
                MusicArtwork(url: playlist.cover, size: MusicLayout.art * 1.75, symbol: "music.note.list")
                VStack(alignment: .leading, spacing: 6) {
                    if target == nil {
                        TextField(L10n.text("Playlist Name"), text: $name, prompt: Text(defaultName(playlist)))
                            .font(.title3.weight(.semibold))
                            #if !os(tvOS)
                            .textFieldStyle(.plain)
                            #endif
                            .accessibilityIdentifier("music.import.name")
                    }
                    Text(summary(playlist)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).monospacedDigit()
                }
            }
            let count = session.tracksToSave.count
            HStack(spacing: 10) {
                if !store.playlists.playlists.isEmpty {
                    Menu {
                        Button { target = nil } label: {
                            Label(L10n.text("New Playlist"), menuIcon: target == nil ? "checkmark" : "music.note.list")
                        }
                        ForEach(store.playlists.playlists) { existing in
                            Button { target = existing } label: {
                                Label(existing.name, menuIcon: target?.id == existing.id ? "checkmark" : "music.note.list")
                            }
                        }
                    } label: {
                        Label(target?.name ?? L10n.text("New Playlist"), systemImage: "music.note.list")
                            .lineLimit(1).padding(.horizontal, 6)
                    }
                    .controlButton()
                    .accessibilityIdentifier("music.import.destination")
                }
                Button { Task { await save(playlist) } } label: {
                    Label(L10n.text("Save %lld Songs", count), systemImage: "checkmark").padding(.horizontal, 6).monospacedDigit()
                }
                .controlButton(prominent: true)
                .disabled(count == 0 || session.isWorking || saving)
                .focused($focus, equals: .save)
                .accessibilityIdentifier("music.import.save")
                if session.isWorking {
                    Button { session.cancel() } label: { Label(L10n.text("Stop"), systemImage: "stop.fill").padding(.horizontal, 6) }.controlButton()
                        .focused($focus, equals: .stop)
                } else {
                    Button { session = MusicPlaylistImportSession(); filter = nil; name = ""; didSeedName = false; target = nil } label: {
                        Label(L10n.text("Start Over"), systemImage: "arrow.counterclockwise").padding(.horizontal, 6)
                    }
                    .controlButton()
                    .focused($focus, equals: .startOver)
                }
                if saving { ProgressView() }
            }
            .lineLimit(1)
        }
        .onAppear {
            guard !didSeedName else { return }
            didSeedName = true
            if name.isEmpty { name = playlist.name }
        }
        .tvFocusSection()
    }

    private func defaultName(_ playlist: MusicImportedPlaylist) -> String {
        playlist.name.isEmpty ? L10n.text("Imported Playlist") : playlist.name
    }

    private func summary(_ playlist: MusicImportedPlaylist) -> String {
        var parts = [playlist.service.name]
        if let owner = playlist.owner, !owner.isEmpty { parts.append(owner) }
        parts.append(MusicCount.songs(playlist.songs.count))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func notices(_ playlist: MusicImportedPlaylist) -> some View {
        if playlist.service == .spotify, playlist.total == nil, playlist.songs.count >= 100 {
            StatusNotice(text: L10n.text("Spotify shows only the first 100 songs of a playlist without signing in, so the rest can't be imported."),
                         symbol: "info.circle.fill", tint: .secondary).padding(.bottom, 12)
        } else if playlist.unread > 0 {
            let total = playlist.total ?? playlist.songs.count
            let limited = playlist.songs.count >= MusicPlaylistReader.songLimit
            StatusNotice(text: limited
                         ? L10n.text("This playlist has %lld songs. Yingxia imports the first %lld.", total, playlist.songs.count)
                         : L10n.text("Only %lld of the playlist's %lld songs could be read.", playlist.songs.count, total),
                         symbol: "info.circle.fill", tint: .secondary).padding(.bottom, 12)
        }
        if session.stopped {
            StatusNotice(text: L10n.text("Matching was stopped. Songs that weren't checked are left out."), symbol: "pause.circle.fill", tint: .secondary)
                .padding(.bottom, 12)
        }
    }

    @ViewBuilder private var progress: some View {
        if session.phase == .matching {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(session.done), total: Double(max(1, session.items.count)))
                Text(L10n.text("Matching %lld of %lld songs…", session.done, session.items.count))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var chips: some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Chip(title: L10n.text("All") + " \(session.items.count)", selected: filter == nil) { filter = nil }
                    ForEach([MusicImportMatchState.matched, .unsure, .notFound], id: \.self) { state in
                        Chip(title: MusicImportRow.name(state) + " \(session.count(state))", selected: filter == state, symbol: MusicImportRow.symbol(state)) {
                            filter = filter == state ? nil : state
                        }
                    }
                    let unsure = session.items.filter { $0.match.state == .unsure }
                    if !unsure.isEmpty {
                        let allIn = unsure.allSatisfy(\.included)
                        Chip(title: L10n.text(allIn ? "Leave Out Unsure" : "Include Unsure"), symbol: allIn ? "minus.circle" : "plus.circle") {
                            session.includeUnsure(!allIn)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .tvFocusSection()
    }

    // MARK: Saving

    private func save(_ playlist: MusicImportedPlaylist) async {
        saving = true
        defer { saving = false }
        // The source's cover, made small, as the playlist's own photo.
        var cover: Data?
        if let url = playlist.cover {
            cover = await Task.detached(priority: .userInitiated) { () -> Data? in
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode ?? 0 < 400, data.count < 8_000_000 else { return nil }
                return MusicPlaylistArtwork.prepare(data)
            }.value
        }
        if let target {
            store.playlists.add(session.tracksToSave, to: target.id)
            saved = store.playlists.playlists.first { $0.id == target.id } ?? target
        } else {
            // Keep the share link with the playlist, so it can be synced again from its page (#6234). A pasted
            // list or a file has no link to keep.
            let link = importedText.flatMap { MusicPlaylistLinks.find(in: $0) == nil ? nil : $0 }
            let created = store.playlists.create(name: name, fallback: defaultName(playlist), tracks: session.tracksToSave,
                                                 importedFrom: link)
            if let cover { try? MusicPlaylistArtwork.save(cover, id: created.id) }
            saved = created
        }
    }

    private func savedState(_ playlist: MusicPlaylist) -> some View {
        VStack(spacing: 18) {
            PlaylistArtwork(playlist: playlist, size: MusicLayout.art * 2)
            Text(L10n.text("Saved to My Playlists")).font(.title3.weight(.semibold))
            Text(playlist.tracks.count == 1 ? L10n.text("“%@” · 1 song", playlist.name) : L10n.text("“%@” · %lld songs", playlist.name, playlist.tracks.count)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            HStack(spacing: 12) {
                RouteLink { MusicPlaylistView(id: playlist.id) } label: {
                    Label(L10n.text("Open Playlist"), systemImage: "music.note.list").padding(.horizontal, 8)
                }
                .controlButton(prominent: true)
                .focused($focus, equals: .open)
                Button {
                    saved = nil; text = ""; session = MusicPlaylistImportSession(); filter = nil
                } label: { Label(L10n.text("Import Another"), systemImage: "plus").padding(.horizontal, 8) }
                .controlButton()
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
        .tvFocusSection()
    }
}

/// One song of the review: the playlist's song, and the catalog song picked for it. The row opens the other songs found;
/// the mark beside it puts the song in or leaves it out.
private struct MusicImportRow: View {
    let item: MusicPlaylistImportSession.Item
    let session: MusicPlaylistImportSession
    let matching: Bool

    static func name(_ state: MusicImportMatchState) -> String {
        switch state {
        case .pending: L10n.text("Waiting")
        case .matched: L10n.text("Matched")
        case .unsure: L10n.text("Unsure")
        case .notFound: L10n.text("Not Found")
        }
    }

    static func symbol(_ state: MusicImportMatchState) -> String {
        switch state {
        case .pending: "clock"
        case .matched: "checkmark.circle.fill"
        case .unsure: "questionmark.circle.fill"
        case .notFound: "xmark.circle"
        }
    }

    private var tint: Color {
        switch item.match.state {
        case .matched: .green
        case .unsure: Brand.amber
        case .pending, .notFound: .secondary
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            RouteLink { MusicImportChoiceView(id: item.id, session: session) } label: { content }
                .glassRow()
                .disabled(item.match.state == .pending)
            #if !os(tvOS)
            if item.match.track != nil {
                Button { session.setIncluded(!item.included, for: item.id) } label: {
                    Image(systemName: item.included ? "checkmark.square.fill" : "square")
                        .font(.title3).foregroundStyle(item.included ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.tertiary))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text(item.included ? "Leave Out" : "Include"))
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            #endif
        }
    }

    private var content: some View {
        HStack(spacing: MusicLayout.gap) {
            Group {
                if item.match.state == .pending {
                    if matching { ProgressView().appControlSize(.small) } else { Image(systemName: Self.symbol(.pending)) }
                } else {
                    Image(systemName: Self.symbol(item.match.state))
                }
            }
            .font(.title3).foregroundStyle(tint).frame(width: 28)
            .accessibilityLabel(Self.name(item.match.state))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.song.title).font(.headline).lineLimit(1)
                    .foregroundStyle(item.included || item.match.state == .pending ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(item.song.artistLine.isEmpty ? " " : item.song.artistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let track = item.match.track, item.song.track == nil {
                    Label(MusicImportRow.line(track, for: item.song), systemImage: "arrow.turn.down.right")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            #if os(tvOS)
            if item.match.track != nil {
                Image(systemName: item.included ? "checkmark.square.fill" : "square").font(.title3)
                    .foregroundStyle(item.included ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            }
            #endif
            if let duration = item.song.duration ?? item.match.track?.duration {
                ZStack(alignment: .trailing) {
                    Text(verbatim: "00:00").hidden()
                    Text(MusicTime.text(duration))
                }
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// "晴天 · 周杰伦 · QQ Music"
    static func line(_ track: MusicTrack) -> String {
        ([track.title, track.artistLine] + [platform(track)].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The catalog song picked for `song`: only its catalog when it carries the same names, else its names too.
    static func line(_ track: MusicTrack, for song: MusicImportSong) -> String {
        let same = MusicPlaylistMatching.fold(track.title) == MusicPlaylistMatching.fold(song.title)
            && MusicPlaylistMatching.fold(track.artistLine) == MusicPlaylistMatching.fold(song.artistLine)
        return same ? (platform(track) ?? line(track)) : line(track)
    }

    static func platform(_ track: MusicTrack) -> String? {
        MusicPlatform.allCases.first { track.ids[$0] != nil }?.name
    }
}

/// A song's match, and the other songs found for it: pick one, or put the song in or leave it out.
struct MusicImportChoiceView: View {
    let id: Int
    let session: MusicPlaylistImportSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                if session.items.indices.contains(id) {
                    let item = session.items[id]
                    #if os(macOS)
                    Text(item.song.title).font(.largeTitle.weight(.bold))
                    #endif
                    Text([ContentText.display(item.song.artistLine), ContentText.display(item.song.album ?? "")].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Label(MusicImportRow.name(item.match.state), systemImage: MusicImportRow.symbol(item.match.state))
                            .font(.subheadline.weight(.semibold))
                        if let duration = item.song.duration { Text(MusicTime.text(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    .padding(.bottom, 8)
                    if item.match.track != nil {
                        Button {
                            session.setIncluded(!item.included, for: id)
                        } label: {
                            Label(L10n.text(item.included ? "Leave Out" : "Include"), systemImage: item.included ? "minus.circle" : "plus.circle").padding(.horizontal, 6)
                        }
                        .controlButton()
                        .padding(.bottom, 16)
                        .tvFocusSection()
                    }
                    if let track = item.match.track {
                        SectionHeader(title: L10n.text("Picked")).padding(.bottom, 6)
                        choice(track, picked: true)
                    }
                    let others = item.match.candidates
                    if !others.isEmpty {
                        SectionHeader(title: L10n.text("Other Songs Found")).padding(.top, 16).padding(.bottom, 6)
                        ForEach(others) { track in choice(track, picked: false) }
                    } else if item.match.track == nil {
                        EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Songs Found"),
                                     message: L10n.text("No music source lists a song like this one. Search Music for it later to add it by hand."))
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(session.items.indices.contains(id) ? session.items[id].song.title : "")
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
    }

    private func choice(_ track: MusicTrack, picked: Bool) -> some View {
        Button {
            if !picked { session.choose(track, for: id) }
            dismiss()
        } label: {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: track.artwork, size: MusicLayout.art)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.displayTitle).font(.headline).lineLimit(1)
                    Text(MusicImportRow.line(track).dropFirst(track.title.count + 3)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if let album = track.displayAlbum { Text(album).font(.footnote).foregroundStyle(.tertiary).lineLimit(1) }
                }
                Spacer(minLength: 8)
                ForEach(track.tags.sorted(), id: \.self) { tag in Pill(text: tag.name) }
                if picked { Image(systemName: "checkmark").font(.headline).foregroundStyle(Brand.accent) }
                if let duration = track.duration {
                    Text(MusicTime.text(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
    }
}

/// "Import Playlist", a button that opens the import sheet (#7152) rather than pushing a page for a short task.
/// Apple TV keeps the page: a cover over a pushed page can freeze tvOS 27 (#272), and it fills the screen either way.
struct MusicImportPlaylistLink: View {
    var titled = true
    @State private var showsImport = false

    private var label: some View {
        Label(MusicPlaylistImportView.title, systemImage: "square.and.arrow.down")
            .labelStyle(TitledLabelStyle(titled: titled))
            .controlButton()
            .accessibilityIdentifier("music.import")
    }

    var body: some View {
        #if os(tvOS)
        RouteLink { MusicPlaylistImportView() } label: { label }
        #else
        Button { showsImport = true } label: { label }
            .musicImportSheet(isPresented: $showsImport)
        #endif
    }
}

#if !os(tvOS)
/// Import Playlist in a sheet (#7152): its own navigation stack gives it a title and a Done button, and a Mac sheet
/// gets a sensible size like the app's other sheets.
struct MusicPlaylistImportSheet: View {
    @Binding var isPresented: Bool
    var initialText = ""
    /// The sheet's own stack path. Pages opened from the import page (Open Playlist, a matched song's choices) push
    /// here, inside the sheet: the Music tab's stack underneath would show them behind the sheet (#7152).
    @State private var stack = RoutePath()

    var body: some View {
        @Bindable var stack = self.stack
        NavigationStack(path: $stack.path) {
            MusicPlaylistImportView(initialText: initialText, isSheet: true, onClose: { isPresented = false })
                .routeDestinations()
        }
        .environment(\.openRoute, stack.opener)
        .environment(\.swapRoute, stack.swapper)
        #if os(iOS)
        .presentationDetents([.large])
        #elseif os(macOS)
        .frame(minWidth: 560, idealWidth: 680, minHeight: 520, idealHeight: 680)
        #endif
    }
}
#endif

extension View {
    #if !os(tvOS)
    /// Import Playlist as a sheet (#7152).
    func musicImportSheet(isPresented: Binding<Bool>, initialText: String = "") -> some View {
        sheet(isPresented: isPresented) { MusicPlaylistImportSheet(isPresented: isPresented, initialText: initialText) }
    }
    #endif

    /// The mini player stays under the sheet: from inside it, Now Playing would have to open behind.
    @ViewBuilder fileprivate func musicImportInset(isSheet: Bool) -> some View {
        if isSheet { self } else { musicPlayerInset() }
    }
}

/// Shown above Music's search results while the field holds a playlist link or several lines of songs.
struct MusicImportSuggestion: View {
    let text: String
    @State private var showsImport = false

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = MusicPlaylistLinks.find(in: trimmed)
        if link != nil || trimmed.contains("\n") {
            let row = HStack(spacing: MusicLayout.gap) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: MusicLayout.art * 0.38, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.accent.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicPlaylistImportView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(link.map { L10n.text("%@ playlist", $0.service.name) } ?? L10n.text("A list of songs"))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            #if os(tvOS)
            RouteLink { MusicPlaylistImportView(initialText: trimmed) } label: { row }
                .glassRow()
                .accessibilityIdentifier("music.import.suggestion")
            #else
            Button { showsImport = true } label: { row }
                .glassRow()
                .accessibilityIdentifier("music.import.suggestion")
                .musicImportSheet(isPresented: $showsImport, initialText: trimmed)
            #endif
        }
    }
}

#if os(iOS) || os(macOS)
/// `yingxia://music/import?text=<link or songs>`: opens Import Playlist with the text, from Shortcuts or another app.
@MainActor enum MusicImportLink {
    static func handle(_ url: URL, store: Store) -> Bool {
        guard url.scheme == "yingxia", url.host == "music", url.path == "/import" else { return false }
        guard !store.hiddenSections.contains(.music) else { return true }
        let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "text" || $0.name == "url" }?.value ?? ""
        Task {
            try? await AgentNavigator.push(Route { AnyView(MusicPlaylistImportView(initialText: text)) }, in: .music, store: store)
        }
        return true
    }
}
#endif

#if DEBUG
/// Made-up import results for screenshots: no network, no catalogs.
enum MusicImportQADemo {
    static func make() -> (MusicImportedPlaylist, [MusicImportMatch]) {
        let rows: [(String, [String], Double, MusicImportMatchState)] = [
            ("晴天", ["周杰伦"], 269, .matched), ("後來", ["劉若英"], 341, .matched), ("Yellow", ["Coldplay"], 269, .matched),
            ("孤勇者", ["陈奕迅"], 256, .matched), ("Anti-Hero", ["Taylor Swift"], 200, .matched), ("稻香", ["周杰伦"], 223, .matched),
            ("Levitating (Remix)", ["Dua Lipa", "DaBaby"], 292, .unsure), ("少年", ["梦然"], 236, .matched),
            ("光年之外 (Live)", ["G.E.M. 邓紫棋"], 300, .unsure), ("Shape of You", ["Ed Sheeran"], 233, .matched),
            ("Some Indie Demo", ["Bedroom Band"], 187, .notFound), ("七里香", ["周杰伦"], 299, .matched),
        ]
        // `-qaImportDemoCount 3000` repeats the rows, to measure a big playlist.
        let count = max(rows.count, UserDefaults.standard.integer(forKey: "qaImportDemoCount"))
        var songs: [MusicImportSong] = [], matches: [MusicImportMatch] = []
        for index in 0..<count {
            let row = rows[index % rows.count]
            songs.append(MusicImportSong(id: index, title: row.0, artists: row.1, duration: row.2))
            let platform: MusicPlatform = index % 3 == 1 ? .netease : .qq
            let found = MusicTrack(platform: platform, songID: "qa\(index)", title: row.3 == .unsure ? row.0.components(separatedBy: " (")[0] : row.0,
                                   artists: row.1, album: "QA Album", duration: row.2 + 1)
            let other = MusicTrack(platform: .kuwo, songID: "qa-other\(index)", title: row.0, artists: ["翻唱"], album: "Covers", duration: row.2 + 12)
            switch row.3 {
            case .notFound: matches.append(MusicImportMatch(state: .notFound))
            default: matches.append(MusicImportMatch(state: row.3, track: found, candidates: [other]))
            }
        }
        let playlist = MusicImportedPlaylist(service: .netease, name: "夜跑用歌单 Night Run", owner: "QA Listener", songs: songs, total: songs.count)
        return (playlist, matches)
    }
}
#endif

#if !os(tvOS)
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// Per-song alternatives: platform lyrics, a manually searched TTML entry, or a local file.
@MainActor struct MusicLyricsPicker: View {
    private enum Source: Hashable { case platforms, ttml }

    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.platforms
    @State private var query = ""
    @State private var ttmlQuery = ""
    @State private var results: [MusicLyricsCandidate] = []
    @State private var ttmlResults: [MusicTTMLSearchResult] = []
    @State private var searching = false
    @State private var searched = false
    @State private var searchFailed = false
    @State private var searchRun = 0
    @State private var selectionRun = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var selectionTask: Task<Void, Never>?
    @State private var visible = false
    @State private var initialized = false
    @State private var loading: String?
    @State private var failed: String?
    @State private var importing = false
    @State private var choosingFile = false
    @State private var importSongID: String?
    @State private var importFailed = false

    var body: some View {
        let music = store.music
        MusicSheet(title: L10n.text("Choose Lyrics"), symbol: "quote.bubble") {
            List {
                Section {
                    Button {
                        cancelRequests()
                        music.useFoundLyrics()
                        dismiss()
                    } label: {
                        row(title: L10n.text("Automatic"), detail: L10n.text("The lyrics found for this song"), trailing: nil,
                            checked: music.lyricsChoice == nil && !music.usesImportedLyrics)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("music.lyricsPicker.automatic")
                    Button {
                        importSongID = music.track?.id
                        choosingFile = true
                        importing = true
                    } label: {
                        row(title: L10n.text("Import Lyrics File…"),
                            detail: (music.usesImportedLyrics ? music.lyrics?.sourceName : nil) ?? L10n.text("A TTML or LRC file on this device"),
                            trailing: nil, checked: music.usesImportedLyrics, entryID: "import")
                    }
                    .buttonStyle(.plain)
                    .disabled(music.track == nil || loading != nil)
                    .accessibilityIdentifier("music.lyricsPicker.import")
                }
                Section {
                    if searching {
                        ProgressView(L10n.text("Loading…"))
                            .accessibilityIdentifier("music.lyricsPicker.searching")
                    } else if searchFailed {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.text("Unable to Search TTML Lyrics")).font(.headline)
                            Text(L10n.text("Try searching again in a moment.")).foregroundStyle(.secondary)
                            Button(L10n.text("Retry")) { search() }
                                .accessibilityIdentifier("music.lyricsPicker.retry")
                        }
                        .padding(.vertical, 4)
                    } else if searched, results.isEmpty, ttmlResults.isEmpty {
                        Text(L10n.text("No Results")).foregroundStyle(.secondary)
                            .accessibilityIdentifier("music.lyricsPicker.empty")
                    } else if source == .ttml, !searched {
                        Text(L10n.text("Search TTML Lyrics")).foregroundStyle(.secondary)
                            .accessibilityIdentifier("music.lyricsPicker.idle")
                    }
                    if source == .platforms {
                        ForEach(results) { candidate in
                            Button { pick(candidate) } label: {
                                row(title: candidate.title, detail: detail(candidate), trailing: candidate,
                                    checked: music.lyricsChoice?.id == candidate.id, entryID: candidate.id)
                            }
                            .buttonStyle(.plain)
                            .disabled(loading != nil)
                            .accessibilityIdentifier("music.lyricsPicker.platform." + candidate.id)
                        }
                    } else {
                        ForEach(ttmlResults) { candidate in
                            Button { pickTTML(candidate) } label: {
                                row(title: candidate.title,
                                    detail: ContentText.display((candidate.artists + [candidate.album].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")),
                                    trailing: nil, checked: false, entryID: "ttml:" + candidate.id, sourceName: candidate.sourceName)
                            }
                            .buttonStyle(.plain)
                            .disabled(loading != nil)
                            .accessibilityIdentifier("music.lyricsPicker.ttml." + candidate.id)
                        }
                        #if os(macOS)
                        // A list footer on the Mac keeps a fixed height: this longer sentence was cut off after one line
                        // there, so it is a row of its own.
                        Text(L10n.text("Search AMLL TTML DB by song title for word-synced lyrics. Automatic online lyrics stays as set in Music Settings."))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .listRowSeparator(.hidden)
                        #endif
                    }
                } header: {
                    Text(source == .ttml ? "AMLL TTML DB" : L10n.text("Music Platforms"))
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        #if !os(macOS)
                        if source == .ttml {
                            Text(L10n.text("Search AMLL TTML DB by song title for word-synced lyrics. Automatic online lyrics stays as set in Music Settings."))
                        }
                        #endif
                        Text(L10n.text("Pick the entry that matches the song playing. It is kept for this song."))
                    }
                }
            }
            // Keep text editing out of the native List row's button event handling.
            .safeAreaInset(edge: .top, spacing: 0) { searchControls }
            #if os(macOS)
            // The bare list ran to the sheet's edges and clipped the search field and rows (#5247); inset it like
            // the header. Only here: the grouped forms in the other Mac music sheets already keep their margins.
            .padding(.horizontal, 20)
            .frame(minHeight: 520)
            #endif
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: Self.fileTypes,
                      allowsMultipleSelection: false,
                      onCompletion: importFile,
                      onCancellation: { choosingFile = false; importSongID = nil })
        .alert(L10n.text("Unable to Import Lyrics"), isPresented: $importFailed) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("Choose a TTML or timed LRC file smaller than 1 MB while the same song is playing."))
        }
        .onAppear {
            visible = true
            // Returning from a full-screen document picker must not reset an import already in flight.
            if !initialized { initialized = true; resetForSong() }
        }
        .onChange(of: music.track?.id) { _, _ in resetForSong() }
        .onChange(of: source) { _, _ in
            cancelRequests()
            if source == .platforms { search() }
        }
        .onDisappear {
            cancelRequests()
            // A document picker may cover the sheet completely on a compact display.
            if !choosingFile { visible = false; importSongID = nil }
        }
    }

    private var searchControls: some View {
        let music = store.music
        return VStack(alignment: .leading, spacing: 8) {
            Picker(L10n.text("Lyrics Source"), selection: $source) {
                Text(L10n.text("Music Platforms")).tag(Source.platforms)
                    .accessibilityIdentifier("music.lyricsPicker.source.platforms")
                Text(L10n.text("TTML Lyrics")).tag(Source.ttml)
                    .accessibilityIdentifier("music.lyricsPicker.source.ttml")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("music.lyricsPicker.source")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.text(source == .ttml ? "Song title" : "Song title or artist"), text: queryText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { search() }
                    .accessibilityIdentifier("music.lyricsPicker.query")
                Button { search() } label: {
                    Text(L10n.text("Search")).frame(minWidth: 44, minHeight: 44)
                }
                    .buttonStyle(.borderless)
                    .disabled(queryText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || music.track == nil || loading != nil)
                    .accessibilityIdentifier("music.lyricsPicker.search")
            }
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.background)
    }

    /// Only user edits invalidate results; changing the initial query must not cancel its own search.
    private var queryText: Binding<String> {
        Binding {
            source == .ttml ? ttmlQuery : query
        } set: { value in
            if source == .ttml { ttmlQuery = value } else { query = value }
            cancelRequests()
        }
    }

    private func detail(_ candidate: MusicLyricsCandidate) -> String {
        ContentText.display(([candidate.artistLine] + [candidate.album].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · "))
    }

    private func row(title: String, detail: String, trailing candidate: MusicLyricsCandidate?, checked: Bool,
                     entryID: String? = nil, sourceName: String? = nil) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(checked ? .semibold : .regular)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                if let sourceName { Text(sourceName).font(.caption).foregroundStyle(.secondary) }
                if let entryID, failed == entryID {
                    if sourceName != nil {
                        Text(L10n.text("Unable to Download TTML Lyrics")).font(.footnote).foregroundStyle(Brand.amber)
                            .accessibilityIdentifier("music.lyricsPicker.downloadError")
                        Text(L10n.text("Try this entry again or choose another one.")).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(L10n.text("No lyrics in this entry.")).font(.footnote).foregroundStyle(Brand.amber)
                    }
                }
            }
            Spacer(minLength: 8)
            if let candidate {
                VStack(alignment: .trailing, spacing: 2) {
                    if let duration = candidate.duration {
                        Text(Self.time(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(candidate.platform.name).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Group {
                if let entryID, loading == entryID {
                    ProgressView().controlSize(.small)
                        .accessibilityIdentifier("music.lyricsPicker.loading")
                } else {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent).opacity(checked ? 1 : 0)
                }
            }
            .frame(width: 22)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private static func time(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func resetForSong() {
        cancelRequests()
        importSongID = nil
        importing = false
        choosingFile = false
        importFailed = false
        query = store.music.track.map(MusicLyricsSearch.query(for:)) ?? ""
        // The official TTML search matches titles, not a combined title-and-artist query.
        ttmlQuery = store.music.track?.title ?? ""
        if source == .platforms { search() }
    }

    private func cancelRequests() {
        searchRun += 1
        searchTask?.cancel(); searchTask = nil
        selectionRun += 1
        selectionTask?.cancel(); selectionTask = nil
        searching = false; searched = false; searchFailed = false
        results = []; ttmlResults = []
        loading = nil; failed = nil
    }

    private func searchIsCurrent(_ run: Int, source expected: Source, songID: String) -> Bool {
        !Task.isCancelled && visible && searchRun == run && source == expected && store.music.track?.id == songID
    }

    private func selectionIsCurrent(_ run: Int, songID: String) -> Bool {
        !Task.isCancelled && visible && selectionRun == run && store.music.track?.id == songID
    }

    private func search() {
        let text = queryText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard visible, !text.isEmpty, let track = store.music.track, loading == nil else { return }
        cancelRequests()
        searching = true
        let mine = searchRun, requestedSource = source
        searchTask = Task {
            defer { if mine == searchRun { searching = false; searchTask = nil } }
            do {
                switch requestedSource {
                case .platforms:
                    let found: [MusicLyricsCandidate]
                    #if DEBUG
                    if MusicTTMLPickerQA.enabled { found = [] }
                    else { found = await MusicLyricsSearch().candidates(text, near: track) }
                    #else
                    found = await MusicLyricsSearch().candidates(text, near: track)
                    #endif
                    guard searchIsCurrent(mine, source: requestedSource, songID: track.id) else { return }
                    results = found
                case .ttml:
                    let found = try await ttmlCandidates(query: text)
                    guard searchIsCurrent(mine, source: requestedSource, songID: track.id) else { return }
                    ttmlResults = found
                }
                searched = true; searching = false
                #if DEBUG
                // Preserve the existing manual catalog QA entry point.
                let index = UserDefaults.standard.integer(forKey: "qaLyricsPick")
                if requestedSource == .platforms, index > 0, results.count >= index {
                    try await Task.sleep(for: .seconds(2))
                    guard searchIsCurrent(mine, source: requestedSource, songID: track.id) else { return }
                    pick(results[index - 1])
                }
                #endif
            } catch is CancellationError {
                // Cancellation is navigation, not a search error.
            } catch {
                guard searchIsCurrent(mine, source: requestedSource, songID: track.id) else { return }
                searchFailed = true
            }
        }
    }

    private func pick(_ candidate: MusicLyricsCandidate) {
        guard visible, source == .platforms, loading == nil, let songID = store.music.track?.id else { return }
        selectionRun += 1
        let mine = selectionRun
        loading = candidate.id; failed = nil
        selectionTask = Task {
            defer { if mine == selectionRun { loading = nil; selectionTask = nil } }
            guard selectionIsCurrent(mine, songID: songID) else { return }
            let used = await store.music.useLyrics(candidate)
            guard selectionIsCurrent(mine, songID: songID) else { return }
            if used { dismiss() } else { failed = candidate.id }
        }
    }

    private func pickTTML(_ candidate: MusicTTMLSearchResult) {
        guard visible, source == .ttml, loading == nil, let songID = store.music.track?.id else { return }
        selectionRun += 1
        let mine = selectionRun, entryID = "ttml:" + candidate.id
        loading = entryID; failed = nil
        selectionTask = Task {
            defer { if mine == selectionRun { loading = nil; selectionTask = nil } }
            do {
                let text = try await ttmlText(candidate)
                guard selectionIsCurrent(mine, songID: songID) else { return }
                let used = await store.music.importLyrics(text, name: candidate.sourceName, for: songID)
                guard selectionIsCurrent(mine, songID: songID) else { return }
                if used { dismiss() } else { failed = entryID }
            } catch is CancellationError {
                // A cancelled download must not start an import or mark an entry as broken.
            } catch {
                guard selectionIsCurrent(mine, songID: songID) else { return }
                failed = entryID
            }
        }
    }

    /// An .lrc file has no type the system knows: its own by extension, and plain text, which some apps save it as.
    private static let fileTypes: [UTType] = [UTType(filenameExtension: "ttml", conformingTo: .xml), .xml, UTType(filenameExtension: "lrc"),
                                              UTType(filenameExtension: "lrc", conformingTo: .plainText), .plainText].compactMap { $0 }

    private func importFile(_ result: Result<[URL], Error>) {
        defer { choosingFile = false }
        guard visible, let songID = importSongID, store.music.track?.id == songID else { return }
        importSongID = nil
        if case .failure(let error) = result {
            if (error as? CocoaError)?.code != .userCancelled { importFailed = true }
            return
        }
        guard case .success(let urls) = result, let url = urls.first else { return }
        selectionRun += 1
        let mine = selectionRun
        loading = "import"
        selectionTask = Task {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                if mine == selectionRun { loading = nil; selectionTask = nil }
            }
            do {
                try Task.checkCancellation()
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 1_048_577) ?? Data()
                guard data.count <= 1_048_576, let text = MusicLyrics.text(of: data) else {
                    importFailed = true
                    return
                }
                guard selectionIsCurrent(mine, songID: songID) else { return }
                let used = await store.music.importLyrics(text, name: url.lastPathComponent, for: songID)
                guard selectionIsCurrent(mine, songID: songID) else { return }
                if used { dismiss() } else { importFailed = true }
            } catch is CancellationError {
            } catch {
                guard selectionIsCurrent(mine, songID: songID) else { return }
                importFailed = true
            }
        }
    }

    private func ttmlCandidates(query: String) async throws -> [MusicTTMLSearchResult] {
        #if DEBUG
        if MusicTTMLPickerQA.enabled { return try await MusicTTMLPickerQA.search(query: query) }
        #endif
        return try await MusicTTMLSearchService().search(query: query)
    }

    private func ttmlText(_ result: MusicTTMLSearchResult) async throws -> String {
        #if DEBUG
        if MusicTTMLPickerQA.enabled { return try await MusicTTMLPickerQA.download() }
        #endif
        return try await MusicTTMLSearchService().download(result)
    }
}

#if DEBUG
/// Explicit UI-test fixtures keep network timing and failures deterministic without bypassing import persistence.
@MainActor private enum MusicTTMLPickerQA {
    static var enabled: Bool { UserDefaults.standard.string(forKey: "qaTTMLSearchFixture") != nil }
    private static var searchDidFail = false
    private static var downloadDidFail = false

    static func search(query: String) async throws -> [MusicTTMLSearchResult] {
        if query == "empty" { return [] }
        if query == "failure", !searchDidFail {
            searchDidFail = true
            throw MusicProviderError.invalidResponse("TTML search fixture")
        }
        if query == "slow" { await lateResponse() }
        return [MusicTTMLSearchResult(id: "qa-ttml", title: "Hush Room", artists: ["Demo Band"], album: "Demo Album")]
    }

    static func download() async throws -> String {
        let mode = UserDefaults.standard.string(forKey: "qaTTMLSearchFixture")
        if mode == "download-failure", !downloadDidFail {
            downloadDidFail = true
            throw MusicProviderError.invalidResponse("TTML download fixture")
        }
        if mode == "slow-download" { await lateResponse() }
        return """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
        <p begin="0s" end="10s"><span begin="0s" end="5s">Hush </span><span begin="5s" end="10s">Room</span></p>
        </div></body></tt>
        """
    }

    private static func lateResponse() async {
        // Ignore caller cancellation to exercise the view's stale-answer guards as well as Task.cancel().
        _ = await Task.detached { try? await Task.sleep(for: .seconds(4)) }.value
    }
}
#endif

#if os(iOS)
/// The lyrics' timing on the iPhone's Now Playing (#3995), opened from its menu and gone again by itself, so it never
/// sits over the lines: the lines earlier or later by half a second, kept for the song, and Reset once they moved.
/// It goes after four seconds without a press, or as soon as the lyrics are scrolled or tapped.
struct MusicLyricsTimingBar: View {
    let music: MusicPlaybackSession
    @Binding var isPresented: Bool
    /// Counts presses, so each one starts the four seconds again.
    @State private var presses = 0

    var body: some View {
        HStack(spacing: 2) {
            step("minus", label: "Lyrics Later", by: -0.5)
            VStack(spacing: 1) {
                Text(L10n.text("Lyrics Timing")).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.6))
                Text(offset).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText(value: music.lyricsOffset))
            }
            .lineLimit(1)
            .frame(minWidth: 86)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(music.lyricsOffset == 0 ? L10n.text("Lyrics in sync") : offset)
            step("plus", label: "Lyrics Earlier", by: 0.5)
            if music.lyricsOffset != 0 {
                Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 22).padding(.horizontal, 2)
                button("arrow.counterclockwise", label: "Reset") { music.resetLyricsOffset() }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glassSurface(.regular, in: Capsule())
        .animation(.smooth(duration: 0.25), value: music.lyricsOffset)
        .task(id: presses) {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { isPresented = false }
        }
    }

    private var offset: String {
        music.lyricsOffset == 0 ? "0.0 s" : String(format: "%+.1f s", music.lyricsOffset)
    }

    private func step(_ symbol: String, label: String, by seconds: Double) -> some View {
        button(symbol, label: label) { music.adjustLyrics(by: seconds) }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 42, height: 42).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }
}
#endif
#endif

#if !os(tvOS)
import SwiftUI
import TVCore

/// What the local library page lists.
enum MusicLocalSection: String, CaseIterable, Hashable {
    case songs, albums, artists
    var name: String {
        switch self {
        case .songs: L10n.text("Songs")
        case .albums: L10n.text("Albums")
        case .artists: L10n.text("Artists")
        }
    }
}

/// The songs in the listener's folders (#2120, #4860): songs, albums and artists from the index, searched there, and
/// indexed again when the page opens if the last run was a while ago, or at once from Rescan.
struct MusicLocalView: View {
    @Environment(Store.self) private var store
    static var title: String { L10n.text("Local Music") }
    @State private var section = MusicLocalSection.songs
    @State private var query = ""
    @State private var songs: [MusicTrack]?
    @State private var albums: [MusicCollection] = []
    @State private var artists: [MusicLocalArtist] = []
    @State private var picking = false
    @State private var failure: String?
    @State private var picker = MusicSongPicker(.list)

    var body: some View {
        let own = MusicOwnModel.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                header.padding(.bottom, 16)
                MusicOwnChips(sections: MusicLocalSection.allCases, name: \.name, selection: $section)
                if let songs {
                    content(songs)
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .musicOwnSearch(text: $query, prompt: L10n.text("Search Local Music"))
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { add(url) }
        }
        .alert(L10n.text("Unable to Add Folder"), isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button(L10n.text("OK")) { failure = nil }
        } message: { Text(failure ?? "") }
        .task(id: "\(query)|\(section.rawValue)|\(own.localRevision)") { await load() }
        .onChange(of: section) { picker.end() }
        .onChange(of: query) { picker.end() }
        .musicPickerBar(picker, tracks: section == .songs ? songs ?? [] : [])
        .task {
            #if DEBUG
            if let picked = MusicOwnQA.section.flatMap(MusicLocalSection.init(rawValue:)) { section = picked }
            if let text = MusicOwnQA.query { query = text }
            #endif
            await own.scanLocal()
            #if DEBUG
            // The search's list comes after a short pause (`load`).
            if MusicOwnQA.plays { try? await Task.sleep(for: .seconds(1)) }
            if MusicOwnQA.plays, let songs, !songs.isEmpty { store.music.play(MusicOwnPlayButtons.queue(songs, start: 0, source: Self.title)) }
            #endif
        }
    }

    private var header: some View {
        let own = MusicOwnModel.shared
        return VStack(alignment: .leading, spacing: 14) {
            #if os(macOS)
            Text(Self.title).font(.largeTitle.weight(.bold))
            #endif
            Group {
                if let scan = own.scan {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(scan.toRead > 0 ? L10n.text("Reading %lld of %lld songs…", scan.read, scan.toRead) : L10n.text("Indexing… %lld songs found", scan.found))
                    }
                } else {
                    Text([L10n.text("%lld songs", own.localSongs), own.folders.map(\.name).joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(2)
                }
            }
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            // A phone's width takes Play and Shuffle with their names; Rescan and Add Folder then show their symbols.
            ViewThatFits(in: .horizontal) {
                actions(titled: true)
                actions(titled: false)
            }
        }
    }

    private func actions(titled: Bool) -> some View {
        let own = MusicOwnModel.shared
        return HStack(spacing: 10) {
            MusicOwnPlayButtons(tracks: songs ?? [], source: Self.title)
            if section == .songs, !picker.active, songs?.isEmpty == false {
                MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton()
            }
            Group {
                Button { Task { await own.scanLocal(force: true) } } label: { Label(L10n.text("Rescan"), systemImage: "arrow.clockwise") }
                    .controlButton().disabled(own.scan != nil)
                Button { picking = true } label: { Label(L10n.text("Add Folder"), systemImage: "folder.badge.plus") }
                    .controlButton()
            }
            .labelStyle(TitledLabelStyle(titled: titled))
        }
        .fixedSize()
    }

    @ViewBuilder private func content(_ songs: [MusicTrack]) -> some View {
        switch section {
        case .songs:
            if songs.isEmpty {
                if query.isEmpty {
                    EmptyResults(symbol: "folder", title: L10n.text("No Songs Yet"), message: Self.emptyMessage)
                } else {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
                }
            }
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, track in
                MusicTrackRow(track: track, picker: picker, pickable: songs) { store.music.play(MusicOwnPlayButtons.queue(songs, start: index, source: Self.title)) }
            }
        case .albums:
            if albums.isEmpty { EmptyResults(symbol: "square.stack", title: L10n.text("No Albums")) }
            ForEach(albums) { MusicCollectionRow(collection: $0) }
        case .artists:
            if artists.isEmpty { EmptyResults(symbol: "music.mic", title: L10n.text("No Artists")) }
            ForEach(artists) { artist in
                MusicOwnArtistRow(name: artist.name.isEmpty ? L10n.text("Unknown Artist") : artist.name,
                                  detail: L10n.text("%lld songs", artist.songs)) {
                    MusicLocalArtistView(name: artist.name)
                }
            }
        }
    }

    static var emptyMessage: String {
        #if os(iOS)
        L10n.text("Add a folder from Files, iCloud Drive or a USB drive, or copy songs into Yingxia's folder in the Files app or with Finder. MP3, AAC, ALAC, FLAC, WAV and AIFF play.")
        #else
        L10n.text("Add a folder of songs. MP3, AAC, ALAC, FLAC, WAV and AIFF play.")
        #endif
    }

    /// The lists from the index, read away from the main thread.
    private func load() async {
        let text = query, section = section
        try? await Task.sleep(for: .milliseconds(text.isEmpty ? 0 : 250))
        guard !Task.isCancelled else { return }
        let library = MusicLocalLibrary.shared
        let read = await Task.detached(priority: .userInitiated) { () -> ([MusicTrack], [MusicCollection], [MusicLocalArtist]) in
            switch section {
            case .songs: (library.songs(matching: text), [], [])
            case .albums: (library.songs(matching: ""), library.albums(matching: text), [])
            case .artists: (library.songs(matching: ""), [], library.artists(matching: text))
            }
        }.value
        guard !Task.isCancelled else { return }
        songs = read.0; albums = read.1; artists = read.2
    }

    private func add(_ url: URL) {
        do { try MusicOwnModel.shared.addFolder(url) } catch { failure = error.localizedDescription }
    }
}

/// A label with its title, or its symbol alone (the title still read by VoiceOver).
private struct TitledLabelStyle: LabelStyle {
    let titled: Bool
    func makeBody(configuration: Configuration) -> some View {
        if titled { Label(configuration) } else { Label(configuration).labelStyle(.iconOnly) }
    }
}

/// The songs of one artist in the listener's folders.
struct MusicLocalArtistView: View {
    let name: String
    @Environment(Store.self) private var store
    @State private var tracks: [MusicTrack]?
    @State private var picker = MusicSongPicker(.list)

    var body: some View {
        let title = name.isEmpty ? L10n.text("Unknown Artist") : name
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.text("Artist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    #if os(macOS)
                    Text(title).font(.largeTitle.weight(.bold))
                    #endif
                    Text(L10n.text("%lld songs", tracks?.count ?? 0)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        MusicOwnPlayButtons(tracks: tracks ?? [], source: title)
                        if !picker.active, tracks?.isEmpty == false { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton() }
                    }
                    .fixedSize()
                }
                .padding(.bottom, 20)
                let tracks = tracks ?? []
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, picker: picker, pickable: tracks) { store.music.play(MusicOwnPlayButtons.queue(tracks, start: index, source: title)) }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        .musicPickerBar(picker, tracks: tracks ?? [])
        .task {
            let name = name
            tracks = await Task.detached { MusicLocalLibrary.shared.tracks(artist: name) }.value
        }
    }
}
#endif

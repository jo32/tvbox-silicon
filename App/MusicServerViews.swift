import SwiftUI
import TVCore

/// What a server's page lists.
enum MusicServerSection: String, CaseIterable, Hashable {
    case recent, albums, artists, playlists, starred, random
    var name: String {
        switch self {
        case .recent: L10n.text("Recently Added")
        case .albums: L10n.text("Albums")
        case .artists: L10n.text("Artists")
        case .playlists: L10n.text("Playlists")
        case .starred: L10n.text("Starred")
        case .random: L10n.text("Random")
        }
    }
}

/// One server's page and its lists, fetched as they are first shown.
@MainActor @Observable final class MusicServerPageModel {
    let serverID: String
    var section: MusicServerSection = .recent { didSet { Task { await load(section) } } }
    private(set) var albums: [MusicServerSection: [MusicCollection]] = [:]
    private(set) var artists: [MusicServerArtist]?
    private(set) var playlists: [MusicCollection]?
    private(set) var starred: SubsonicClient.Results?
    private(set) var random: [MusicTrack]?
    private(set) var results: SubsonicClient.Results?
    private(set) var loading = false
    private(set) var error: String?
    /// Albums A–Z come a page at a time; false once a page came back short.
    private(set) var moreAlbums = true
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    static let page = 60

    init(serverID: String) { self.serverID = serverID }

    var client: SubsonicClient? { MusicServerLibrary.shared.client(serverID) }

    /// Why a server can't be asked: removed, or its password is no longer on this device.
    static func missing(_ serverID: String) -> String {
        MusicServerLibrary.shared.server(serverID) == nil ? L10n.text("This server was removed.")
            : L10n.text("Enter this server's password again in Music Settings.")
    }

    func load(_ section: MusicServerSection, again: Bool = false) async {
        guard let client else { error = Self.missing(serverID); return }
        switch section {
        case .recent, .albums: if albums[section] != nil && !again { return }
        case .artists: if artists != nil && !again { return }
        case .playlists: if playlists != nil && !again { return }
        case .starred: if starred != nil && !again { return }
        case .random: if random != nil && !again { return }
        }
        loading = true; error = nil
        defer { loading = false }
        do {
            switch section {
            case .recent: albums[.recent] = try await client.albums(.newest, size: Self.page)
            case .albums:
                let first = try await client.albums(.alphabeticalByName, size: Self.page)
                albums[.albums] = first; moreAlbums = first.count == Self.page
            case .artists: artists = try await client.artists()
            case .playlists: playlists = try await client.playlists()
            case .starred: starred = try await client.starred()
            case .random: random = try await client.randomSongs(50)
            }
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The next page of albums A–Z, when the last row shows.
    func loadMoreAlbums() async {
        guard section == .albums, moreAlbums, !loading, let client, let shown = albums[.albums] else { return }
        loading = true
        defer { loading = false }
        if let next = try? await client.albums(.alphabeticalByName, size: Self.page, offset: shown.count) {
            albums[.albums] = shown + next.filter { item in !shown.contains { $0.id == item.id } }
            moreAlbums = next.count == Self.page
        } else {
            moreAlbums = false
        }
    }

    /// Searches after a pause in typing; empty text goes back to the lists.
    func search(_ text: String) {
        searchTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { results = nil; return }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let client else { return }
            loading = true
            defer { loading = false }
            do {
                let found = try await client.search(query)
                if !Task.isCancelled { results = found; error = nil }
            } catch {
                if !Task.isCancelled { self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
            }
        }
    }
}

/// A server's page (#1863, #2256, #4817): recently added, albums, artists, playlists, starred and random songs, and
/// search, each played through the Music queue like any list.
struct MusicServerView: View {
    let serverID: String
    @Environment(Store.self) private var store
    @State private var model: MusicServerPageModel
    @State private var query = ""
    @State private var picker = MusicSongPicker(.list)

    init(serverID: String) {
        self.serverID = serverID
        _model = State(initialValue: MusicServerPageModel(serverID: serverID))
    }

    private var server: MusicServer? { MusicOwnModel.shared.servers.first { $0.id == serverID } }

    var body: some View {
        let title = server?.displayName ?? L10n.text("Music Server")
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                MusicOwnSearchField(text: $query, prompt: L10n.text("Search %@", title))
                if picker.active { MusicPickerBar(picker: picker, tracks: shownSongs).padding(.bottom, 20) }
                #endif
                header(title).padding(.bottom, 16)
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    MusicOwnChips(sections: MusicServerSection.allCases, name: \.name, selection: $model.section)
                    content
                } else {
                    searchResults
                }
                if model.loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40) }
                if let error = model.error {
                    let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Check your network connection and try again."))
                    ErrorState(title: L10n.text("Unable to Load Songs"), message: shown.message, details: shown.details,
                               retry: { Task { await model.load(model.section, again: true) } }, busy: model.loading)
                        .padding(.vertical, 24).tvFocusSection()
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .musicOwnSearch(text: $query, prompt: L10n.text("Search %@", title))
        .onChange(of: query) { _, text in picker.end(); model.search(text) }
        .onChange(of: model.section) { picker.end() }
        .musicPickerBar(picker, tracks: shownSongs)
        .screenBackdrop()
        .screenTitle(title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task {
            #if DEBUG
            if let section = MusicOwnQA.section.flatMap(MusicServerSection.init(rawValue:)) { model.section = section }
            if let text = MusicOwnQA.query { query = text }
            #endif
            await model.load(model.section)
            await MusicOwnModel.shared.syncStars(serverID)
            #if DEBUG
            if MusicOwnQA.plays, let album = model.albums[.recent]?.first ?? model.albums[.albums]?.first,
               let tracks = try? await MusicServerCatalog().tracks(of: album), !tracks.isEmpty {
                store.music.play(MusicQueue(tracks: tracks, collection: album))
            }
            #endif
        }
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: MusicLayout.gap) {
            IconTile(symbol: "server.rack", tint: Brand.indigo, size: MusicLayout.art * 1.2)
            VStack(alignment: .leading, spacing: 4) {
                #if os(macOS)
                Text(title).font(.largeTitle.weight(.bold)).lineLimit(1)
                #endif
                if let server {
                    Text([server.summary, server.username].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.section {
        case .recent, .albums:
            let albums = model.albums[model.section] ?? []
            if albums.isEmpty, !model.loading, model.error == nil, model.albums[model.section] != nil {
                EmptyResults(symbol: "square.stack", title: L10n.text("No Albums"))
            }
            ForEach(albums) { album in
                MusicCollectionRow(collection: album)
                    .onAppear { if album.id == albums.last?.id { Task { await model.loadMoreAlbums() } } }
            }
        case .artists:
            ForEach(model.artists ?? []) { artist in
                MusicOwnArtistRow(name: artist.name, detail: artist.albumCount.map { L10n.text("%lld albums", $0) } ?? "", artwork: artist.artwork) {
                    MusicServerArtistView(serverID: serverID, artistID: artist.id, name: artist.name)
                }
            }
        case .playlists:
            if model.playlists?.isEmpty == true { EmptyResults(symbol: "music.note.list", title: L10n.text("No Playlists")) }
            ForEach(model.playlists ?? []) { MusicCollectionRow(collection: $0) }
        case .starred:
            if let starred = model.starred {
                if starred.songs.isEmpty && starred.albums.isEmpty && starred.artists.isEmpty {
                    EmptyResults(symbol: "star", title: L10n.text("Nothing Starred"),
                                 message: L10n.text("Songs you like here are starred on the server, and songs starred there show here and in Liked Songs."))
                }
                results(starred, source: L10n.text("Starred"))
            }
        case .random:
            if let random = model.random {
                // New Mix shows its symbol alone where the row would not fit a phone.
                ViewThatFits(in: .horizontal) {
                    randomActions(random, titled: true)
                    randomActions(random, titled: false)
                }
                .padding(.bottom, 12).tvFocusSection()
                songs(random, source: MusicServerSection.random.name)
            }
        }
    }

    private func randomActions(_ random: [MusicTrack], titled: Bool) -> some View {
        HStack(spacing: 10) {
            MusicOwnPlayButtons(tracks: random, source: MusicServerSection.random.name)
            Button { Task { await model.load(.random, again: true) } } label: { Label(L10n.text("New Mix"), systemImage: "arrow.clockwise") }
                .labelStyle(TitledLabelStyle(titled: titled))
                .controlButton()
            if !picker.active, !random.isEmpty { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton() }
        }
        .fixedSize()
    }

    /// The songs listed now, which Select picks from.
    private var shownSongs: [MusicTrack] {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return model.results?.songs ?? [] }
        switch model.section {
        case .starred: return model.starred?.songs ?? []
        case .random: return model.random ?? []
        default: return []
        }
    }

    @ViewBuilder private var searchResults: some View {
        if let results = model.results {
            if results.songs.isEmpty && results.albums.isEmpty && results.artists.isEmpty && !model.loading {
                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
            }
            self.results(results, source: query)
        }
    }

    @ViewBuilder private func results(_ results: SubsonicClient.Results, source: String) -> some View {
        if !results.songs.isEmpty {
            HStack {
                SectionHeader(title: L10n.text("Songs"))
                Spacer()
                if !picker.active { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton() }
            }
            .padding(.bottom, 4)
            songs(results.songs, source: source)
        }
        if !results.albums.isEmpty {
            SectionHeader(title: L10n.text("Albums")).padding(.top, 16).padding(.bottom, 4)
            ForEach(results.albums) { MusicCollectionRow(collection: $0) }
        }
        if !results.artists.isEmpty {
            SectionHeader(title: L10n.text("Artists")).padding(.top, 16).padding(.bottom, 4)
            ForEach(results.artists) { artist in
                MusicOwnArtistRow(name: artist.name, detail: artist.albumCount.map { L10n.text("%lld albums", $0) } ?? "", artwork: artist.artwork) {
                    MusicServerArtistView(serverID: serverID, artistID: artist.id, name: artist.name)
                }
            }
        }
    }

    private func songs(_ tracks: [MusicTrack], source: String) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            MusicTrackRow(track: track, picker: picker, pickable: tracks) { store.music.play(MusicQueue(tracks: tracks, start: index, source: source)) }
        }
    }
}

/// An artist on a server: their albums, and Play and Shuffle across them. Go to Artist from a song knows only the
/// name, and finds the artist by a search first.
struct MusicServerArtistView: View {
    let serverID: String
    let artistID: String?
    let name: String
    @Environment(Store.self) private var store
    @State private var albums: [MusicCollection]?
    @State private var tracks: [MusicTrack] = []
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.text("Artist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    #if os(macOS)
                    Text(name).font(.largeTitle.weight(.bold))
                    #endif
                    MusicOwnPlayButtons(tracks: tracks, source: name).tvFocusSection()
                }
                .padding(.bottom, 20)
                if albums == nil && error == nil { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
                if let error {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load Songs"), message: error)
                } else if albums?.isEmpty == true {
                    EmptyResults(symbol: "square.stack", title: L10n.text("No Albums"))
                }
                ForEach(albums ?? []) { MusicCollectionRow(collection: $0) }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(name)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task { await load() }
    }

    private func load() async {
        guard albums == nil else { return }
        guard let client = MusicServerLibrary.shared.client(serverID) else { error = MusicServerPageModel.missing(serverID); return }
        do {
            var id = artistID
            if id == nil {
                let found = try await client.search(name, songs: 0, albums: 0, artists: 10).artists
                id = (found.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? found.first)?.id
            }
            guard let id else { albums = []; return }
            let list = try await client.artist(id).albums
            albums = list
            // The songs of the first albums, for Play and Shuffle: enough for a queue without asking for every album.
            var songs: [MusicTrack] = []
            for album in list.prefix(12) {
                guard let albumID = MusicServerRef.decode(album.collectionID)?.id, let more = try? await client.album(albumID) else { continue }
                songs += more
                if songs.count >= MusicCollections.trackLimit { break }
            }
            tracks = songs
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

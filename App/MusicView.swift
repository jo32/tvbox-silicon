import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

/// Music: search songs, albums or playlists by name (and artist), and play from the best channel
/// found. With no search, the page offers to continue where listening stopped, then shelves of
/// charts, playlists and new albums as Discover has for video, then what played recently.
struct MusicView: View {
    @Environment(Store.self) private var store
    @State private var query = ""
    /// The query Return was pressed for: its direct hit plays once the search knows it. Typing
    /// something else clears it.
    @State private var autoPlayQuery: String?
    @State private var showsSettings = false
    /// The searches this open profile ran, newest first, so the page can offer them again (#1362).
    @AppStorage("musicSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    #if DEBUG
    /// `-qaMusicOpen 1` opens the first album or playlist found, for screenshots.
    @State private var qaOpened: MusicCollection?
    /// `-qaMusicDownload <n>` downloads the first n songs found, once; `-qaMusicDownloads 1` opens
    /// Downloaded Songs.
    @State private var qaDownloaded = false
    @State private var qaDownloads = UserDefaults.standard.bool(forKey: "qaMusicDownloads")
    #endif

    private var history: [String] { SearchHistory.decode(historyData) }

    /// Notes a search the viewer asked for, newest first, once each, twenty deep: as on the video side.
    private func remember(_ text: String) {
        guard Incognito.remembers else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: history))
    }

    /// The searches this profile ran, one tap each: a song found yesterday is found again without
    /// typing it (#1362). Shown while the field is empty, above the page's own shelves.
    @ViewBuilder private var recentSearches: some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, store.musicSearch.query.isEmpty {
            RecentSearches(history: history, clear: { historyData = Data() }) { item in
                query = item
                remember(item)
                store.musicSearch.search(item, kind: Self.searchKind, immediately: true)
            }
        }
    }

    var body: some View {
        let search = store.musicSearch
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty, typed != search.query {
                    SearchQueryButton(query: typed) { remember(typed); search.search(typed, immediately: true) }
                        .padding(.bottom, 12)
                } else if typed.isEmpty {
                    MusicNowPlayingButton()
                }
                #endif
                recentSearches
                #if !os(macOS)
                if !search.query.isEmpty { kinds(search) }
                #endif
                if !search.query.isEmpty { filters(search) }
                content(search)
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .catalogSearchable(text: $query, prompt: L10n.text("Song, artist, album or playlist"))
        #if os(macOS)
        .searchBackButton(!search.query.isEmpty) { query = ""; search.clear() }
        #endif
        .onChange(of: query) { _, text in
            if text.trimmingCharacters(in: .whitespacesAndNewlines) != autoPlayQuery { autoPlayQuery = nil }
            #if os(tvOS)
            // As in Global Search: typing only edits the query, and results change when it is
            // submitted. Results replaced under the keyboard took focus away from the letters.
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { search.clear() }
            #else
            search.search(text, kind: Self.searchKind)
            #endif
        }
        .onSearchSubmit {
            autoPlayQuery = search.kind == .songs || search.kind == .top ? query.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            remember(query)
            search.search(query, kind: Self.searchKind, immediately: true); playDirectHitIfReady()
        }
        .onChange(of: search.busy) {
            playDirectHitIfReady()
            #if DEBUG
            if !search.busy, UserDefaults.standard.bool(forKey: "qaMusicOpen"), qaOpened == nil { qaOpened = search.collections.first }
            let count = UserDefaults.standard.integer(forKey: "qaMusicDownload")
            if !search.busy, count > 0, !qaDownloaded, !search.results.isEmpty {
                qaDownloaded = true
                MusicDownloadLibrary.shared.download(Array(search.results.prefix(count)))
            }
            #endif
        }
        #if DEBUG && os(tvOS)
        // `-qaNowPlayingTab 1` (with `-qaMusicPlay 1 -qaMusicStayOnPage 1`) moves to the sidebar's
        // Now Playing once the song is loaded, for screenshots.
        .onChange(of: store.music.track != nil) { _, loaded in
            if loaded, UserDefaults.standard.bool(forKey: "qaNowPlayingTab") { store.section = .nowPlaying }
        }
        #endif
        #if DEBUG
        .navigationDestination(isPresented: $qaDownloads) {
            #if os(macOS)
            MusicDownloadsView().musicBar()
            #else
            MusicDownloadsView()
            #endif
        }
        #endif
        #if DEBUG
        // `-qaMusicDemoList <n>` opens a long list of demo songs (App/MusicQADemo.swift).
        .onAppear { if let list = MusicQADemo.list, qaOpened == nil { qaOpened = list } }
        .navigationDestination(item: $qaOpened) {
            #if os(macOS)
            MusicCollectionView(collection: $0).musicBar()
            #else
            MusicCollectionView(collection: $0)
            #endif
        }
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        // The shelves load the first time the page shows with nothing searched, not at launch.
        .task(id: search.query.isEmpty) { if search.query.isEmpty { await store.musicBrowse.load() } }
        .tabTitle(L10n.text("Music"))
        #if !os(tvOS)
        .toolbar {
            // One group: Player Style beside Music Settings.
            ToolbarItemGroup {
                if MusicPlayerSkin.offered.count > 1 { MusicPlayerStyleButton() }
                Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel(L10n.text("Music Settings"))
            }
        }
        #endif
        #if os(tvOS)
        .fullScreenCover(isPresented: $showsSettings) { MusicSettingsView() }
        #else
        .sheet(isPresented: $showsSettings) { MusicSettingsView() }
        #endif
        .task {
            if query.isEmpty, !search.query.isEmpty { query = search.query }
            if let kind = Self.searchKind, search.kind != kind { search.search(search.query, kind: kind) }
            #if DEBUG
            // `-qaMusicDecade 2000 -qaMusicGenre pop -qaMusicLanguage mandarin` turns search filters on first.
            let qaFilter = MusicSearchFilter(
                decade: UserDefaults.standard.string(forKey: "qaMusicDecade").flatMap { Int($0) }.flatMap(MusicDecade.init(rawValue:)),
                genre: UserDefaults.standard.string(forKey: "qaMusicGenre").flatMap(MusicGenre.init(rawValue:)),
                language: UserDefaults.standard.string(forKey: "qaMusicLanguage").flatMap(MusicLanguage.init(rawValue:)))
            if !qaFilter.isEmpty { search.setFilter(qaFilter) }
            // `-qaSection music -qaQuery <text> [-qaMusicKind albums] [-qaMusicPlay 1]` searches, and plays the direct hit.
            if query.isEmpty, let text = UserDefaults.standard.string(forKey: "qaQuery") {
                if UserDefaults.standard.bool(forKey: "qaMusicPlay") { autoPlayQuery = text }
                query = text
                search.search(text, kind: UserDefaults.standard.string(forKey: "qaMusicKind").flatMap(MusicSearchKind.init(rawValue:)), immediately: true)
            }
            // `-qaMusicSettings 1` opens Music Settings.
            if UserDefaults.standard.bool(forKey: "qaMusicSettings") { showsSettings = true }
            #endif
        }
    }

    /// Apple TV leads with All, its results in rows; a phone or iPad has only the kinds.
    private static var chips: [MusicSearchKind] {
        #if os(tvOS)
        [.top] + MusicSearchKind.filters
        #else
        MusicSearchKind.filters
        #endif
    }

    /// The Mac shows every kind at once, in rows, with no chips; elsewhere the chips choose one.
    private static var searchKind: MusicSearchKind? {
        #if os(macOS)
        .top
        #else
        nil
        #endif
    }

    private func playDirectHitIfReady() {
        let search = store.musicSearch
        guard let wanted = autoPlayQuery, wanted == search.query, !search.busy else { return }
        autoPlayQuery = nil
        var hit = search.directHit
        #if DEBUG
        // `-qaMusicPlay 1` plays the first result when no single one is clearly meant.
        if hit == nil, UserDefaults.standard.bool(forKey: "qaMusicPlay") { hit = search.results.first }
        #endif
        if let hit, store.music.track?.id != hit.id { playResults(from: hit) }
    }

    private func kinds(_ search: MusicSearchModel) -> some View {
        ChipRow {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Self.chips, id: \.self) { kind in
                        Chip(title: kind.name, selected: search.kind == kind) { search.search(query, kind: kind, immediately: true) }
                    }
                }
            }.padding(.vertical, 4)
        }
        .padding(.bottom, 8)
        .tvFocusSection()
    }

    /// The filters get a row of their own, so one that is on stays in sight.
    @ViewBuilder private func filters(_ search: MusicSearchModel) -> some View {
        if !MusicSearchFilter.facets(for: search.kind).isEmpty {
            ChipRow { HStack(spacing: 8) { MusicFilterMenus(search: search) }.padding(.vertical, 4) }
                .padding(.bottom, 8)
                .tvFocusSection()
        }
    }

    @ViewBuilder private func content(_ search: MusicSearchModel) -> some View {
        if search.query.isEmpty {
            MusicHome { showsSettings = true }
        } else if search.results.isEmpty && search.collections.isEmpty && search.busy {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
        } else if search.failed {
            let shown = ErrorPresentation.summarize(failureDetails(search), fallback: L10n.text("Check your network connection and try again."))
            ErrorState(title: L10n.text("Unable to Search Music"), message: shown.message,
                           details: shown.details, retry: { search.search(query, immediately: true) }, busy: search.busy)
                .padding(.vertical, 24).tvFocusSection()
        } else if search.filteredOut {
            EmptyResults(symbol: "line.3.horizontal.decrease", title: L10n.text("No Matches"),
                         message: L10n.text("No results match these filters. Only songs QQ Music lists have a year, genre and language."),
                         action: L10n.text("Reset Filters"), actionSymbol: "arrow.counterclockwise") { search.setFilter(MusicSearchFilter()) }
        } else if search.empty {
            EmptyResults(symbol: "music.note", title: L10n.text("No Matching Songs"), message: L10n.text("Try the song's full name, or add the artist."))
        } else {
            ForEach(search.failures.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { platform in
                StatusNotice(text: L10n.text("%@ didn't answer, so these results are from the other catalog.", platform.name))
                    .padding(.bottom, 10)
            }
            if search.kind == .top {
                #if os(macOS) || os(tvOS)
                MusicTopResults(search: search) { playResults(from: $0) }
                #endif
            } else if search.kind == .songs || search.kind == .artists {
                ForEach(search.results) { track in MusicTrackRow(track: track) { playResults(from: track) } }
            } else {
                ForEach(search.collections) { collection in MusicCollectionRow(collection: collection) }
            }
        }
    }

    /// A song from the results plays with the results after it queued, so the next one follows.
    private func playResults(from track: MusicTrack) {
        #if os(iOS)
        // Starting a song from the search results left the software keyboard over the list (#3411).
        // Resigning the first responder drops just the keyboard: the search field keeps its query
        // and the results stay, so the next song is still one tap away.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        let results = store.musicSearch.results
        guard let index = results.firstIndex(of: track) else { store.music.play(track); return }
        store.music.play(MusicQueue(tracks: results, start: index))
    }

    private func failureDetails(_ search: MusicSearchModel) -> String {
        search.failures.map { "\($0.key.name): \($0.value.localizedDescription) (\($0.value.detail))" }.sorted().joined(separator: "\n")
    }
}

/// Year, genre and language menus after the kind chips (#649), as many as the kind's results can be narrowed by.
/// A menu names its choice once one is made; the cross clears them all.
private struct MusicFilterMenus: View {
    let search: MusicSearchModel

    var body: some View {
        let filter = search.filter
        ForEach(MusicSearchFilter.facets(for: search.kind), id: \.self) { facet in
            switch facet {
            case .decade: menu("decade", L10n.text("Year"), filter.decade, MusicDecade.allCases, \.name) { $0.decade = $1 }
            case .genre: menu("genre", L10n.text("Genre"), filter.genre, MusicGenre.allCases, \.name) { $0.genre = $1 }
            case .language: menu("language", L10n.text("Language"), filter.language, MusicLanguage.allCases, \.name) { $0.language = $1 }
            }
        }
        if !filter.isEmpty, !MusicSearchFilter.facets(for: search.kind).isEmpty {
            Button { search.setFilter(MusicSearchFilter()) } label: {
                #if os(tvOS)
                Label(L10n.text("Reset Filters"), systemImage: "xmark")
                #elseif os(macOS)
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 30, height: 30)
                    .background(.primary.opacity(0.07), in: Circle()).contentShape(Circle())
                #else
                Image(systemName: "xmark").frame(width: 38, height: 38).glassSurface(.regular, in: Circle())
                #endif
            }
            #if os(tvOS)
            .buttonStyle(DiscoverTVChipStyle(active: false))
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(L10n.text("Reset Filters")).accessibilityIdentifier("music.filter.reset")
        }
    }

    private func menu<Value: Hashable>(_ id: String, _ title: String, _ current: Value?, _ values: [Value], _ name: @escaping (Value) -> String,
                                       set: @escaping (inout MusicSearchFilter, Value?) -> Void) -> some View {
        let choose = { (value: Value?) in var next = search.filter; set(&next, value); search.setFilter(next) }
        return Menu {
            Button { choose(nil) } label: { checked(L10n.text("Any"), current == nil) }
            ForEach(values, id: \.self) { value in Button { choose(value) } label: { checked(name(value), current == value) } }
        } label: {
            #if os(tvOS)
            Text(current.map(name) ?? title)
            #else
            FilterChipLabel(title: current.map(name) ?? title, open: current != nil)
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button).buttonStyle(DiscoverTVChipStyle(active: current != nil))
        #else
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        #endif
        .accessibilityIdentifier("music.filter." + id)
    }

    @ViewBuilder private func checked(_ text: String, _ on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}

enum MusicLayout {
    #if os(tvOS)
    static let rowSpacing: CGFloat = 8, art: CGFloat = 76, gap: CGFloat = 22, header: CGFloat = 260
    #else
    static let rowSpacing: CGFloat = 2, art: CGFloat = 48, gap: CGFloat = 14, header: CGFloat = 150
    #endif
}

/// The Music page with nothing searched: continue listening, shelves to browse, and what played recently.
private struct MusicHome: View {
    @Environment(Store.self) private var store
    let openSettings: () -> Void

    var body: some View {
        let library = store.music.library
        let browse = store.musicBrowse
        let resumable = store.music.track == nil ? library.resumePoint : nil
        let downloads = !MusicDownloadLibrary.shared.items.isEmpty
        let empty = library.history.isEmpty && resumable == nil && !downloads && browse.sections.isEmpty && !browse.loading && store.playlists.playlists.isEmpty
        #if os(tvOS)
        // Apple TV has no toolbar button for Music Settings (where music sources are added), so the page offers it
        // here once there is something to show; the empty page below has its own (#1024).
        if !empty {
            HStack(spacing: 24) {
                Button(action: openSettings) { Label(L10n.text("Music Settings"), systemImage: "slider.horizontal.3") }
                    .glassPill()
                    .accessibilityIdentifier("music.settings")
                if MusicPlayerSkin.offered.count > 1 { MusicPlayerStyleButton().menuStyle(.button).glassPill() }
            }
            .focusSection()
            .padding(.bottom, 20)
        }
        #endif
        if let point = resumable, let track = point.queue.current {
            MusicContinueCard(point: point, track: track).padding(.bottom, 20)
        }
        let liked = store.favorites.musicTracks.count
        if liked > 0 { MusicLikedLink(count: liked).padding(.bottom, 20) }
        let likedCollections = store.favorites.musicCollections.count
        if likedCollections > 0 { MusicLikedCollectionsLink(count: likedCollections).padding(.bottom, 20) }
        let playlists = store.playlists.playlists.count
        if playlists > 0 { MusicPlaylistsLink(count: playlists).padding(.bottom, 20) }
        if downloads { MusicDownloadsLink().padding(.bottom, 20) }
        if !browse.sections.isEmpty {
            MusicBrowseShelves(sections: browse.sections).padding(.bottom, 28)
        } else if browse.loading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
        }
        if browse.incomplete && !browse.loading {
            Button { Task { await browse.load() } } label: {
                Label(L10n.text("Some lists couldn't load. Try again."), systemImage: "arrow.clockwise")
                    #if !os(tvOS)
                    .font(.subheadline).frame(maxWidth: .infinity).padding(.vertical, 8)
                    #endif
            }
            #if os(tvOS)
            .controlButton().frame(maxWidth: .infinity)
            #else
            .buttonStyle(.plain)
            #endif
            .padding(.bottom, 20)
        }
        if !library.history.isEmpty {
            HStack {
                SectionHeader(title: L10n.text("Recently Played"))
                Spacer()
                Button(L10n.text("Clear")) { library.clearHistory() }.controlButton()
            }
            .padding(.bottom, 8)
            .tvFocusSection()
            ForEach(library.history.prefix(20)) { entry in
                // One entry can go on its own, from its menu, besides Clear for all of them (#1742).
                if let collection = entry.collection {
                    MusicCollectionRow(collection: collection) { library.remove(entry) }
                } else if let track = entry.track {
                    MusicTrackRow(track: track, removeFromHistory: { library.remove(entry) }) { store.music.play(track) }
                }
            }
            if library.history.count > 20 {
                // The rest of a long history waits on its own page, as the liked songs have (#2004).
                RouteLink { MusicRecentlyPlayedView() } label: {
                    HStack(spacing: MusicLayout.gap) {
                        Text(L10n.text("See All")).font(.headline).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .glassRow()
                .tvFocusSection()
                .accessibilityIdentifier("music.recentlyPlayed.all")
            }
        } else if empty {
            EmptyPage(symbol: "music.note", title: L10n.text("Search for a Song"),
                      message: L10n.text("Type a song's name, or its name and the artist. Yingxia finds the recording and plays it from the best channel available, lossless first."),
                      action: L10n.text("Music Settings"), actionSymbol: "slider.horizontal.3", perform: openSettings)
                .frame(minHeight: 420)
        }
    }
}

private struct MusicContinueCard: View {
    @Environment(Store.self) private var store
    let point: MusicResumePoint
    let track: MusicTrack

    var body: some View {
        Button { store.music.resume() } label: {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: track.artwork, size: MusicLayout.art * 1.4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("Continue Playing")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    Text(track.title).font(.headline).lineLimit(1)
                    Text([track.artistLine, point.queue.source, L10n.text("Stopped at %@", MusicTime.text(point.position))]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.circle.fill").font(.system(size: MusicLayout.art * 0.6)).foregroundStyle(Brand.accent)
            }
            .padding(14)
            .contentPanel(cornerRadius: 20)
            .contentShape(Rectangle())
        }
        .panelCardButton(cornerRadius: 20)
    }
}

struct MusicTrackRow: View {
    @Environment(Store.self) private var store
    let track: MusicTrack
    /// Its place in an album or playlist, shown instead of the cover.
    var number: Int?
    /// Off when a heart beside the row removes the favorite, so the row does not show a second heart.
    var showsFavoriteMark = true
    /// In Recently Played: takes this song out of it, from the row's menu.
    var removeFromHistory: (() -> Void)?
    /// On a playlist's page: takes this song out of the playlist, from the row's menu.
    var removeFromPlaylist: (() -> Void)?
    /// In Cached Songs: exports the saved copy from the row's menu.
    var export: (() -> Void)?
    let action: () -> Void

    var body: some View {
        let current = store.music.track?.id == track.id
        Button(action: action) {
            HStack(spacing: MusicLayout.gap) {
                if let number {
                    Text("\(number)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: MusicLayout.art * 0.6, alignment: .trailing)
                } else {
                    MusicArtwork(url: track.artwork, size: MusicLayout.art)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.headline).lineLimit(1)
                        .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                    Text([track.artistLine, number == nil ? track.album : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                ForEach(track.tags.sorted(), id: \.self) { tag in Pill(text: tag.name) }
                if current { MusicActivityMark() }
                // A slot for the download state on every row, saved or not, and lengths at least as wide
                // as "00:00", trailing: the marks and the lengths each stay in a column.
                Group {
                    if let saved = MusicDownloadLibrary.shared.item(for: track) { DownloadState(status: saved.status, fraction: saved.fraction) }
                }
                .frame(width: DownloadState.size * 1.2)
                if showsFavoriteMark, store.favorites.contains(.music(track)) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: DownloadState.size, weight: .semibold))
                        .foregroundStyle(Brand.rose)
                        .accessibilityHidden(true)
                }
                if let duration = track.duration {
                    ZStack(alignment: .trailing) {
                        Text(verbatim: "00:00").hidden()
                        Text(MusicTime.text(duration))
                    }
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, number == nil ? 6 : 10)
            .contentShape(Rectangle())
        }
        .glassRow()
        // On Apple TV, a long press.
        .contextMenu {
            FavoriteMenuButton(item: .music(track), name: track.title)
            Button { store.music.playNext([track]) } label: { Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { store.music.addToUpNext([track]) } label: { Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward") }
            MusicPlaylistMenu(tracks: [track])
            MusicArtistMenu(track: track)
            MusicAlbumMenu(track: track)
            MusicVideoMenuItem(track: track)
            Divider()
            MusicDownloadMenuItems(tracks: [track])
            if let export {
                Button(L10n.text("Export"), systemImage: "square.and.arrow.up", action: export)
            }
            if let removeFromHistory { MusicRemoveFromHistoryButton(action: removeFromHistory) }
            if let removeFromPlaylist {
                Divider()
                Button(role: .destructive, action: removeFromPlaylist) { Label(L10n.text("Remove from Playlist"), systemImage: "minus.circle") }
            }
        }
        .accessibilityLabel(Text([track.title, track.artistLine].joined(separator: ", ")))
    }
}

private struct MusicRemoveFromHistoryButton: View {
    let action: () -> Void
    var body: some View {
        Divider()
        Button(role: .destructive, action: action) { Label(L10n.text("Remove from Recently Played"), systemImage: "minus.circle") }
    }
}

/// "Go to Artist" in a song's menu (#1755): the artist's songs on a page of their own, one item for each artist
/// when several sing it. Left out where no stack can take the page.
struct MusicArtistMenu: View {
    @Environment(\.openRoute) private var openRoute
    let track: MusicTrack

    var body: some View {
        let artists = track.artists.filter { !$0.isEmpty }
        if let openRoute, let first = artists.first {
            if artists.count == 1 {
                button(first, label: L10n.text("Go to Artist"), openRoute)
            } else {
                Menu {
                    ForEach(artists, id: \.self) { button($0, label: $0, openRoute) }
                } label: {
                    Label(L10n.text("Go to Artist"), systemImage: "music.mic")
                }
            }
        }
    }

    private func button(_ artist: String, label: String, _ openRoute: RouteOpener) -> some View {
        Button { openRoute(Route { AnyView(MusicArtistView(name: artist)) }) } label: { Label(label, systemImage: "music.mic") }
    }
}

/// "Go to Album" in a song's menu (#3862), beside Go to Artist: the album's page, as an album found in search opens.
/// Left out for a song naming no album, and where no stack can take the page.
struct MusicAlbumMenu: View {
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let track: MusicTrack

    var body: some View {
        if let openRoute, MusicAlbumLookup.canLook(track), albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
            Button {
                let track = track
                openRoute(Route { AnyView(MusicTrackAlbumView(track: track)) })
            } label: { Label(L10n.text("Go to Album"), systemImage: "square.stack") }
        }
    }
}

extension RouteOpener {
    /// Go to Artist and Go to Album in Now Playing's menu (#3862). Now Playing is over every stack, with none of its
    /// own: it closes, and the page is pushed onto the stack of the section underneath, as the assistant's pages are.
    static func underNowPlaying(_ store: Store) -> RouteOpener {
        RouteOpener { [weak store] route in
            guard let store else { return }
            store.music.presentsPlayer = false
            Task { try? await AgentNavigator.push(route, in: AgentNavigator.currentStack(store), store: store) }
        }
    }
}

extension EnvironmentValues {
    /// The album whose page is on screen: its songs' menus leave out Go to Album, which would open it again.
    @Entry var musicAlbumOnScreen: String? = nil
}

/// A song's album page. A song that carries its album's ID opens it at once; an older saved one, or one only Migu or
/// Kuwo listed, finds it by an album search first.
struct MusicTrackAlbumView: View {
    let track: MusicTrack
    @Environment(Store.self) private var store
    @State private var album: MusicCollection?
    @State private var searched = false

    init(track: MusicTrack) {
        self.track = track
        _album = State(initialValue: MusicAlbumLookup.known(track))
    }

    var body: some View {
        if let album {
            MusicCollectionView(collection: album)
        } else {
            Group {
                if searched {
                    EmptyResults(symbol: "square.stack", title: L10n.text("Album Not Found"), message: track.album, fills: true)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackdrop()
            .screenTitle(track.album ?? "")
            .musicPlayerInset()
            .task {
                guard !searched else { return }
                let sources = MusicAlbumLookup.platforms.compactMap { store.musicSearch.source(for: $0) }
                album = await MusicAlbumLookup.find(track, in: sources)
                searched = true
            }
        }
    }
}

/// Likes an album or playlist, or unlikes it: Liked Albums & Playlists on the Music page keeps them (#720).
struct MusicCollectionLikeButton: View {
    @Environment(Store.self) private var store
    let collection: MusicCollection
    /// Only the heart, for a row of round buttons, in a square this wide when given.
    var iconOnly = false
    var side: CGFloat?

    var body: some View {
        let on = store.favorites.contains(collection)
        Button { store.favorites.toggle(collection) } label: {
            let label = Label(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? (iconOnly ? "heart.fill" : "heart.slash") : "heart")
            if iconOnly { label.labelStyle(.iconOnly).frame(width: side, height: side) } else { label }
        }
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", collection.title) : L10n.text("Add %@ to favorites", collection.title))
    }
}

private struct MusicCollectionRow: View {
    let collection: MusicCollection
    /// In Recently Played: takes this album or playlist out of it, from the row's menu.
    var removeFromHistory: (() -> Void)?

    var body: some View {
        RouteLink {
            MusicCollectionView(collection: collection)
        } label: {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: collection.artwork, size: MusicLayout.art, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 3) {
                    Text(collection.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(MusicCollectionView.details(collection)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
        // On Apple TV, a long press.
        .contextMenu {
            MusicCollectionLikeButton(collection: collection)
            if let removeFromHistory { MusicRemoveFromHistoryButton(action: removeFromHistory) }
        }
    }
}

/// The way to liked albums and playlists, under Liked Songs on the Music page.
private struct MusicLikedCollectionsLink: View {
    let count: Int

    var body: some View {
        RouteLink { MusicLikedCollectionsView() } label: {
            HStack(spacing: MusicLayout.gap) {
                Image(systemName: "square.stack.fill")
                    .font(.system(size: MusicLayout.art * 0.42, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.rose.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicLikedCollectionsView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(L10n.text("%lld albums and playlists", count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
    }
}

/// Albums and playlists liked from their pages, newest first (#720). Unlike one from its menu, or on its page.
struct MusicLikedCollectionsView: View {
    @Environment(Store.self) private var store

    static var title: String { L10n.text("Liked Albums & Playlists") }

    var body: some View {
        let collections = store.favorites.musicCollections
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                Text(Self.title).font(.largeTitle.weight(.bold)).padding(.bottom, 20)
                #endif
                if collections.isEmpty {
                    EmptyResults(symbol: "heart", title: L10n.text("No Liked Albums or Playlists"),
                                 message: L10n.text("Like an album or playlist on its page, and it waits here."))
                }
                ForEach(collections) { MusicCollectionRow(collection: $0) }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

/// An artist's songs (#1755): what searching the catalogs by the artist's name finds, the best known first.
struct MusicArtistView: View {
    let name: String
    @Environment(Store.self) private var store
    /// Its own search, so the Music page keeps what was searched there. Made when the page first shows.
    @State private var search: MusicSearchModel?
    /// The artist in Apple Music's catalog: picture, notes, and which songs are their best known.
    @State private var apple: AppleMusicCatalog.Artist?

    var body: some View {
        let tracks = AppleMusicCatalog.ranked(search?.results ?? [], top: apple?.topSongs ?? [])
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                header(tracks).padding(.bottom, 20)
                if let search {
                    if tracks.isEmpty && (search.busy || search.query.isEmpty) {
                        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60)
                    } else if search.failed {
                        let raw = search.failures.map { "\($0.key.name): \($0.value.localizedDescription) (\($0.value.detail))" }.sorted().joined(separator: "\n")
                        let shown = ErrorPresentation.summarize(raw, fallback: L10n.text("Check your network connection and try again."))
                        ErrorState(title: L10n.text("Unable to Search Music"), message: shown.message,
                                   details: shown.details,
                                   retry: { search.search(name, kind: .artists, immediately: true) }, busy: search.busy)
                            .padding(.vertical, 24).tvFocusSection()
                    } else if search.empty {
                        EmptyResults(symbol: "music.mic", title: L10n.text("No Matching Songs"))
                    }
                }
                #if os(macOS)
                MusicSongTable(tracks: tracks) { store.music.play(MusicQueue(tracks: tracks, start: $0, source: name)) }
                #else
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track) { store.music.play(MusicQueue(tracks: tracks, start: index, source: name)) }
                }
                #endif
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
        .task {
            guard search == nil else { return }
            let model = MusicSearchModel(catalogs: MusicSearchModel.defaultCatalogs() + [MusicExtensionCatalog()], kind: .artists)
            search = model
            model.search(name, kind: .artists, immediately: true)
            apple = await AppleMusicCatalog.shared.artist(named: name)
        }
    }

    private func header(_ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("Artist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            #if os(macOS)
            Text(name).font(.largeTitle.weight(.bold))
            #endif
            if let apple { MusicAppleArtistSummary(artist: apple) }
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: name)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, source: name)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
            }
            .fixedSize()
            .tvFocusSection()
        }
    }
}

/// An album or playlist: its tracks, Play and Shuffle. Playing a track queues the whole list from it.
/// A catalog that pages (music extensions) is read a page at a time as the list scrolls, so the page opens on its
/// first songs instead of every page's worth, each with its own cover requests.
struct MusicCollectionView: View {
    let collection: MusicCollection
    @Environment(Store.self) private var store
    @State private var tracks: [MusicTrack] = []
    @State private var loading = false
    /// The next page of a paged catalog is on its way, so the foot of the list shows a spinner, not another request.
    @State private var loadingMore = false
    /// The next page to ask for; nil once the catalog has answered its last page.
    @State private var nextPage: Int? = 1
    /// Whether the catalog has more pages to read. A catalog that does not page reads its whole list at once.
    private var moreToCome: Bool { nextPage != nil }
    @State private var error: String?
    /// A later page failed: the songs already loaded stay, and the foot of the list offers to try again.
    @State private var pageError: String?
    /// Play, Shuffle or a song was pressed here: the pages read after that go to the queue as well.
    @State private var started = false
    /// The album in Apple Music's catalog, for its notes, release date and label.
    @State private var apple: AppleMusicCatalog.Album?

    static func details(_ collection: MusicCollection) -> String {
        [collection.subtitle, collection.trackCount.map { L10n.text("%lld songs", $0) }, collection.year, collection.platform.name]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                #endif
                #if os(macOS)
                MusicCollectionHeader(collection: collection, tracks: tracks, apple: apple?.artwork,
                                      play: { play($0, shuffled: $1) }, whole: rest).padding(.bottom, 28)
                #else
                header.padding(.bottom, 24)
                #endif
                if loading && tracks.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
                if let error {
                    let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Check your network connection and try again."))
                    ErrorState(title: L10n.text("Unable to Load Songs"), message: shown.message,
                                   details: shown.details, retry: { Task { await load() } }, busy: loading)
                        .padding(.vertical, 24).tvFocusSection()
                }
                #if os(macOS)
                MusicSongTable(tracks: tracks, numbered: collection.kind == .album, onLastRowAppear: loadNextPage) {
                    play(MusicQueue(tracks: tracks, start: $0, collection: collection))
                }
                #else
                ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
                    MusicTrackRow(track: track, number: index + 1) {
                        play(MusicQueue(tracks: tracks, start: index, collection: collection))
                    }
                    // Reaching the last song reads the next page, and the spinner below it says so while it waits.
                    .onAppear { if index == tracks.count - 1 { loadNextPage() } }
                }
                #endif
                #if os(macOS)
                // The table is a lazy stack inside this one, and its last row does not always come into view at the
                // foot of a first page taller than the window; this line below the table does.
                if moreToCome, !loadingMore, pageError == nil, !tracks.isEmpty {
                    Color.clear.frame(height: 1).onAppear { loadNextPage() }
                }
                #endif
                if loadingMore {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
                        .accessibilityLabel(L10n.text("Loading more songs"))
                }
                if let pageError, error == nil {
                    // The songs already listed stay; only the rest didn't come.
                    VStack(spacing: 8) {
                        Text(ErrorPresentation.summarize(pageError, fallback: L10n.text("Check your network connection and try again.")).message)
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L10n.text("Try Again")) { retryPage() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                }
                if let apple, MusicAppleAlbumAbout.shows(apple) { MusicAppleAlbumAbout(album: apple) }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .environment(\.musicAlbumOnScreen, collection.kind == .album ? collection.title : nil)
        .screenBackdrop()
        .screenTitle(collection.title)
        #if os(macOS)
        // The header already names it in large type.
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task {
            if tracks.isEmpty { await load() }
            if collection.kind == .album, apple == nil {
                apple = await AppleMusicCatalog.shared.album(title: collection.title, artist: collection.subtitle)
            }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaMusicPlay"), store.music.track == nil, !tracks.isEmpty {
                store.music.play(MusicQueue(tracks: tracks, collection: collection))
            }
            // `-qaMusicSaveCollection 1` downloads the album or playlist, for its shelf in Downloaded Songs.
            if UserDefaults.standard.bool(forKey: "qaMusicSaveCollection"), !tracks.isEmpty {
                MusicDownloadLibrary.shared.download(tracks, from: collection)
            }
            #endif
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: MusicLayout.gap * 1.4) {
                MusicLargeArtwork(url: collection.artwork, lookup: .album(apple?.artwork), size: MusicLayout.header,
                                  symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text(collection.kind == .album ? "Album" : "Playlist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    Text(collection.title).font(.title2.weight(.bold)).lineLimit(2)
                    Text(Self.details(collection)).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            HStack(spacing: 10) {
                    Button { play(MusicQueue(tracks: tracks, collection: collection)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { play(MusicQueue.shuffled(tracks, collection: collection), shuffled: true) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                    MusicDownloadButton(tracks: tracks, collection: collection, whole: rest).controlButton()
                    MusicCollectionLikeButton(collection: collection, iconOnly: true).controlButton()
            }
            .fixedSize()
            .disabled(tracks.isEmpty)
        }
        .tvFocusSection()
    }

    /// The first page. A catalog that pages answers 20 songs, so a playlist opens at once; the rest arrives as the
    /// list scrolls (`pageLoad`). The whole list is still there for a catalog that does not page.
    private func load() async {
        #if DEBUG
        if let demo = MusicQADemo.tracks(of: collection) { tracks = demo; nextPage = nil; return }
        #endif
        guard let source = store.musicSearch.source(for: collection.platform) else { return }
        loading = true; error = nil; pageError = nil
        defer { loading = false }
        do {
            if let paged = source as? any MusicPagedCollectionSource {
                tracks = try await paged.tracks(of: collection, page: 1)
                nextPage = tracks.isEmpty ? nil : 2
            } else {
                tracks = try await source.tracks(of: collection)
                nextPage = nil
            }
        } catch {
            self.error = MusicProviderError(error).localizedDescription + " (" + MusicProviderError(error).detail + ")"
        }
    }

    /// Called as the last song comes into view: reads the next page, once, even when the row reappears (a scroll back
    /// and forth). A page that fails leaves the songs already shown, and the foot of the list offers to try it again
    /// (`retryPage`).
    private func loadNextPage() { pageLoad() }

    /// Asks for the failed page again, from the foot of the list.
    private func retryPage() {
        pageError = nil
        pageLoad()
    }

    /// Starts reading `nextPage`, if there is one and nothing else is: `loadingMore` is set before the task begins, so
    /// the last row appearing again while the page is on its way does not ask twice.
    private func pageLoad() {
        guard let page = nextPage, !loadingMore, pageError == nil else { return }
        loadingMore = true
        Task { await fetch(page) }
    }

    /// Reads `page` and adds its new songs. The list ends at a page that brings none (an empty one, or one that only
    /// repeats songs already listed: a list that ignores the page), as it always has, and at `trackLimit`. A page
    /// shorter than the one before is not the end: extensions answer pages of their own size. The queue this page
    /// started gets the songs too.
    private func fetch(_ page: Int) async {
        defer { loadingMore = false }
        guard let paged = store.musicSearch.source(for: collection.platform) as? any MusicPagedCollectionSource else { nextPage = nil; return }
        do {
            let found = try await paged.tracks(of: collection, page: page)
            let known = Set(tracks.map(\.id))
            let fresh = found.filter { !known.contains($0.id) }
            tracks += fresh
            nextPage = fresh.isEmpty || tracks.count >= MusicCollections.trackLimit ? nil : page + 1
            if started { store.music.extend(fresh, of: collection) }
        } catch {
            // The songs already listed stay; the foot of the list says what went wrong, once, rather than asking again
            // every time it comes into view.
            pageError = MusicProviderError(error).localizedDescription + " (" + MusicProviderError(error).detail + ")"
        }
    }

    /// Plays `queue`, made of the songs read so far. When the catalog has more pages the player reads on behind it
    /// (`MusicPlaybackSession.play(_:of:from:after:mixed:)`), so Play and Shuffle take the album or playlist as they
    /// did when its page read it at once, not only the part the page has shown.
    private func play(_ queue: MusicQueue, shuffled: Bool = false) {
        started = true
        if let page = nextPage, let paged = store.musicSearch.source(for: collection.platform) as? any MusicPagedCollectionSource {
            store.music.play(queue, of: collection, from: paged, after: page - 1, mixed: shuffled)
        } else {
            store.music.play(queue)
        }
    }

    /// `whole`, for Cache and Add to Up Next while there are pages still to read; nil once `tracks` is the whole list.
    private var rest: (() async -> [MusicTrack])? {
        guard moreToCome else { return nil }
        return { await whole() }
    }

    /// The songs as the list was read when its page opened, before it paged (`MusicCollections.eagerPages` pages): for
    /// Cache and Add to Up Next, which take the list whole.
    private func whole() async -> [MusicTrack] {
        // Bounded: a page on its way is waited for, never for ever.
        for _ in 0..<200 {
            guard let page = nextPage, page <= MusicCollections.eagerPages, pageError == nil else { break }
            if loadingMore { try? await Task.sleep(for: .milliseconds(100)); continue }
            loadingMore = true
            await fetch(page)
        }
        return tracks
    }
}

/// The way to liked songs, at the top of the Music page: every song saved with Like, played as one list.
struct MusicLikedLink: View {
    let count: Int

    var body: some View {
        RouteLink { MusicLikedView() } label: {
            HStack(spacing: MusicLayout.gap) {
                #if os(iOS)
                SectionGlyph(section: .favorites, size: MusicLayout.art)
                #else
                Image(systemName: AppSection.favorites.icon)
                    .font(.system(size: MusicLayout.art * 0.46, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .background(Brand.rose.gradient, in: RoundedRectangle(cornerRadius: MusicLayout.art * 0.3, style: .continuous))
                    .accessibilityHidden(true)
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text(MusicLikedView.title).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    Text(L10n.text("%lld songs", count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .glassRow()
    }
}

/// Liked songs saved without a cover (#3865) look for one in the other catalogs when Liked Songs opens: a few at a time,
/// each once a launch, so the list shows covers before every song has been played.
@MainActor enum MusicLikedCovers {
    private static var looked: Set<String> = []
    static let perVisit = 12

    static func fill(_ favorites: Favorites) async {
        let bare = favorites.musicTracks.filter { $0.artwork == nil && $0.source == nil && $0.ids[.ext] == nil && !looked.contains($0.id) }
        guard !bare.isEmpty else { return }
        let finder = MusicCompanionFinder(catalogs: MusicSearchModel.defaultCatalogs())
        for track in bare.prefix(perVisit) {
            guard !Task.isCancelled else { return }
            looked.insert(track.id)
            if let wider = await finder.find(track) { favorites.widen(wider) }
        }
    }
}

/// The songs saved with Like, newest first. Play, Shuffle and Add to Up Next treat them as one list,
/// so liking songs is all it takes to build a playlist.
struct MusicLikedView: View {
    @Environment(Store.self) private var store

    static var title: String { L10n.text("Liked Songs") }
    /// Narrows the list by title, artist or album (#1854); Play and Shuffle then take what shows.
    @State private var filter = ""

    var body: some View {
        let liked = store.favorites.musicTracks
        let tracks = filter.isEmpty ? liked : liked.filter { $0.matches(filter) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                header(tracks).padding(.bottom, 20)
                if liked.isEmpty {
                    EmptyResults(symbol: "heart", title: L10n.text("No Liked Songs"),
                                 message: L10n.text("Like a song from its menu, and it waits here, ready to play as one list."))
                } else if tracks.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
                }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    HStack(spacing: 10) {
                        MusicTrackRow(track: track, showsFavoriteMark: false) {
                            store.music.play(MusicQueue(tracks: tracks, start: index, source: Self.title))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The row's own menu has Unlike, which is how the remote removes it.
                        #if !os(tvOS)
                        FavoriteHeartButton(item: .music(track), name: track.title)
                            .fixedSize()
                        #endif
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        // Not on Apple TV: the system search there takes the top of the page for its keyboard row.
        // On iOS 26+, pushing from MusicView's .searchable drawer to a second .searchable drawer makes
        // UIKit hide both search bars' Liquid Glass capsules until the navigation transition finishes
        // (#2443). A pinned glass search field here keeps both pages' capsules visible throughout.
        #if os(iOS)
        .musicLikedSearch(text: $filter)
        #elseif !os(tvOS)
        .catalogSearchable(text: $filter, prompt: L10n.text("Search Liked Songs"), endsWhenIdle: true)
        #endif
        .screenBackdrop()
        .screenTitle(Self.title)
        #if os(macOS)
        // The header names it in large type, as on the other Music pages.
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task { await MusicLikedCovers.fill(store.favorites) }
    }

    private func header(_ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(macOS)
            Text(Self.title).font(.largeTitle.weight(.bold))
            #endif
            Text(L10n.text("%lld songs", tracks.count))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: Self.title)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, source: Self.title)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .controlButton()
                    Button { store.music.addToUpNext(tracks) } label: {
                        Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                    }
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
            }
            .fixedSize()
            .tvFocusSection()
        }
    }
}

#if os(iOS)
private extension View {
    /// On iOS 26+, pins a Liquid Glass search bar under the navigation bar instead of a second
    /// `.searchable` drawer, so pushing from or popping back to `MusicView` keeps both search bars'
    /// Liquid Glass capsules visible without UIKit's transition-end delay (#2443).
    @ViewBuilder func musicLikedSearch(text: Binding<String>) -> some View {
        if #available(iOS 26, *) {
            scrollDismissesKeyboard(.interactively)
                .topBar { MusicLikedSearchBar(text: text) }
        } else {
            catalogSearchable(text: text, prompt: L10n.text("Search Liked Songs"), endsWhenIdle: true)
        }
    }
}

/// Pinned Liquid Glass search field for `MusicLikedView` on iOS 26+, matching the geometry of
/// `MusicView`'s navigation bar drawer without attaching a competing `UISearchController`.
@available(iOS 26, *)
private struct MusicLikedSearchBar: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    TextField(L10n.text("Search Liked Songs"), text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($focused)
                        .onSubmit { focused = false }
                    if !text.isEmpty {
                        Button { text = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Clear"))
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .glassSurface(.regular.interactive(), in: Capsule())
                .contentShape(Capsule())
                .onTapGesture { if !focused { focused = true } }
                if focused {
                    Button { focused = false } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .glassSurface(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Close"))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: focused)
        .padding(.horizontal, Layout.gutter)
        .padding(.bottom, 10)
        .frame(maxWidth: Layout.maxWidth)
        .frame(maxWidth: .infinity)
    }
}
#endif

/// Everything played recently, on its own page: the Music home keeps only the first twenty entries,
/// so a long history stops pushing the rest of the page down (#2004). The rows are the home's, each
/// removable from its menu, and Clear empties the list as it always did.
struct MusicRecentlyPlayedView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let library = store.music.library
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                HStack {
                    SectionHeader(title: L10n.text("Recently Played"))
                    Spacer()
                    Button(L10n.text("Clear")) { library.clearHistory() }.controlButton()
                }
                .padding(.bottom, 8)
                .tvFocusSection()
                ForEach(library.history) { entry in
                    if let collection = entry.collection {
                        MusicCollectionRow(collection: collection) { library.remove(entry) }
                    } else if let track = entry.track {
                        MusicTrackRow(track: track, removeFromHistory: { library.remove(entry) }) { store.music.play(track) }
                    }
                }
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(L10n.text("Recently Played"))
        #if os(macOS)
        // The section header names it, as on the other Music pages.
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

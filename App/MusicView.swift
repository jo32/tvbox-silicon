import SwiftUI
import TVCore
#if os(iOS)
import UIKit
#endif

/// The Music page's search field. On the Mac it is in the window's toolbar; elsewhere it belongs to the search page
/// alone (#8701): over the shelves it took a row on iPhone, and on Apple TV it opened the keyboard (and the phone's
/// keyboard notice) before anything was asked for.
private struct MusicSearchField: ViewModifier {
    @Binding var query: String
    let isSearchPage: Bool
    #if os(iOS)
    @State private var presented = false
    #endif
    private var prompt: String { L10n.text("Song, artist, album or playlist") }
    func body(content: Content) -> some View {
        #if os(iOS)
        if isSearchPage {
            content.searchable(text: $query, isPresented: $presented, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
                // Opened to type; opened on the last search, its results are what is wanted.
                .task { if query.isEmpty { presented = true } }
        } else {
            content
        }
        #elseif os(tvOS)
        if isSearchPage { content.catalogSearchable(text: $query, prompt: prompt) } else { content }
        #else
        content.catalogSearchable(text: $query, prompt: prompt)
        #endif
    }
}

/// Music: search songs, albums or playlists by name (and artist), and play from the best channel
/// found. With no search, the page offers to continue where listening stopped, then shelves of
/// charts, playlists and new albums as Discover has for video, then what played recently.
struct MusicView: View {
    /// The search page, opened by the Music page's Search button (#8701); the page itself (the default) shows the
    /// shelves with no search field. The Mac never opens it: its field is in the toolbar and results replace the shelves.
    var isSearchPage = false
    private var searchesHere: Bool {
        #if os(macOS)
        true
        #else
        isSearchPage
        #endif
    }
    /// The shelves, even after a search on the search page: coming back from it lands on music, not on its results.
    private var showsHome: Bool { searchesHere ? store.musicSearch.query.isEmpty && !isSearchPage : true }
    @Environment(Store.self) private var store
    @State private var query = ""
    @State private var albumOrder = MusicAlbumSearchOrder.relevance
    /// The query Return was pressed for: its direct hit plays once the search knows it. Typing
    /// something else clears it.
    @State private var autoPlayQuery: String?
    @State private var showsSettings = false
    /// The Import Playlist sheet (#7152), from the toolbar. Apple TV pushes the page.
    @State private var showsImport = false
    /// Whether the page is scrolled down far enough for the Back to Top button (#6937).
    @State private var scrolled = false
    private static let pageTop = "music.top"
    /// Several songs found at once (#4486): added to a playlist, queued or liked together. Not on Apple TV, whose
    /// results sit under the keyboard; a song's long press adds it there.
    @State private var picker = MusicSongPicker(.list)
    /// The searches this open profile ran, newest first, so the page can offer them again (#1362).
    @AppStorage("musicSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    /// The source whose charts and playlists the page shows, as Watch Now's source.
    @StoredSetting(MusicHomeSource.key) private var homeID = MusicHomeSource.standard.id
    /// The chosen source, or QQ Music's when it is gone; read again when sources are marked or extensions added.
    private var home: MusicHomeSource {
        _ = store.musicHomes.revision
        return MusicHomeSource.chosen(homeID)
    }
    #if DEBUG
    /// `-qaMusicOpen 1` opens the first album or playlist found, for screenshots.
    @State private var qaOpened: MusicCollection?
    @State private var qaImportPage: String?
    @State private var qaSearch = false
    /// `-qaMusicDownload <n>` downloads the first n songs found, once; `-qaMusicDownloads 1` opens
    /// Downloaded Songs.
    @State private var qaDownloaded = false
    @State private var qaDownloads = UserDefaults.standard.bool(forKey: "qaMusicDownloads")
    /// `-qaMusicPage liked|artists|playlists|playlist|artist:<name>|album:<artist>/<album>` opens that page, for screenshots.
    @State private var qaPage = UserDefaults.standard.string(forKey: "qaMusicPage")
    /// `-qaMusicOwnPage` (App/MusicOwnQA.swift) opens a server's or the local library's page.
    @State private var qaOwnPage = false
    /// `-qaMusicHomePicker 1` opens the Music page's source picker; `-qaMusicHomeSource <id>` opens that source's page.
    @State private var qaHomePicker = UserDefaults.standard.bool(forKey: "qaMusicHomePicker")
    @State private var qaHomeSource = UserDefaults.standard.string(forKey: "qaMusicHomeSource").flatMap(MusicHomeSource.init(id:))
    #endif

    private var history: [String] { SearchHistory.decode(historyData) }

    /// Notes a search the viewer asked for, newest first, once each, twenty deep: as on the video side.
    private func remember(_ text: String) {
        // A music search is music's, not video's (#10870): covering video alone keeps it.
        guard Incognito.remembers(.music) else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: history))
    }

    /// The searches this profile ran, one tap each: a song found yesterday is found again without
    /// typing it (#1362). Shown while the field is empty: on the search page, and on the Mac above the shelves.
    @ViewBuilder private var recentSearches: some View {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, store.musicSearch.query.isEmpty {
            RecentSearches(history: history, clear: { historyData = Data() },
                           remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: history)) }) { item in
                query = item
                remember(item)
                store.musicSearch.search(item, kind: Self.searchKind, immediately: true)
            }
        }
    }

    /// Past searches matching what is typed, as a chip row in the page above the results
    /// (#10563): not the system suggestion list, which would cover the results music search
    /// shows while typing (#10771). Picking a chip fills the field; on iPhone, iPad and the
    /// Mac that searches as typing does, and on Apple TV the Search button above the results
    /// still starts it, as with a typed query. At most six chips, from this profile's own
    /// history only — no music service here has been shown to answer with suggestions.
    @ViewBuilder private var historyMatches: some View {
        let matches = SearchHistory.matching(query, in: history)
        if !matches.isEmpty {
            // The clock on each chip says what they are: no heading over a row that comes and goes with the typing.
            ChipRow {
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(matches, id: \.self) { item in
                            Chip(title: item, symbol: "clock.arrow.circlepath") { query = item }
                        }
                    }
                }.padding(.vertical, 4)
            }
            .tvFocusSection()
            .padding(.bottom, 8)
            .transition(.opacity)
        }
    }

    var body: some View {
        let search = store.musicSearch
        ScrollViewReader { proxy in
        MusicPageLayout(applies: !isSearchPage, source: home, settings: { showsSettings = true }) {
        ScrollView {
            // A plain VStack: the rows below are the lazy part. A LazyVStack around them only guessed the
            // height of the blocks it had not drawn yet, and the guess changed under the scrolled offset as
            // they came into view, so scrolling back up lost the place and the page jumped (#7483). The
            // Sources page's stack is plain for the same reason (#3747).
            VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                Color.clear.frame(height: 0).id(Self.pageTop)
                #if os(tvOS)
                let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if isSearchPage, !typed.isEmpty, typed != search.query {
                    SearchQueryButton(query: typed) { remember(typed); search.search(typed, immediately: true) }
                        .padding(.bottom, 12)
                } else if typed.isEmpty || !isSearchPage {
                    MusicNowPlayingButton()
                }
                #endif
                // A playlist link pasted or typed into the search field (on Apple TV, often from an iPhone's
                // keyboard) offers to import it.
                if searchesHere {
                    MusicImportSuggestion(text: query).padding(.bottom, 12)
                    recentSearches
                    historyMatches
                    #if !os(macOS)
                    if !search.query.isEmpty { kinds(search) }
                    #endif
                    if !search.query.isEmpty { filters(search) }
                }
                // The shelves fade into the results and back, where a search takes their place (the Mac).
                Group { content(search) }.animation(.easeInOut(duration: 0.2), value: showsHome)
            }
            // The results slide as the matching past searches come and go, instead of jumping.
            .animation(ContinuousMotion.rows, value: SearchHistory.matching(query, in: history).isEmpty)
            .glassRowInsets()
            .pageContainer()
        }
        .scrolledDown(past: 120, into: $scrolled)
        .screenBackdrop()
        }
        .modifier(MusicSearchField(query: $query, isSearchPage: isSearchPage))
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
        .navigationDestination(isPresented: $qaSearch) { MusicView(isSearchPage: true) }
        .navigationDestination(isPresented: $qaHomePicker) { MusicHomeSourcePicker() }
        .navigationDestination(item: $qaHomeSource) { MusicSourcePage(source: $0) }
        .navigationDestination(isPresented: $qaOwnPage) {
            #if os(macOS)
            MusicOwnQA.destination().musicBar()
            #else
            MusicOwnQA.destination()
            #endif
        }
        .task {
            await MusicOwnQA.setUp()
            if MusicOwnQA.page != nil { qaOwnPage = true }
        }
        #endif
        #if DEBUG
        .navigationDestination(item: $qaPage) { page in
            Group {
                switch page {
                case "artists": MusicLikedArtistsView()
                case "playlists": MusicPlaylistsView()
                case "playlist": MusicPlaylistView(id: store.playlists.playlists.last?.id ?? "")
                // `artist:<name>` an artist's page; `album:<artist>/<album>` an album's, found as Go to Album finds it.
                case let page where page.hasPrefix("artist:"): MusicArtistView(name: String(page.dropFirst(7)))
                case let page where page.hasPrefix("album:"):
                    let parts = page.dropFirst(6).split(separator: "/", maxSplits: 1).map(String.init)
                    MusicTrackAlbumView(track: MusicTrack(platform: .qq, songID: "qa", title: parts.last ?? "", artists: [parts.first ?? ""], album: parts.last))
                default: MusicLikedView()
                }
            }
            #if os(macOS)
            .musicBar()
            #endif
        }
        // `-qaMusicDemoList <n>` opens a long list of demo songs (App/MusicQADemo.swift).
        .onAppear { if let list = MusicQADemo.list, qaOpened == nil { qaOpened = list } }
        // `-qaMusicOpenShelf <shelf id prefix>` opens the first list on that Music page shelf (`spider:` for a source
        // marked music, `ext:` for an extension) once the shelves are in.
        .onChange(of: store.musicHomes.model(home).sections.map(\.id)) { _, ids in
            guard qaOpened == nil, let prefix = UserDefaults.standard.string(forKey: "qaMusicOpenShelf"),
                  let shelf = store.musicHomes.model(home).sections.first(where: { $0.id.hasPrefix(prefix) }) else { return }
            qaOpened = shelf.collections.first
        }
        // `-qaImportDemo <state>` or `-qaImportText <text>` opens Import Playlist; `-qaImportDemo playlists` My Playlists.
        .onAppear {
            let demo = UserDefaults.standard.string(forKey: "qaImportDemo")
            if demo != nil || UserDefaults.standard.string(forKey: "qaImportText") != nil, qaImportPage == nil { qaImportPage = demo == "playlists" ? "playlists" : "import" }
        }
        .navigationDestination(item: $qaImportPage) { page in
            if page == "playlists" { MusicPlaylistsView() } else { MusicPlaylistImportView() }
        }
        .navigationDestination(item: $qaOpened) {
            #if os(macOS)
            MusicCollectionView(collection: $0).musicBar()
            #else
            MusicCollectionView(collection: $0)
            #endif
        }
        #endif
        .musicPickerBar(picker, tracks: search.results)
        .onChange(of: search.query) { picker.end() }
        .onChange(of: search.kind) { picker.end() }
        .musicPlayerInset()
        // What a lock in the Player Style menu means, once a locked style is picked there (#5373).
        .modifier(MusicSkinRefusalToast(picks: true))
        #if !os(tvOS)
        // A floating Back to Top button on the search results once scrolled down, as a source's video list has
        // (#3156, #6937): a long song list is then one tap from the search field again. Not on tvOS, where a button
        // appearing in the corner would take the remote's focus while scrolling.
        .overlay(alignment: .bottomTrailing) {
            if scrolled, !showsHome {
                Button { withAnimation(.smooth) { proxy.scrollTo(Self.pageTop, anchor: .top) } } label: {
                    Image(systemName: "arrow.up").font(.headline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(16)
                .accessibilityLabel(L10n.text("Back to Top"))
                .accessibilityIdentifier("music.search.backToTop")
                .transition(.opacity)
            }
        }
        #endif
        }
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        // The shelves load the first time the page shows with nothing searched, not at launch.
        .task(id: "\(search.query.isEmpty)|\(home.id)|\(store.musicHomes.revision)") {
            if showsHome { await store.musicHomes.model(home).load() }
        }
        .tabTitle(L10n.text(isSearchPage ? "Search" : "Music"))
        #if os(macOS)
        // The sidebar already names the page; a title over the shelves only covers the artwork (owner, 12-20).
        .toolbar(removing: .title)
        #endif
        #if !os(tvOS)
        .toolbar {
            // Player Style is a row of Music Settings, not a button here too: one way in (#5218).
            // primaryAction, as Discover's: the Assistant's sparkles (AssistantEntry) then come first.
            ToolbarItemGroup(placement: .primaryAction) {
                #if os(macOS)
                Button { showsImport = true } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel(MusicPlaylistImportView.title)
                    .help(MusicPlaylistImportView.title)
                #else
                // Search in the capsule's middle (#8701); Import Playlist keeps its entry on the My Playlists page.
                if !isSearchPage {
                    RouteLink { MusicView(isSearchPage: true) } label: { Label(L10n.text("Search"), systemImage: "magnifyingglass") }
                        .accessibilityLabel(L10n.text("Search"))
                        .accessibilityIdentifier("music.search")
                }
                #endif
                if !isSearchPage {
                    #if os(iOS)
                    if LayoutBoard.draws(.music) || PlayerLayoutLibrary.shared.standardPages.contains(.music) {
                        Menu {
                            StandardLayoutButton(page: .music)
                            Button(L10n.text("Music Settings"), menuIcon: "slider.horizontal.3") { showsSettings = true }
                        } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                            .accessibilityLabel(L10n.text("More"))
                    } else { settingsButton }
                    #else
                    settingsButton
                    #endif
                }
            }
        }
        #endif
        #if os(tvOS)
        .fullScreenCover(isPresented: $showsSettings) { MusicSettingsView() }
        #else
        .sheet(isPresented: $showsSettings) { MusicSettingsView() }
        #endif
        #if !os(tvOS)
        .musicImportSheet(isPresented: $showsImport)
        #endif
        .task {
            if searchesHere, query.isEmpty, !search.query.isEmpty { query = search.query }
            if let kind = Self.searchKind, search.kind != kind { search.search(search.query, kind: kind) }
            #if DEBUG
            // `-qaMusicDecade 2000 -qaMusicGenre pop -qaMusicLanguage mandarin` turns search filters on first.
            let qaFilter = MusicSearchFilter(
                decade: UserDefaults.standard.string(forKey: "qaMusicDecade").flatMap { Int($0) }.flatMap(MusicDecade.init(rawValue:)),
                genre: UserDefaults.standard.string(forKey: "qaMusicGenre").flatMap(MusicGenre.init(rawValue:)),
                language: UserDefaults.standard.string(forKey: "qaMusicLanguage").flatMap(MusicLanguage.init(rawValue:)))
            if !qaFilter.isEmpty { search.setFilter(qaFilter) }
            // `-qaSection music -qaQuery <text> [-qaMusicKind albums] [-qaMusicPlay 1]` searches, and plays the direct hit.
            if !searchesHere, !qaSearch, UserDefaults.standard.string(forKey: "qaQuery") != nil { qaSearch = true }
            if searchesHere, query.isEmpty, let text = UserDefaults.standard.string(forKey: "qaQuery") {
                if UserDefaults.standard.bool(forKey: "qaMusicPlay") { autoPlayQuery = text }
                query = text
                search.search(text, kind: UserDefaults.standard.string(forKey: "qaMusicKind").flatMap(MusicSearchKind.init(rawValue:)), immediately: true)
            }
            // `-qaMusicSettings 1` opens Music Settings, once the page is on screen: at launch the sheet was dropped.
            if UserDefaults.standard.bool(forKey: "qaMusicSettings") {
                try? await Task.sleep(for: .seconds(1.5))
                showsSettings = true
            }
            #endif
        }
    }

    #if !os(tvOS)
    private var settingsButton: some View {
        Button { showsSettings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel(L10n.text("Music Settings"))
    }
    #endif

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
            ChipRow { HStack(spacing: 8) { MusicFilterMenus(search: search, albumOrder: $albumOrder) }.padding(.vertical, 4) }
                .padding(.bottom, 8)
                .tvFocusSection()
        }
    }

    @ViewBuilder private func content(_ search: MusicSearchModel) -> some View {
        if showsHome {
            MusicHome(source: home, chosenID: $homeID) { showsSettings = true }
        } else if search.query.isEmpty {
            EmptyView()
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
                StatusNotice(text: failureNotice(platform, search.failures[platform]))
                    .padding(.bottom, 10)
            }
            if search.kind == .top {
                #if os(macOS) || os(tvOS)
                MusicTopResults(search: search) { playResults(from: $0) }
                #endif
            } else if search.kind == .songs || search.kind == .artists {
                #if !os(tvOS)
                if !picker.active, !search.results.isEmpty {
                    HStack {
                        Spacer()
                        Button(L10n.text("Select")) { withAnimation(.smooth(duration: 0.2)) { picker.begin() } }
                            .buttonStyle(.borderless).font(.subheadline.weight(.medium))
                            .accessibilityIdentifier("music.select")
                    }
                }
                #endif
                // The results keep a lazy stack of their own: there can be five hundred of them
                // (MusicCollections.trackLimit), and the page's own stack is plain now.
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    ForEach(search.results) { track in
                        MusicTrackRow(track: track, picker: picker, pickable: search.results) { playResults(from: track) }
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                    let collections = search.kind == .albums ? albumOrder.sorted(search.collections) : search.collections
                    ForEach(collections) { collection in MusicCollectionRow(collection: collection) }
                }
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

    /// Why one catalog is missing from the results, as far as its error says: a refusal, a
    /// timeout and no connection used to read as the same "didn't answer".
    private func failureNotice(_ platform: MusicPlatform, _ error: MusicProviderError?) -> String {
        switch error {
        case .timeout: L10n.text("%@ took too long to answer, so these results are from the other catalogs.", platform.name)
        case .network: L10n.text("Couldn't reach %@, so these results are from the other catalogs.", platform.name)
        default: L10n.text("%@ turned the search away, so these results are from the other catalogs.", platform.name)
        }
    }

    private func failureDetails(_ search: MusicSearchModel) -> String {
        search.failures.map { "\($0.key.name): \($0.value.localizedDescription) (\($0.value.detail))" }.sorted().joined(separator: "\n")
    }
}

/// Year, genre, language and platform menus after the kind chips (#649), as many as the kind's results can be narrowed by.
/// A menu names its choice once one is made; the cross clears the filters, leaving the album order alone.
struct MusicFilterMenus: View {
    let search: MusicSearchModel
    @Binding var albumOrder: MusicAlbumSearchOrder

    var body: some View {
        let filter = search.filter
        if search.kind == .albums { Self.albumOrderMenu($albumOrder) }
        ForEach(MusicSearchFilter.facets(for: search.kind), id: \.self) { facet in
            switch facet {
            case .decade: menu("decade", L10n.text("Year"), filter.decade, MusicDecade.allCases, \.name) { $0.decade = $1 }
            case .genre: menu("genre", L10n.text("Genre"), filter.genre, MusicGenre.allCases, \.name) { $0.genre = $1 }
            case .language: menu("language", L10n.text("Language"), filter.language, MusicLanguage.allCases, \.name) { $0.language = $1 }
            case .platform:
                // Only the platforms that answered, and the one chosen, so that a search it has nothing for can leave it.
                let offered = MusicPlatform.allCases.filter { search.platforms.contains($0) || $0 == filter.platform }
                if offered.count > 1 || filter.platform != nil {
                    menu("platform", L10n.text("Music Platforms"), filter.platform, offered, \.name) { $0.platform = $1 }
                }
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

    static func albumOrderMenu(_ selection: Binding<MusicAlbumSearchOrder>) -> some View {
        let current = selection.wrappedValue
        return chip(current == .relevance ? L10n.text("Sort By") : current.name, active: current != .relevance) {
            ForEach(MusicAlbumSearchOrder.allCases, id: \.self) { order in
                Button { selection.wrappedValue = order } label: { checked(order.name, order == current) }
            }
        }
        .accessibilityIdentifier("music.albums.order")
    }

    private func menu<Value: Hashable>(_ id: String, _ title: String, _ current: Value?, _ values: [Value], _ name: @escaping (Value) -> String,
                                       set: @escaping (inout MusicSearchFilter, Value?) -> Void) -> some View {
        let choose = { (value: Value?) in var next = search.filter; set(&next, value); search.setFilter(next) }
        return Self.chip(current.map(name) ?? title, active: current != nil) {
            Button { choose(nil) } label: { Self.checked(L10n.text("Any"), current == nil) }
            ForEach(values, id: \.self) { value in Button { choose(value) } label: { Self.checked(name(value), current == value) } }
        }
        .accessibilityIdentifier("music.filter." + id)
    }

    private static func chip<Choices: View>(_ title: String, active: Bool, @ViewBuilder choices: () -> Choices) -> some View {
        Menu(content: choices) {
            #if os(tvOS)
            Text(title)
            #else
            FilterChipLabel(title: title, open: active)
            #endif
        }
        #if os(tvOS)
        .menuStyle(.button).buttonStyle(DiscoverTVChipStyle(active: active))
        #else
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        #endif
    }

    @ViewBuilder private static func checked(_ text: String, _ on: Bool) -> some View {
        if on { Label(text, menuIcon: "checkmark") } else { Text(text) }
    }
}

enum MusicLayout {
    #if os(tvOS)
    static let rowSpacing: CGFloat = 8, art: CGFloat = 76, gap: CGFloat = 22, header: CGFloat = 260, pickMark: CGFloat = 34
    #else
    static let rowSpacing: CGFloat = 2, art: CGFloat = 48, gap: CGFloat = 14, header: CGFloat = 150, pickMark: CGFloat = 22
    #endif
}

/// The Music page with nothing searched: continue listening, shelves to browse, and what played recently.
private struct MusicHome: View {
    @Environment(Store.self) private var store
    /// The Continue Playing card on screen (`lingers`).
    @State private var continuing: MusicResumePoint??
    #if !os(tvOS)
    @StoredSetting(MusicHomeSection.orderKey) private var sectionOrder = ""
    @StoredSetting(MusicLibraryOrder.key) private var libraryOrder = ""
    @StoredSetting(MusicHomeSection.hiddenKey) private var hiddenSections = ""
    @StoredSetting(MusicHomeSource.extraKey) private var extraSourceIDs = ""
    #endif
    let source: MusicHomeSource
    @Binding var chosenID: String
    let openSettings: () -> Void

    #if os(tvOS)
    @FocusState private var homeFocus: HomeFocus?
    private enum HomeFocus { case song, book, library }

    private var initialFocus: HomeFocus? {
        // Now Playing already comes first, above the shelves.
        guard store.music.track == nil else { return nil }
        if store.music.library.musicResumePoint?.queue.current != nil { return .song }
        if listeningPoint?.queue.current != nil { return .book }
        return .library
    }
    #endif

    var body: some View {
        #if os(tvOS)
        shelves.defaultFocus($homeFocus, initialFocus, priority: .userInitiated)
        #else
        shelves
        #endif
    }

    /// Where a book stopped. A subscribed podcast's episode continues on the Podcasts page instead, unless that is hidden (#11312).
    private var listeningPoint: MusicResumePoint? {
        guard let point = store.music.library.listeningResumePoint else { return nil }
        if let episode = point.queue.current?.source, episode.podcastKey != nil,
           store.podcasts.isSubscribed(episode.context.origin), !store.hiddenSections.contains(.podcasts) { return nil }
        return point
    }

    @ViewBuilder private var shelves: some View {
        let library = store.music.library
        let browse = store.musicHomes.model(source)
        let resumable = store.music.track == nil ? library.musicResumePoint : nil
        let listening = store.music.track == nil ? listeningPoint : nil
        let downloads = !MusicDownloadLibrary.shared.items.isEmpty
        let own = MusicOwnModel.shared
        let empty = library.history.isEmpty && resumable == nil && listening == nil && !downloads && browse.sections.isEmpty && !browse.loading && !browse.incomplete
            && store.playlists.playlists.isEmpty
            && store.favorites.musicTracks.isEmpty && store.favorites.musicCollections.isEmpty && store.favorites.musicArtists.isEmpty
            && own.servers.isEmpty && !own.showsLocal
        #if os(tvOS)
        // Apple TV has no toolbar: the page's entries sit in a row over the shelves — Search (its own
        // page, so the keyboard only opens there, #8701), Music Settings (where music sources are
        // added, #1024) and Import Playlist. Shown even when the shelves are empty, so Search is
        // reachable on a fresh install too.
        HStack(spacing: 24) {
            RouteLink { MusicView(isSearchPage: true) } label: { Label(L10n.text("Search"), systemImage: "magnifyingglass") }
                .glassPill()
                .accessibilityIdentifier("music.search")
            // The empty page below has its own Music Settings button (#1024).
            if !empty {
                Button(action: openSettings) { Label(L10n.text("Music Settings"), systemImage: "slider.horizontal.3") }
                    .glassPill()
                    .accessibilityIdentifier("music.settings")
                if MusicPlayerSkin.offered.count > 1 { MusicPlayerStyleButton().menuStyle(.button).glassPill() }
            }
            RouteLink { MusicPlaylistImportView() } label: { Label(MusicPlaylistImportView.title, systemImage: "square.and.arrow.down") }
                .glassPill()
                .accessibilityIdentifier("music.import")
        }
        .focusSection()
        .padding(.bottom, 20)
        #endif
        #if os(iOS)
        let shown = MusicHomeSection.shown(order: sectionOrder, hidden: hiddenSections)
        LayoutSections(page: .music, sections: ["continue"] + shown.map(\.rawValue) + ["foot"], part: { name, _ in
            switch name {
            case "continue": AnyView(continueCards(resumable, listening))
            case "foot": AnyView(foot(empty))
            default: MusicHomeSection(rawValue: name).map { AnyView(sectionView($0, browse, resumable, library)) }
            }
        }) {
            continueCards(resumable, listening)
            ForEach(shown) { sectionView($0, browse, resumable, library) }
            foot(empty)
        }
        #else
        continueCards(resumable, listening)
        #if os(tvOS)
        // The iPhone's My Library places (#7951) as one row of tiles: liked songs, albums and artists, playlists (always:
        // the way to make the first one, #7711), podcasts (#7406), music videos, cached songs, servers and the folder.
        MusicLibraryShelf(items: MusicLibraryItem.current(store)).padding(.bottom, 20)
            .focused($homeFocus, equals: .library)
        // The newest MVs a music source lists, and nothing when none does.
        MusicVideoShelf().padding(.bottom, 20)
        // What the most people on Yingxia played this week (#7893), whatever source the shelves below come from.
        MusicHotShelves()
        sourceShelves(browse, resumable)
        recentlyPlayed(library)
        #else
        // In the viewer's own order, less the ones switched off (#9128).
        ForEach(MusicHomeSection.shown(order: sectionOrder, hidden: hiddenSections)) { sectionView($0, browse, resumable, library) }
        #endif
        foot(empty)
        #endif
    }

    @ViewBuilder private func continueCards(_ resumable: MusicResumePoint?, _ listening: MusicResumePoint?) -> some View {
        // Its space closes as it goes, and its cover travels into the player's bar (`MusicCoverFlight`).
        if let point = continuing ?? resumable, let track = point.queue.current {
            MusicContinueCard(point: point, track: track).padding(.bottom, 20).transition(ContinuousMotion.panelTransition)
                #if os(tvOS)
                .focused($homeFocus, equals: .song)
                #endif
        }
        // Where a book stopped, its own card under the songs' (#10353): playing music no longer buries it.
        if let point = listening, let track = point.queue.current {
            MusicContinueCard(point: point, track: track, listening: true).padding(.bottom, 20).transition(ContinuousMotion.panelTransition)
                #if os(tvOS)
                .focused($homeFocus, equals: .book)
                #endif
        }
    }
    #if !os(tvOS)
    @ViewBuilder private func sectionView(_ section: MusicHomeSection, _ browse: MusicBrowseModel, _ resumable: MusicResumePoint?, _ library: MusicLibrary) -> some View {
        switch section {
        case .library:
            // The library rows fold into one heading over a line of chips (#7951), so the page opens on music rather than
            // a stack of rows. Podcasts and Music Videos sit inside, beside the playlists.
            MusicLibraryGroup(items: MusicLibraryItem.current(store, order: libraryOrder), startsOpen: store.playlists.playlists.isEmpty)
        case .popular:
            // What the most people on Yingxia played this week (#7893), whatever source the other shelves come from.
            MusicHotShelves()
        case .videos:
            // The newest MVs a music source lists (#7952), with the shelves; Music Videos itself is in My Library.
            MusicVideoShelf().padding(.bottom, MusicBrowseMetrics.sectionSpacing)
        case .source:
            sourceShelves(browse, resumable)
        case .recent:
            recentlyPlayed(library)
        }
    }
    #endif

    @ViewBuilder private func foot(_ empty: Bool) -> some View {
        if empty {
            EmptyPage(symbol: "music.note", title: L10n.text("Search for a Song"),
                      message: L10n.text("Type a song's name, or its name and the artist. Yingxia finds the recording and plays it from the best channel available, lossless first."),
                      action: L10n.text("Music Settings"), actionSymbol: "slider.horizontal.3", perform: openSettings)
                .frame(minHeight: 420)
        }
    }

    @ViewBuilder private func sourceShelves(_ browse: MusicBrowseModel, _ resumable: MusicResumePoint?) -> some View {
        #if os(tvOS)
        MusicHomeSourceBar(source: source, model: browse)
            .lingers(resumable, in: $continuing)
            .padding(.bottom, 24)
        #else
        MusicHomeSourceCapsules(chosenID: $chosenID, extraIDs: $extraSourceIDs, source: source, model: browse)
            .lingers(resumable, in: $continuing)
            .onAppear { MusicCoverFlight.shared.showsHome = true }
            .onDisappear { MusicCoverFlight.shared.showsHome = false }
            .padding(.top, 4).padding(.bottom, 14)
        #endif
        if !browse.sections.isEmpty {
            #if os(tvOS)
            MusicBrowseShelves(sections: browse.sections).padding(.bottom, 28)
            #else
            MusicBrowseShelves(sections: browse.sections, hides: true).padding(.bottom, 28)
            #endif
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
    }

    @ViewBuilder private func recentlyPlayed(_ library: MusicLibrary) -> some View {
        if !library.history.isEmpty {
            // One stack, so clearing removes a single lazy item instead of the header, twenty rows and See All at
            // once, which could leave overlapping rows behind. Identity transition: no fade left over the shelves
            // moving up.
            VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                HStack {
                    SectionHeader(title: L10n.text("Recently Played"))
                    Spacer()
                    Button(L10n.text("Clear")) {
                        withAnimation(.snappy(duration: 0.25)) { library.clearHistory() }
                    }
                    .controlButton()
                }
                .padding(.bottom, 8)
                .tvFocusSection()
                ForEach(library.history.prefix(20)) { entry in
                    // One entry can go on its own, from its menu, besides Clear for all of them (#1742).
                    if let collection = entry.collection {
                        MusicCollectionRow(collection: collection) { library.remove(entry) }
                    } else if let track = entry.track {
                        MusicTrackRow(track: track, removeFromHistory: { library.remove(entry) }) { store.music.play(library.recentQueue(from: track)) }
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
            }
            // A row taken out, or a song moving to the top as it starts, and the others make room.
            .animation(ContinuousMotion.rows, value: library.history.prefix(20).map(\.id))
            .transition(.identity)
        }
    }
}

private struct MusicContinueCard: View {
    @Environment(Store.self) private var store
    let point: MusicResumePoint
    let track: MusicTrack
    /// A listening queue's card (#10353), beside the songs' Continue Playing.
    var listening = false
    /// A station is live: neither a book nor stopped anywhere (#11107).
    private var radio: Bool { track.source?.isRadio == true }

    var body: some View {
        Button {
            #if !os(tvOS)
            // Only the songs' card is the cover flight's card place; two cards cannot share it.
            if !listening { MusicCoverFlight.shared.depart(.card, to: .bar, artwork: track.artwork) }
            #endif
            store.music.resume(point)
        } label: {
            HStack(spacing: MusicLayout.gap) {
                if listening {
                    MusicArtwork(url: track.artwork, size: MusicLayout.art * 1.4)
                } else {
                    MusicArtwork(url: track.artwork, size: MusicLayout.art * 1.4).musicCoverPlace(.card)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text(listening && !radio ? "Continue Listening" : "Continue Playing")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                    Text(track.displayTitle).font(.headline).lineLimit(1)
                    Text([track.displayArtistLine, point.queue.source, radio ? nil : L10n.text("Stopped at %@", MusicTime.text(point.position))]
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
        // Each card can be taken off the page on its own (#10600): the song's card only forgets the song, and the
        // listening card only forgets where a book or episode stopped.
        .contextMenu {
            Button(L10n.text("Remove"), menuIcon: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.25)) {
                    if listening {
                        store.music.library.removeListeningResumePoint()
                    } else {
                        store.music.library.removeMusicResumePoint()
                    }
                }
            }
        }
    }
}

struct MusicTrackRow: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let track: MusicTrack
    /// Its place in an album or playlist, shown instead of the cover.
    var number: Int?
    /// A chart's place, with the cover beside it: every song is another album's, unlike an album's own list (#11559).
    var artworkBesideNumber = false
    /// The heart at the row's end, which likes the song in one tap (#3182, #5108); on Apple TV a mark on a liked song, as
    /// the remote likes from the row's menu. Off when the list draws its own heart beside the row.
    var showsFavoriteMark = true
    /// The list's edit mode (#2022): while it is on, a tap picks the song instead of playing it.
    var picker: MusicSongPicker?
    /// The list's songs, for what a picked row's long press does to all the picked ones on Apple TV.
    var pickable: [MusicTrack] = []
    /// In Recently Played: takes this song out of it, from the row's menu.
    var removeFromHistory: (() -> Void)?
    /// On a playlist's page: takes this song out of the playlist, from the row's menu.
    var removeFromPlaylist: (() -> Void)?
    /// On an artist's page (#7269): that artist, left out of the line under a song only they sing, which then names
    /// just its album, as every row would otherwise start with the page's own name.
    var pageArtist: String?
    let action: () -> Void

    var body: some View {
        let picking = picker?.active == true
        #if os(tvOS)
        row(picking: picking)
        #else
        HStack(spacing: 4) {
            row(picking: picking)
            if showsFavoriteMark, !picking { MusicRowHeart(track: track) }
        }
        #endif
    }

    private func row(picking: Bool) -> some View {
        let current = store.music.track?.id == track.id
        let playButton = Button {
            if picking, let picker { picker.toggle(track) } else { action() }
        } label: {
            label(picking: picking, current: current)
        }
        .glassRow()
        .accessibilityLabel(Text([track.title, track.artistLine].joined(separator: ", ")))
        .accessibilityAddTraits(picking && picker?.contains(track) == true ? .isSelected : [])
        #if os(tvOS)
        return playButton
        // On Apple TV, a long press. In edit mode it acts on every picked song there; elsewhere edit mode has the bar.
        .contextMenu {
            menuContent(picking: picking)
        }
        #elseif os(iOS)
        return ZStack(alignment: .leading) {
            playButton
            if !picking, number == nil || artworkBesideNumber, let openRoute, MusicAlbumLookup.hasAlbumID(track),
               albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
                MusicAlbumCoverButton(track: track, size: MusicLayout.art, openRoute: openRoute)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .offset(x: artworkBesideNumber ? MusicLayout.art * 0.6 + MusicLayout.gap : 0)
            }
        }
        // The row itself has no background on iOS, so the system's own preview let the rows under it show through
        // and their titles overlapped the lifted row's (#6203); the preview draws the same row on an opaque surface.
        .contextMenu {
            menuContent(picking: picking)
        } preview: {
            // The preview is drawn in a host of its own that inherits none of the page's environment: the playing
            // song's bars (MusicActivityMark) read the Store there, and a long press on that row stopped the app (#6792).
            label(picking: picking, current: current)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .background { Surface() }
                .environment(store)
        }
        #else
        return ZStack(alignment: .leading) {
            playButton
            if !picking, number == nil || artworkBesideNumber, let openRoute, MusicAlbumLookup.hasAlbumID(track),
               albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
                MusicAlbumCoverButton(track: track, size: MusicLayout.art, openRoute: openRoute)
                    .frame(width: MusicLayout.art, height: MusicLayout.art)
                    .offset(x: artworkBesideNumber ? MusicLayout.art * 0.6 + MusicLayout.gap : 0)
            }
        }
        .contextMenu {
            menuContent(picking: picking)
        }
        #endif
    }

    @ViewBuilder private func menuContent(picking: Bool) -> some View {
        if picking {
            #if os(tvOS)
            if let picker { MusicPickerActions(picker: picker, tracks: pickable) }
            #endif
        } else {
            menu
        }
    }

    private func label(picking: Bool, current: Bool) -> some View {
        HStack(spacing: MusicLayout.gap) {
            if picking { MusicPickMark(on: picker?.contains(track) == true) }
            if let number {
                Text("\(number)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: MusicLayout.art * 0.6, alignment: .trailing)
                if artworkBesideNumber { MusicArtwork(url: track.artwork, size: MusicLayout.art) }
            } else {
                MusicArtwork(url: track.artwork, size: MusicLayout.art)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.displayTitle).font(.headline).lineLimit(1)
                    .foregroundStyle(current ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(.primary))
                #if os(tvOS)
                Text([soloOnPage ? nil : track.displayArtistLine, number == nil || artworkBesideNumber ? track.displayAlbum : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                #else
                // The line under a song is plain text in a list: taps meant for the song kept landing on the
                // artist or album link instead of playing it (#9269, #8661, #8114, #9112), even after the line
                // moved 3 pt lower and the separator gained dead ground. The whole row plays the song; Go to
                // Artist and Go to Album stay in the row's menu, and Now Playing's line still links.
                MusicBylineLinks(track: track, inList: true, separator: " · ", showsArtist: !soloOnPage, showsAlbum: number == nil || artworkBesideNumber, linked: false)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                #endif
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
            #if os(tvOS)
            if showsFavoriteMark, store.favorites.contains(.music(track)) {
                Image(systemName: "heart.fill")
                    .font(.system(size: DownloadState.size, weight: .semibold))
                    .foregroundStyle(Brand.rose)
                    .accessibilityHidden(true)
            }
            #endif
            if let duration = track.duration {
                ZStack(alignment: .trailing) {
                    Text(verbatim: "00:00").hidden()
                    Text(MusicTime.text(duration))
                }
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, number == nil || artworkBesideNumber ? 6 : 10)
        .contentShape(Rectangle())
    }

    /// The song is the page's artist's alone and names an album to show instead.
    private var soloOnPage: Bool {
        let artists = track.separateArtists
        guard let pageArtist, number == nil, track.displayAlbum?.isEmpty == false, artists.count == 1 else { return false }
        return MusicMatching.normalize(artists[0]) == MusicMatching.normalize(pageArtist)
    }

    @ViewBuilder private var menu: some View {
        FavoriteMenuButton(item: .music(track), name: track.title)
        Button { store.music.playNext([track]) } label: { Label(L10n.text("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { store.music.addToUpNext([track]) } label: { Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward") }
        MusicPlaylistMenu(tracks: [track])
        MusicArtistMenu(track: track)
        MusicAlbumMenu(track: track)
        MusicVideoMenuItem(track: track)
        MusicSongFindMenuItems(track: track)
        Divider()
        MusicDownloadMenuItems(tracks: [track])
        if let removeFromHistory { MusicRemoveFromHistoryButton(action: removeFromHistory) }
        if let removeFromPlaylist {
            Divider()
            Button(role: .destructive, action: removeFromPlaylist) { Label(L10n.text("Remove from Playlist"), menuIcon: "minus.circle") }
        }
    }
}

#if !os(tvOS)
/// The heart at a song row's end (#3182, #5108): likes the song where it is listed, in charts, search results and every
/// list, without opening its menu. Quiet until liked, then rose.
struct MusicRowHeart: View {
    @Environment(Store.self) private var store
    @State private var celebrating = false
    let track: MusicTrack
    /// Whether a song not liked shows its outline; a Mac table shows it only under the pointer.
    var revealed = true
    #if os(macOS)
    var size: CGFloat = 13
    var side: CGFloat = 26
    #else
    var size: CGFloat = 17
    var side: CGFloat = 36
    #endif

    var body: some View {
        let on = store.favorites.contains(.music(track))
        Button {
            guard !celebrating else { return }
            store.favorites.toggle(.music(track))
            if !on { celebrating = true }
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(Brand.rose) : AnyShapeStyle(.tertiary))
                .contentTransition(.symbolEffect(.replace))
                .modifier(HeartCelebration(running: $celebrating, subject: track.id, on: on, heartSize: size))
                .opacity(on || revealed ? 1 : 0)
                .frame(width: side, height: MusicRowHeart.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L10n.text(on ? "Unlike" : "Like"))
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", track.title) : L10n.text("Add %@ to favorites", track.title))
        .accessibilityIdentifier("music.row.heart")
    }

    #if os(macOS)
    private static let height: CGFloat = 26
    #else
    private static let height: CGFloat = 44
    #endif
}
#endif

private struct MusicRemoveFromHistoryButton: View {
    let action: () -> Void
    var body: some View {
        Divider()
        Button(role: .destructive, action: action) { Label(L10n.text("Remove from Recently Played"), menuIcon: "minus.circle") }
    }
}

/// "Go to Artist" in a song's menu (#1755): the artist's songs on a page of their own, one item for each artist
/// when several sing it. Left out where no stack can take the page.
struct MusicArtistMenu: View {
    @Environment(\.openRoute) private var openRoute
    let track: MusicTrack

    var body: some View {
        // Each singer of a duet the catalog named as one ("古巨基&周慧敏") on their own (#7269).
        let artists = track.separateArtists
        if let openRoute, let first = artists.first {
            if artists.count == 1 {
                button(first, label: L10n.text("Go to Artist"), openRoute)
            } else {
                Menu {
                    ForEach(artists, id: \.self) { button($0, label: $0, openRoute) }
                } label: {
                    Label(L10n.text("Go to Artist"), menuIcon: "music.mic")
                }
            }
        }
    }

    private func button(_ artist: String, label: String, _ openRoute: RouteOpener) -> some View {
        let track = track
        return Button { openRoute(Route { Self.page(track, artist) }) } label: { Label(label, menuIcon: "music.mic") }
    }

    /// The artist's page; for a song of the listener's own server or folder, the artist there.
    @MainActor static func page(_ track: MusicTrack, _ artist: String) -> AnyView {
        MusicOwnArtistPage.view(for: track, artist: artist) ?? AnyView(MusicArtistView(name: artist))
    }
}

/// "Go to Album" in a song's menu (#3862), beside Go to Artist: the album's page, as an album found in search opens.
/// Left out for a song naming no album, and where no stack can take the page.
struct MusicAlbumMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let track: MusicTrack

    var body: some View {
        if let openRoute, MusicAlbumLookup.canLook(track), albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
            Button {
                // That album's page is already on screen under the player: close onto it
                // instead of pushing a second copy of it (#8675).
                if MusicCurrentPage.isCurrent(albumOf: track) { store.music.presentsPlayer = false }
                else { openRoute(Self.route(for: track)) }
            } label: { Label(L10n.text("Go to Album"), menuIcon: "square.stack") }
        }
    }

    static func route(for track: MusicTrack) -> Route {
        Route { AnyView(MusicTrackAlbumView(track: track)) }
    }
}

/// "Go to Playlist" in Now Playing's menu (#9627): the page of the playlist the queue plays, the listener's own or a
/// catalog's. Left out when the queue plays anything else, or its playlist was deleted since.
struct MusicQueuePlaylistMenu: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        if let openRoute, let target = Self.target(store) {
            Button {
                // The playlist's page is already on screen under the player (#8675).
                if MusicCurrentPage.isCurrent(playlistOrigin: store.music.queue?.playlistOrigin) { store.music.presentsPlayer = false }
                else { openRoute(target.route) }
            } label: { Label(L10n.text("Go to Playlist"), menuIcon: "music.note.list") }
                .accessibilityIdentifier("music.goToPlaylist")
        }
    }

    @MainActor static func target(_ store: Store) -> (title: String, route: Route)? {
        switch store.music.queue?.playlistOrigin {
        case .playlist(let id)?:
            guard let playlist = store.playlists.playlist(id) else { return nil }
            return (playlist.name, Route { AnyView(MusicPlaylistView(id: id)) })
        case .collection(let collection)?:
            return (ContentText.display(collection.title), Route { AnyView(MusicCollectionView(collection: collection)) })
        case nil:
            return nil
        }
    }
}

#if !os(tvOS)
struct MusicAlbumCoverButton: View {
    let track: MusicTrack
    let size: CGFloat
    let openRoute: RouteOpener

    var body: some View {
        Button {
            openRoute(MusicAlbumMenu.route(for: track))
        } label: {
            MusicArtwork(url: track.artwork, size: size).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .linkLift()
        .accessibilityLabel(Text(track.displayAlbum ?? L10n.text("Go to Album")))
        .accessibilityHint(L10n.text("Go to Album"))
    }
}
#endif

#if DEBUG
extension View {
    /// `-qaMusicScrollEnd 1` keeps a music page scrolled to its end as it fills, for screenshots of what's at the bottom.
    @ViewBuilder func qaScrollsToEnd() -> some View {
        if UserDefaults.standard.bool(forKey: "qaMusicScrollEnd") { defaultScrollAnchor(.bottom) } else { self }
    }
}
#endif

#if !os(tvOS)
/// A song's album and artist as ways to their pages (#7269). In Now Playing the title opens the album and the artist
/// their page; in a song list (`inList`) the artist and album the row names do, as Music's own tables do on the Mac.
/// Several singers, however the catalog joined their names, make a menu of each. No chevron or underline in Now
/// Playing, as in Music's: a press dims either (#7559), the pointer lifts it on iPad and turns to a hand on the Mac, where a
/// list's also underlines it. Plain text where there is nowhere to go: a chapter of a source, a song naming no album,
/// the album whose page this is, a list with no stack to push onto. Callers style it from outside.
struct MusicTrackLink<Face: View>: View {
    enum Target { case album, artist }
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.musicAlbumOnScreen) private var albumOnScreen
    let target: Target
    let track: MusicTrack?
    /// In a song list: the page goes onto the list's own stack; in Now Playing, onto the player's own stack on
    /// iOS (#7915), and over the section's on the Mac, whose player is an overlay with no stack.
    let inList: Bool
    @ViewBuilder let face: () -> Face
    @State private var hovering = false

    init(_ target: Target, track: MusicTrack?, inList: Bool = false, @ViewBuilder face: @escaping () -> Face) {
        self.target = target; self.track = track; self.inList = inList; self.face = face
    }

    var body: some View {
        let artists = track?.source == nil ? track?.separateArtists ?? [] : []
        #if os(iOS)
        // The stack this link sits in — a list's, or Now Playing's own (#7915), so Back returns to the player.
        // Only a page with no stack at all falls back to closing the player over the section underneath.
        let opener: RouteOpener? = inList ? openRoute : (openRoute ?? .underNowPlaying(store))
        #else
        let opener = inList ? openRoute : .underNowPlaying(store)
        #endif
        if let track, let opener, target == .album, MusicAlbumLookup.canLook(track),
           !inList || albumOnScreen.map(MusicMatching.normalize) != track.album.map(MusicMatching.normalize) {
            Button {
                if MusicCurrentPage.isCurrent(albumOf: track) { store.music.presentsPlayer = false }
                else { opener(MusicAlbumMenu.route(for: track)) }
            } label: { label }
                .buttonStyle(PressFade())
                .linkLift()
                .accessibilityHint(L10n.text("Go to Album"))
        } else if let track, let opener, target == .artist, let first = artists.first {
            if artists.count == 1 {
                Button { opener(Route { MusicArtistMenu.page(track, first) }) } label: { label }
                    .buttonStyle(PressFade())
                    .linkLift()
                    .accessibilityHint(L10n.text("Go to Artist"))
            } else {
                Menu {
                    ForEach(artists, id: \.self) { artist in
                        Button { opener(Route { MusicArtistMenu.page(track, artist) }) } label: { Label(artist, menuIcon: "music.mic") }
                    }
                } label: { label }
                    // In the order the song credits them, also when the menu opens above the line.
                    .menuOrder(.fixed)
                    .menuStyle(.button)
                    .buttonStyle(PressFade())
                    .menuIndicator(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
                    .linkLift()
                    .accessibilityHint(L10n.text("Go to Artist"))
            }
        } else {
            face()
        }
    }

    /// A list's link underlined under the Mac's pointer, as Music's tables underline theirs.
    private var label: some View {
        #if os(macOS)
        face().underline(inList && hovering).onHover { hovering = $0 }
        #else
        face()
        #endif
    }
}

/// "Artist — Album" as two links: the artist opens their page and the album its own, as the two halves of the line
/// under the title do in Music. Either is left out when empty or not asked for.
struct MusicBylineLinks: View {
    let track: MusicTrack?
    var inList = false
    var separator = " — "
    var showsArtist = true
    var showsAlbum = true
    /// Off: the same line as plain text, as while songs are being picked.
    var linked = true

    var body: some View {
        let artist = showsArtist ? track?.displayArtistLine ?? "" : ""
        let album = showsAlbum ? track?.displayAlbum ?? "" : ""
        HStack(spacing: 0) {
            if !artist.isEmpty {
                MusicTrackLink(.artist, track: linked ? track : nil, inList: inList) { Text(artist).lineLimit(1) }.layoutPriority(1)
            }
            // In a list the separator carries 2 pt of dead ground on each side (#8114): the artist and album
            // links stay where they read, with a wider miss between them. Now Playing's line is unchanged.
            if !artist.isEmpty, !album.isEmpty {
                Text(separator).lineLimit(1).fixedSize().padding(.horizontal, inList ? 2 : 0)
            }
            if !album.isEmpty {
                MusicTrackLink(.album, track: linked ? track : nil, inList: inList) { Text(album).lineLimit(1) }
            }
        }
    }
}

private extension View {
    /// The pointer's lift on iPad, a pointing hand on the Mac.
    @ViewBuilder func linkLift() -> some View {
        #if os(iOS)
        contentShape(.hoverEffect, .rect(cornerRadius: 6)).hoverEffect(.highlight)
        #else
        pointerStyle(.link)
        #endif
    }
}
#endif

extension RouteOpener {
    /// Go to Artist and Go to Album where the player has no stack of its own (#3862): the Mac's overlay, Apple TV,
    /// and an iOS page with no stack to push onto. The player closes, and the page is pushed onto the stack of the
    /// section underneath, as the assistant's pages are. On iOS Now Playing has its own stack (#7915) and the menu
    /// and links push there instead.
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

/// The album or playlist page on screen, for Go to Album and Go to Playlist from Now Playing (#8675): the
/// player is presented over that page, so `musicAlbumOnScreen` never reaches it, and entering the same
/// album or playlist pushed a second copy. The page registers itself as it appears and leaves as it goes;
/// before pushing, the target is compared by catalog and id, and a match only closes the player onto the
/// page already there. A song carrying no album id for that catalog never matches, and pushes as before.
@MainActor enum MusicCurrentPage {
    private(set) static var collection: MusicCollection?
    private(set) static var playlistID: String?

    static func show(_ collection: MusicCollection) { self.collection = collection; playlistID = nil }
    static func show(playlist id: String) { playlistID = id; collection = nil }
    static func hide(_ collection: MusicCollection) { if self.collection?.id == collection.id { self.collection = nil } }
    static func hide(playlist id: String) { if playlistID == id { playlistID = nil } }

    /// The track's album is the album page on screen: the same catalog, the same album id.
    static func isCurrent(albumOf track: MusicTrack) -> Bool {
        guard let collection, collection.kind == .album else { return false }
        return track.albumIDs?[collection.platform] == collection.collectionID
    }

    /// The queue's playlist is the playlist page on screen, the listener's own or a catalog's.
    static func isCurrent(playlistOrigin origin: MusicQueue.Origin?) -> Bool {
        switch origin {
        case .playlist(let id)?: playlistID == id
        case .collection(let target)?: collection?.id == target.id
        case nil: false
        }
    }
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
                    EmptyResults(symbol: "square.stack", title: L10n.text("Album Not Found"), message: track.displayAlbum, fills: true)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackdrop()
            .screenTitle(track.displayAlbum ?? "")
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
    @State private var celebrating = false
    let collection: MusicCollection
    /// Only the heart, for a row of round buttons, in a square this wide when given.
    var iconOnly = false
    var side: CGFloat?

    var body: some View {
        let on = store.favorites.contains(collection)
        Button {
            guard !celebrating else { return }
            store.favorites.toggle(collection)
            // A menu's row has no heart to spring.
            if !on, iconOnly { celebrating = true }
        } label: {
            let label = Label(L10n.text(on ? "Unlike" : "Like"), systemImage: on ? (iconOnly ? "heart.fill" : "heart.slash") : "heart")
            if iconOnly {
                label.labelStyle(.iconOnly)
                    .modifier(HeartCelebration(running: $celebrating, subject: collection.id, on: on, heartSize: 17))
                    .frame(width: side, height: side)
            } else { label }
        }
        .accessibilityLabel(on ? L10n.text("Remove %@ from favorites", collection.title) : L10n.text("Add %@ to favorites", collection.title))
    }
}

struct MusicCollectionRow: View {
    let collection: MusicCollection
    /// In Liked Albums & Playlists: moves it to the top, from the row's menu (#6938).
    var moveToTop: (() -> Void)?
    /// In Recently Played: takes this album or playlist out of it, from the row's menu. Last, so its callers can
    /// pass it as a trailing closure.
    var removeFromHistory: (() -> Void)?

    var body: some View {
        RouteLink {
            MusicCollectionView(collection: collection)
        } label: {
            HStack(spacing: MusicLayout.gap) {
                MusicArtwork(url: collection.artwork, size: MusicLayout.art, symbol: collection.kind == .album ? "square.stack" : "music.note.list")
                VStack(alignment: .leading, spacing: 3) {
                    Text(ContentText.display(collection.title)).font(.headline).lineLimit(1).foregroundStyle(.primary)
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
            if let moveToTop {
                Button(action: moveToTop) { Label(L10n.text("Move to Top"), menuIcon: "arrow.up.to.line") }
            }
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
                    Text(MusicCount.albumsAndPlaylists(count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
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
        let collections = store.favorites.orderedMusicCollections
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
                ForEach(collections) { collection in
                    // The one at the top has nowhere to move.
                    MusicCollectionRow(collection: collection,
                                       moveToTop: collection.id == collections.first?.id ? nil : { withAnimation(.smooth) { store.favorites.moveMusicCollectionToTop(collection) } })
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
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }
}

/// An artist's page (#1755, #7269): who they are, their best known songs, then their albums and their EPs and singles,
/// as Music lays an artist out. The songs are what searching the catalogs by the artist's name finds, the best known
/// first; every one of them is on All Songs. The albums are what an album search finds (`MusicDiscography`).
struct MusicArtistView: View {
    let name: String
    @Environment(Store.self) private var store
    #if DEBUG
    @Environment(\.openRoute) private var openRoute
    #endif
    /// Its own search, so the Music page keeps what was searched there. Made when the page first shows.
    @State private var search: MusicSearchModel?
    /// The artist in Apple Music's catalog: picture, notes, and which songs are their best known.
    @State private var apple: AppleMusicCatalog.Artist?
    @State private var releases: MusicDiscography?
    @State private var picker = MusicSongPicker(.list)

    /// The songs the page lists; All Songs has the rest.
    static let topCount = 20

    var body: some View {
        let tracks = AppleMusicCatalog.ranked(search?.results ?? [], top: apple?.topSongs ?? [])
        let top = Array(tracks.prefix(Self.topCount))
        ScrollView {
            #if os(iOS)
            if search?.failed == true, PlayerLayoutLibrary.shared.redraws(.artist) != nil { waiting(tracks).padding(.horizontal, Layout.gutter) }
            LayoutDetail(page: .artist, title: layoutTitle(tracks), items: PageData.rows(tracks, playing: store.music.track?.id), open: { store.music.play(MusicQueue(tracks: tracks, start: $0, source: name)) },
                         part: { layoutPart($0, size: $1, tracks: tracks) }) { blocks(tracks) }
            #else
            blocks(tracks)
            #endif
        }
        .screenBackdrop()
        .screenTitle(name)
        .musicPickerBar(picker, tracks: top)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task {
            guard search == nil else { return }
            let model = MusicSearchModel(catalogs: MusicSearchModel.defaultCatalogs() + [MusicExtensionCatalog(), MusicSpiderCatalog()], kind: .artists)
            search = model
            model.search(name, kind: .artists, immediately: true)
            apple = await AppleMusicCatalog.shared.artist(named: name)
            // A liked artist keeps the picture found here for Liked Artists.
            if let url = AppleMusicCatalog.artwork(apple?.artwork, side: 300) { store.favorites.setArtwork(url, forArtist: name) }
        }
        .task {
            if releases == nil { releases = await MusicArtistReleases.load(name, store: store) }
        }
        #if DEBUG
        // `-qaMusicAllSongs popular|latest` opens All Songs in that order once the songs are in.
        .onChange(of: search?.busy) { _, busy in
            guard busy == false, let search, let order = UserDefaults.standard.string(forKey: "qaMusicAllSongs").flatMap(MusicArtistSongOrder.init(rawValue:)),
                  let openRoute else { return }
            let name = name, top = apple?.topSongs ?? [], releases = releases
            openRoute(Route { AnyView(MusicArtistSongsView(name: name, search: search, top: top, releases: releases, order: order)) })
        }
        .qaScrollsToEnd()
        #endif
    }

    @ViewBuilder private func blocks(_ tracks: [MusicTrack]) -> some View {
        #if os(iOS)
        let top = Array(tracks.prefix(Self.topCount))
        LayoutSections(page: .artist, title: layoutTitle(tracks), part: { name, size in
            switch name {
            case "header": AnyView(header(tracks).padding(.bottom, 20))
            case "waiting": AnyView(waiting(tracks))
            case "songs": AnyView(LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                if !top.isEmpty { topSongsHeading(more: tracks.count > top.count) }
                songs(top, of: tracks)
            })
            case "albums": releases.map { AnyView(MusicDiscographyShelves(discography: $0)) }
            case "about": layoutPart("About", size: nil, tracks: tracks)
            default: layoutPart(name, size: size, tracks: tracks)
            }
        }) { lines(tracks) }
        .glassRowInsets()
        .pageContainer()
        #else
        lines(tracks).glassRowInsets().pageContainer()
        #endif
    }
    private func lines(_ tracks: [MusicTrack]) -> some View {
        let top = Array(tracks.prefix(Self.topCount))
        return LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
            #if os(tvOS)
            MusicNowPlayingButton()
            #endif
            #if os(tvOS)
            if picker.active { MusicPickerBar(picker: picker, tracks: top).padding(.bottom, 20) } else { header(tracks).padding(.bottom, 20) }
            #else
            header(tracks).padding(.bottom, 20)
            #endif
            waiting(tracks)
            if !top.isEmpty { topSongsHeading(more: tracks.count > top.count) }
            // A song plays the whole list on from it, as it did before All Songs took the rest.
            #if os(macOS)
            MusicSongTable(tracks: top, picker: picker) { store.music.play(MusicQueue(tracks: tracks, start: $0, source: name)) }
            #else
            songs(top, of: tracks)
            #endif
            if let releases { MusicDiscographyShelves(discography: releases) }
            if let apple, MusicAppleArtistAbout.shows(apple) { MusicAppleArtistAbout(artist: apple) }
        }
    }
    @ViewBuilder private func waiting(_ tracks: [MusicTrack]) -> some View {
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
    }
    #if !os(macOS)
    private func songs(_ top: [MusicTrack], of tracks: [MusicTrack]) -> some View {
        ForEach(Array(top.enumerated()), id: \.element.id) { index, track in
            MusicTrackRow(track: track, picker: picker, pickable: top, pageArtist: name) { store.music.play(MusicQueue(tracks: tracks, start: index, source: name)) }
        }
    }
    #endif
    #if os(iOS)
    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    private func layoutTitle(_ tracks: [MusicTrack]) -> PageData.Title {
        .init(name: name, kind: "artist", poster: AppleMusicCatalog.artwork(apple?.artwork, side: 900), count: tracks.isEmpty ? nil : tracks.count)
    }
    /// The page's blocks by the names a script has for them, without margins of their own.
    private func layoutPart(_ name: String, size: CGFloat?, tracks: [MusicTrack]) -> AnyView? {
        let top = Array(tracks.prefix(Self.topCount))
        switch name {
        case "Artwork": return AnyView(photo(size ?? MusicLayout.header))
        case "Heading": return AnyView(heading(tracks).frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": return AnyView(buttons(tracks))
        case "Songs":
            return AnyView(LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                if search?.failed != true { waiting(tracks) }
                if !top.isEmpty { topSongsHeading(more: tracks.count > top.count) }
                songs(top, of: tracks)
            })
        case "Albums", "Related": return releases.map { found in AnyView(VStack(alignment: .leading, spacing: 0) { MusicDiscographyShelves(discography: found) }) }
        case "About": return apple.flatMap { MusicAppleArtistAbout.shows($0) ? AnyView(MusicAppleArtistAbout(artist: $0)) : nil }
        default: return nil
        }
    }
    #endif

    private func header(_ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: MusicLayout.gap * 1.4) {
                photo(MusicLayout.header)
                heading(tracks)
            }
            buttons(tracks)
        }
    }
    private func photo(_ size: CGFloat) -> some View {
        MusicArtwork(url: AppleMusicCatalog.artwork(apple?.artwork, side: Int(size * 3)), size: size, symbol: "music.mic").clipShape(Circle())
    }
    private func heading(_ tracks: [MusicTrack]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("Artist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            // The name in the page itself (#7269), beside the photo.
            Text(name).font(Self.nameFont).lineLimit(2)
            if let counts = counts(tracks) {
                Text(counts).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
    private func buttons(_ tracks: [MusicTrack]) -> some View {
        MusicHeaderButtonRow { playTitled, shuffleTitled in
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, start: 0, source: name)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .labelStyle(TitledLabelStyle(titled: playTitled))
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, source: name)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                    .controlButton()
                }
                .disabled(tracks.isEmpty)
                // Liked Artists keeps them (#5389).
                MusicArtistLikeButton(name: name, artwork: AppleMusicCatalog.artwork(apple?.artwork, side: 300)).controlButton()
                if !tracks.isEmpty, !picker.active { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton() }
            }
        }
        .tvFocusSection()
    }

    /// "401 songs · 70 albums": the songs once every catalog has answered, the albums once found. Albums only, as the
    /// shelf below is titled: the EPs and singles are counted apart there, not as albums.
    private func counts(_ tracks: [MusicTrack]) -> String? {
        let songs: String? = search?.busy == false && !tracks.isEmpty ? MusicCount.songs(tracks.count) : nil
        let albums = releases.flatMap { $0.albums.isEmpty ? nil : MusicCount.albums($0.albums.count) }
        let parts = [songs, albums].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Top Songs, with the way to All Songs at its end when the page doesn't list them all.
    private func topSongsHeading(more: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeader(title: L10n.text("Top Songs"))
            Spacer(minLength: 12)
            if more, let search {
                RouteLink { MusicArtistSongsView(name: name, search: search, top: apple?.topSongs ?? [], releases: releases) } label: {
                    HStack(spacing: 3) {
                        Text(L10n.text("All Songs"))
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .contentShape(.rect)
                }
                #if !os(tvOS)
                .buttonStyle(.plain)
                #endif
                .accessibilityIdentifier("music.artist.allSongs")
            }
        }
        .padding(.bottom, 6)
        .tvFocusSection()
    }

    #if os(macOS)
    private static let nameFont = Font.largeTitle.weight(.bold)
    #else
    private static let nameFont = Font.title2.weight(.bold)
    #endif
}

/// Every song the artist page found (#7269), the best known or the newest first, to play as one list.
struct MusicArtistSongsView: View {
    let name: String
    let search: MusicSearchModel
    let top: [AppleMusicCatalog.Song]
    /// The artist's releases, which date the songs no catalog dated.
    let releases: MusicDiscography?
    @Environment(Store.self) private var store
    @State private var order: MusicArtistSongOrder
    @State private var picker = MusicSongPicker(.list)

    init(name: String, search: MusicSearchModel, top: [AppleMusicCatalog.Song], releases: MusicDiscography?, order: MusicArtistSongOrder = .popular) {
        self.name = name; self.search = search; self.top = top; self.releases = releases
        _order = State(initialValue: order)
    }

    var body: some View {
        let popular = AppleMusicCatalog.ranked(search.results, top: top)
        // Latest only where it can order anything.
        let datable = MusicArtistSongOrder.canDate(popular, releases: releases)
        let tracks = datable ? order.sorted(popular, releases: releases) : popular
        let title = L10n.text("%@ · All Songs", name)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                MusicNowPlayingButton()
                if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20) } else { header(tracks, datable: datable).padding(.bottom, 20) }
                #else
                #if os(macOS)
                Text(title).font(.largeTitle.weight(.bold)).lineLimit(2)
                #endif
                header(tracks, datable: datable).padding(.bottom, 20)
                #endif
                #if os(macOS)
                MusicSongTable(tracks: tracks, picker: picker) { store.music.play(MusicQueue(tracks: tracks, start: $0, source: name)) }
                #else
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    MusicTrackRow(track: track, picker: picker, pickable: tracks, pageArtist: name) { store.music.play(MusicQueue(tracks: tracks, start: index, source: name)) }
                }
                #endif
            }
            .glassRowInsets()
            .pageContainer()
        }
        .screenBackdrop()
        .screenTitle(title)
        .musicPickerBar(picker, tracks: tracks)
        #if os(macOS)
        .toolbar(removing: .title)
        #endif
        .musicPlayerInset()
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
    }

    private func header(_ tracks: [MusicTrack], datable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if datable {
                Picker(L10n.text("Sort By"), selection: $order.animation(.smooth)) {
                    ForEach(MusicArtistSongOrder.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                // As wide as its two words, not a stretched bar (#7292).
                .fixedSize()
                .accessibilityIdentifier("music.artist.order")
            }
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
                if !tracks.isEmpty, !picker.active { MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton() }
            }
            .fixedSize()
        }
        .tvFocusSection()
    }
}

/// An artist's releases found this run, by name: an album's More by This Artist and the artist's page ask once. An
/// empty answer (offline, say) isn't kept, so the next page asks again.
@MainActor enum MusicArtistReleases {
    private static var found: [String: MusicDiscography] = [:]

    static func load(_ artist: String, store: Store) async -> MusicDiscography {
        let key = MusicMatching.normalize(artist)
        if let known = found[key] { return known }
        let sources = MusicAlbumLookup.platforms.compactMap { store.musicSearch.source(for: $0) }
        let releases = await MusicDiscography.load(artist, from: sources)
        if !releases.isEmpty { found[key] = releases }
        return releases
    }
}

/// An artist's albums, then their EPs and singles, each a row of covers with its year (#7269).
struct MusicDiscographyShelves: View {
    let discography: MusicDiscography
    var body: some View {
        if !discography.albums.isEmpty { MusicReleaseShelf(title: L10n.text("Albums"), releases: discography.albums) }
        if !discography.singles.isEmpty { MusicReleaseShelf(title: L10n.text("EPs & Singles"), releases: discography.singles) }
    }
}

/// A row of albums under the songs of an artist's or an album's page, scrolling sideways, each cover with its year; the
/// title opens them all as a grid, as the Music page's shelves do.
struct MusicReleaseShelf: View {
    let title: String
    let releases: [MusicCollection]

    var body: some View {
        #if os(tvOS)
        let all = Route { AnyView(MusicCollectionsPage(title: title, collections: releases)) }
        WatchNowTVRail(title: title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.width, route: all), gutter: MusicBrowseMetrics.inset) {
            ForEach(releases) { MusicCollectionTile(collection: $0, detail: $0.year ?? "") }
        }
        .padding(.horizontal, -MusicBrowseMetrics.inset)
        .padding(.top, 24)
        #else
        VStack(alignment: .leading, spacing: MusicBrowseMetrics.headerSpacing) {
            MusicSectionLink(title: title) { MusicCollectionsPage(title: title, collections: releases) }
            ScrollStrip(overlayArrows: true, arrowCenter: MusicBrowseMetrics.cover / 2) {
                LazyHStack(alignment: .top, spacing: MusicBrowseMetrics.tileSpacing) {
                    ForEach(releases) { MusicCollectionTile(collection: $0, size: MusicBrowseMetrics.cover, detail: $0.year ?? "") }
                }
            }
        }
        .padding(.top, 28)
        #endif
    }
}

/// An album or playlist: its tracks, Play and Shuffle. Playing a track queues the whole list from it.
struct MusicCollectionView: View {
    let collection: MusicCollection
    @Environment(Store.self) private var store
    @State private var tracks: [MusicTrack] = []
    @State private var loading = false
    @State private var error: String?
    /// The album in Apple Music's catalog, for its notes, release date and label.
    @State private var apple: AppleMusicCatalog.Album?
    /// Several songs at once (#4486): a chart's songs added to a playlist together.
    @State private var picker = MusicSongPicker(.list)
    /// The artist's other releases, for More by This Artist under an album's songs (#7269).
    @State private var more: [MusicCollection] = []

    static func details(_ collection: MusicCollection) -> String {
        [collection.subtitle.map { ContentText.display($0) }, collection.trackCount.map { MusicCount.songs($0) }, collection.year, collection.platform.name]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            #if os(iOS)
            if error != nil, PlayerLayoutLibrary.shared.redraws(.album) != nil { waiting.padding(.horizontal, Layout.gutter) }
            LayoutDetail(page: .album, title: layoutTitle, items: PageData.rows(tracks, playing: store.music.track?.id), open: { play($0) }, part: layoutPart) { blocks }
            #else
            blocks
            #endif
        }
        .environment(\.musicAlbumOnScreen, collection.kind == .album ? collection.title : nil)
        .onAppear { MusicCurrentPage.show(collection) }
        .onDisappear { MusicCurrentPage.hide(collection) }
        .screenBackdrop()
        .screenTitle(ContentText.display(collection.title))
        .musicPickerBar(picker, tracks: tracks)
        #if DEBUG
        // `-qaSelect <n>` picks the first n songs once they're loaded, for screenshots.
        .onChange(of: tracks.count) {
            let count = UserDefaults.standard.integer(forKey: "qaSelect")
            if count > 0, !picker.active, !tracks.isEmpty { picker.begin(); for track in tracks.prefix(count) { picker.toggle(track) } }
        }
        #endif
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
        .task {
            // A catalog's album: one of the listener's own server or folder has no catalog releases to show.
            guard more.isEmpty, collection.kind == .album, collection.platform != .server, collection.platform != .local,
                  let artist = Self.artist(of: collection) else { return }
            let here = MusicMatching.baseTitle(collection.title)
            more = await MusicArtistReleases.load(artist, store: store).all
                .filter { $0.id != collection.id && MusicMatching.baseTitle($0.title) != here }
        }
        #if DEBUG
        .qaScrollsToEnd()
        #endif
    }

    /// The album's artist, the first of several ("A / B").
    static func artist(of collection: MusicCollection) -> String? {
        collection.subtitle?.components(separatedBy: " / ").first.flatMap { $0.isEmpty ? nil : $0 }
    }

    @ViewBuilder private var blocks: some View {
        #if os(iOS)
        LayoutSections(page: .album, title: layoutTitle, part: { name, size in
            switch name {
            case "header": AnyView(header.padding(.bottom, 24))
            case "waiting": AnyView(waiting)
            case "songs": AnyView(LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) { songs })
            case "about": layoutPart("About", size: nil)
            case "related": layoutPart("Related", size: nil)
            default: layoutPart(name, size: size)
            }
        }) { lines }
        .glassRowInsets()
        .pageContainer()
        #else
        lines.glassRowInsets().pageContainer()
        #endif
    }
    private var lines: some View {
        LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
            #if os(tvOS)
            MusicNowPlayingButton()
            #endif
            #if os(macOS)
            MusicCollectionHeader(collection: collection, tracks: tracks, apple: apple?.artwork, picker: picker).padding(.bottom, 28)
            #elseif os(tvOS)
            if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 24) } else { header.padding(.bottom, 24) }
            #else
            header.padding(.bottom, 24)
            #endif
            waiting
            #if os(macOS)
            MusicSongTable(tracks: tracks, numbered: collection.kind == .album, picker: picker) {
                store.music.play(MusicQueue(tracks: tracks, start: $0, collection: collection))
            }
            #else
            songs
            #endif
            if let apple, MusicAppleAlbumAbout.shows(apple) { MusicAppleAlbumAbout(album: apple) }
            if !more.isEmpty, let artist = Self.artist(of: collection) {
                MusicReleaseShelf(title: L10n.text("More by %@", ContentText.display(artist)), releases: more)
            }
        }
    }

    @ViewBuilder private var waiting: some View {
        if loading && tracks.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 60) }
        if let error {
            let shown = ErrorPresentation.summarize(error, fallback: L10n.text("Check your network connection and try again."))
            ErrorState(title: L10n.text("Unable to Load Songs"), message: shown.message,
                           details: shown.details, retry: { Task { await load() } }, busy: loading)
                .padding(.vertical, 24).tvFocusSection()
        }
    }
    #if !os(macOS)
    private func play(_ index: Int) { store.music.play(MusicQueue(tracks: tracks, start: index, collection: collection)) }
    private var songs: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
            MusicTrackRow(track: track, number: index + 1, picker: picker, pickable: tracks) { play(index) }
        }
    }
    #endif
    #if os(iOS)
    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    private var layoutTitle: PageData.Title {
        .init(name: ContentText.display(collection.title), kind: collection.kind == .album ? "album" : "playlist", source: collection.platform.name, year: collection.year.flatMap { Int($0.prefix(4)) },
              poster: collection.artwork, author: collection.subtitle.map { ContentText.display($0) } ?? "", count: tracks.isEmpty ? collection.trackCount : tracks.count)
    }
    /// The page's blocks by the names a script has for them, without margins of their own.
    private func layoutPart(_ name: String, size: CGFloat?) -> AnyView? {
        switch name {
        case "Artwork": AnyView(cover(size))
        case "Heading": AnyView(heading.frame(maxWidth: .infinity, alignment: .leading))
        case "Actions": AnyView(buttons)
        case "Songs": AnyView(LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) { if error == nil { waiting }; songs })
        case "About": apple.flatMap { MusicAppleAlbumAbout.shows($0) ? AnyView(MusicAppleAlbumAbout(album: $0)) : nil }
        case "Related": more.isEmpty ? nil : Self.artist(of: collection).map { AnyView(MusicReleaseShelf(title: L10n.text("More by %@", ContentText.display($0)), releases: more)) }
        default: nil
        }
    }
    #endif
    private func cover(_ size: CGFloat?) -> some View {
        MusicLargeArtwork(url: collection.artwork, lookup: .album(apple?.artwork), size: size ?? MusicLayout.header,
                          symbol: collection.kind == .album ? "square.stack" : "music.note.list")
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(collection.kind == .album ? "Album" : "Playlist")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
            Text(ContentText.display(collection.title)).font(.title2.weight(.bold)).lineLimit(2)
            Text(Self.details(collection)).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: MusicLayout.gap * 1.4) { cover(nil); heading }
            buttons
        }
        .tvFocusSection()
    }
    private var buttons: some View {
        MusicHeaderButtonRow { playTitled, shuffleTitled in
            HStack(spacing: 10) {
                Group {
                    Button { store.music.play(MusicQueue(tracks: tracks, collection: collection)) } label: {
                        Label(L10n.text("Play"), systemImage: "play.fill")
                    }
                    .labelStyle(TitledLabelStyle(titled: playTitled))
                    .controlButton(prominent: true)
                    Button { store.music.play(MusicQueue.shuffled(tracks, collection: collection)) } label: {
                        Label(L10n.text("Shuffle"), systemImage: "shuffle")
                    }
                    .labelStyle(TitledLabelStyle(titled: shuffleTitled))
                    .controlButton()
                    // A local album is on this device already.
                    if collection.platform != .local { MusicDownloadButton(tracks: tracks, collection: collection).controlButton() }
                }
                .disabled(tracks.isEmpty)
                // Liking needs no tracks, so it stays usable while they load or fail.
                MusicCollectionLikeButton(collection: collection, iconOnly: true).controlButton()
                if !picker.active {
                    MusicSelectButton(picker: picker).labelStyle(.iconOnly).controlButton().disabled(tracks.isEmpty)
                }
            }
        }
    }

    private func load() async {
        #if DEBUG
        if let demo = MusicQADemo.tracks(of: collection) { tracks = demo; return }
        #endif
        guard let source = store.musicSearch.source(for: collection.platform) else { return }
        loading = true; error = nil
        defer { loading = false }
        do { tracks = try await source.tracks(of: collection) }
        catch { self.error = MusicProviderError(error).localizedDescription + " (" + MusicProviderError(error).detail + ")" }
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
                    Text(MusicCount.songs(count)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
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
        let bare = favorites.musicTracks.filter { $0.artwork == nil && $0.source == nil && !$0.isOwn && !looked.contains($0.id) }
        guard !bare.isEmpty else { return }
        let finder = MusicCompanionFinder(catalogs: MusicSearchModel.defaultCatalogs())
        for track in bare.prefix(perVisit) {
            guard !Task.isCancelled else { return }
            looked.insert(track.id)
            // An extension song keeps only its own ID (`widenedByCatalogMatch`), so liking it and
            // finding its cover never moves its playback to a catalog channel (#8358).
            if let wider = await finder.find(track) { favorites.widen(track.widenedByCatalogMatch(wider)) }
        }
    }
}

/// The songs saved with Like, newest first, or sorted by title, artist or album and narrowed to one artist (#5536). Play,
/// Shuffle and Add to Up Next treat what shows as one list, so liking songs is all it takes to build a playlist.
struct MusicLikedView: View {
    @Environment(Store.self) private var store

    static var title: String { L10n.text("Liked Songs") }
    /// Narrows the list by title, artist or album (#1854); Play and Shuffle then take what shows.
    @State private var filter = ""
    /// The order chosen, kept for the profile.
    @AppStorage("musicLikedOrder", store: Profiles.shared.currentDefaults) private var orderKey = MusicLikedOrder.added.rawValue
    /// The artist the list is narrowed to, by `MusicLikedArtist.key`.
    @State private var artist: String?
    @State private var picker = MusicSongPicker(.liked)

    var body: some View {
        let liked = store.favorites.musicTracks
        let order = MusicLikedOrder(rawValue: orderValue) ?? .added
        let searched = filter.isEmpty ? liked : liked.filter { $0.matches(filter) }
        let groups = MusicLikedArrangement.groups(searched, order: order, artist: artist)
        let tracks = groups.flatMap(\.tracks)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                #if os(tvOS)
                if picker.active { MusicPickerBar(picker: picker, tracks: tracks).padding(.bottom, 20) } else { header(tracks, liked: liked, order: order).padding(.bottom, 20) }
                #else
                header(tracks, liked: liked, order: order).padding(.bottom, 20)
                #endif
                if liked.isEmpty {
                    EmptyResults(symbol: "heart", title: L10n.text("No Liked Songs"),
                                 message: L10n.text("Like a song from its menu, and it waits here, ready to play as one list."))
                } else if tracks.isEmpty {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Matching Songs"))
                }
                ForEach(groups) { group in
                    if let title = group.title {
                        SectionHeader(title: title).padding(.top, 18).padding(.bottom, 4)
                    }
                    ForEach(group.tracks) { track in
                        MusicTrackRow(track: track, picker: picker, pickable: tracks) {
                            store.music.play(MusicQueue(tracks: tracks, start: tracks.firstIndex(of: track) ?? 0, source: Self.title))
                        }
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
        .musicPickerBar(picker, tracks: tracks)
        #if os(tvOS)
        .onPlayPauseCommand { store.music.toggle() }
        #endif
        .task { await MusicLikedCovers.fill(store.favorites) }
        // An artist no longer among the liked songs isn't a filter any more.
        .onChange(of: liked.count) {
            if let artist, !liked.contains(where: { $0.artists.contains { MusicLikedArtist.key($0) == artist } }) { self.artist = nil }
        }
        #if DEBUG
        // `-qaSelect 3` picks the first three songs, for screenshots.
        .task {
            let count = UserDefaults.standard.integer(forKey: "qaSelect")
            if count > 0 {
                picker.begin()
                for track in tracks.prefix(count) { picker.toggle(track) }
            }
        }
        #endif
    }

    /// The order chosen; `-qaLikedOrder artist|album|title` shows another without saving it, for screenshots.
    private var orderValue: String {
        #if DEBUG
        if let order = UserDefaults.standard.string(forKey: "qaLikedOrder") { return order }
        #endif
        return orderKey
    }

    private func header(_ tracks: [MusicTrack], liked: [MusicTrack], order: MusicLikedOrder) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(macOS)
            Text(Self.title).font(.largeTitle.weight(.bold))
            #endif
            Text(MusicCount.songs(tracks.count))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            // Three labelled buttons are wider than a phone's page (添加到待播清单 alone is seven
            // characters), and fixedSize pushed the last one off the edge, where it couldn't be
            // tapped (#5821); where they don't fit, Add to Up Next is its icon alone, as on the Mac.
            ViewThatFits(in: .horizontal) {
                headerButtons(tracks, upNextLabel: true)
                headerButtons(tracks, upNextLabel: false)
            }
            .tvFocusSection()
            if !liked.isEmpty {
                MusicLikedOptions(liked: liked, order: Binding(get: { order }, set: { orderKey = $0.rawValue }), artist: $artist,
                                  picker: tracks.isEmpty || picker.active ? nil : picker)
            }
        }
    }

    private func headerButtons(_ tracks: [MusicTrack], upNextLabel: Bool) -> some View {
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
                    if upNextLabel {
                        Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                    } else {
                        Label(L10n.text("Add to Up Next"), systemImage: "text.line.last.and.arrowtriangle.forward")
                            .labelStyle(.iconOnly)
                    }
                }
                .controlButton()
                .accessibilityLabel(L10n.text("Add to Up Next"))
            }
            .disabled(tracks.isEmpty)
        }
        .fixedSize()
    }
}

/// Liked Songs' order and artist menus, and Select, as a row of chips under Play and Shuffle (#5536, #2022).
private struct MusicLikedOptions: View {
    let liked: [MusicTrack]
    @Binding var order: MusicLikedOrder
    @Binding var artist: String?
    /// Select's list; nil hides it.
    let picker: MusicSongPicker?

    var body: some View {
        let artists = MusicLikedArrangement.artists(in: liked)
        let chosen = artists.first { $0.id == artist }
        ChipRow {
            HStack(spacing: 8) {
                Menu {
                    Picker(L10n.text("Sort By"), selection: $order) {
                        ForEach(MusicLikedOrder.allCases, id: \.self) { Label($0.name, menuIcon: $0.symbol).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    chip(order == .added ? L10n.text("Sort By") : L10n.text("By %@", order.name), open: order != .added)
                }
                #if os(tvOS)
                .buttonStyle(DiscoverTVChipStyle(active: order != .added))
                #endif
                .accessibilityIdentifier("music.liked.order")
                Menu {
                    Button { artist = nil } label: { checked(L10n.text("All Artists"), artist == nil) }
                    Divider()
                    ForEach(artists) { item in
                        Button { artist = item.id } label: { checked("\(item.name) (\(item.count))", artist == item.id) }
                    }
                } label: {
                    chip(chosen?.name ?? L10n.text("Artist"), open: chosen != nil)
                }
                #if os(tvOS)
                .buttonStyle(DiscoverTVChipStyle(active: chosen != nil))
                #endif
                .accessibilityIdentifier("music.liked.artist")
                if let picker {
                    Button { withAnimation(.smooth(duration: 0.2)) { picker.begin() } } label: { chip(L10n.text("Select"), open: false, menu: false) }
                        #if os(tvOS)
                        .buttonStyle(DiscoverTVChipStyle(active: false))
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier("music.select")
                }
            }
            .fixedSize()
            #if os(tvOS)
            .menuStyle(.button)
            #else
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            #endif
            .padding(.vertical, 4)
        }
        .tvFocusSection()
    }

    @ViewBuilder private func chip(_ title: String, open: Bool, menu: Bool = true) -> some View {
        #if os(tvOS)
        Text(title)
        #else
        if menu { FilterChipLabel(title: title, open: open) } else { MusicPlainChip(title: title) }
        #endif
    }

    @ViewBuilder private func checked(_ text: String, _ on: Bool) -> some View {
        if on { Label(text, menuIcon: "checkmark") } else { Text(text) }
    }
}

#if !os(tvOS)
/// A chip with no menu behind it, the size of `FilterChipLabel`.
struct MusicPlainChip: View {
    let title: String
    var body: some View {
        #if os(macOS)
        Text(title).lineLimit(1)
            .font(.system(size: 13)).padding(.horizontal, 12).frame(height: 30)
            .background(.primary.opacity(0.07), in: Capsule())
            .overlay { Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            .contentShape(Capsule())
        #else
        Text(title).lineLimit(1)
            .font(.system(size: 15)).padding(.horizontal, 14).frame(height: 38).glassSurface(.regular, in: Capsule())
            .contentShape(Capsule())
        #endif
    }
}
#endif

#if os(iOS)
extension View {
    /// On iOS 26+, pins a Liquid Glass search bar under the navigation bar instead of a second
    /// `.searchable` drawer, so pushing from or popping back to `MusicView` keeps both search bars'
    /// Liquid Glass capsules visible without UIKit's transition-end delay (#2443).
    @ViewBuilder func musicLikedSearch(text: Binding<String>, prompt: String = L10n.text("Search Liked Songs")) -> some View {
        if #available(iOS 26, *) {
            scrollDismissesKeyboard(.interactively)
                .topBar { MusicLikedSearchBar(text: text, prompt: prompt) }
        } else {
            catalogSearchable(text: text, prompt: prompt, endsWhenIdle: true)
        }
    }
}

/// Pinned Liquid Glass search field for `MusicLikedView` on iOS 26+, matching the geometry of
/// `MusicView`'s navigation bar drawer without attaching a competing `UISearchController`.
@available(iOS 26, *)
private struct MusicLikedSearchBar: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    TextField(prompt, text: $text)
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
                    Button(L10n.text("Clear")) {
                        withAnimation(.snappy(duration: 0.25)) { library.clearHistory() }
                    }
                    .controlButton()
                }
                .padding(.bottom, 8)
                .tvFocusSection()
                ForEach(library.history) { entry in
                    if let collection = entry.collection {
                        MusicCollectionRow(collection: collection) { withAnimation(ContinuousMotion.rows) { library.remove(entry) } }
                            .transition(.identity)
                    } else if let track = entry.track {
                        MusicTrackRow(track: track, removeFromHistory: { withAnimation(ContinuousMotion.rows) { library.remove(entry) } }) { store.music.play(library.recentQueue(from: track)) }
                            .transition(.identity)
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

#if os(iOS)
/// The Music tab as a layout project draws it, else `standard`.
private struct MusicPageLayout<Standard: View>: View {
    let applies: Bool
    let source: MusicHomeSource
    let settings: () -> Void
    @ViewBuilder let standard: () -> Standard
    var body: some View { if applies, LayoutBoard.draws(.music) { MusicLayoutBoard(source: source, settings: settings) } else { standard() } }
}

private struct MusicLayoutBoard: View {
    let source: MusicHomeSource
    let settings: () -> Void
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @StoredSetting(MusicLibraryOrder.key) private var libraryOrder = ""
    @StoredSetting(MusicHomeSection.orderKey) private var sectionOrder = ""
    @StoredSetting(MusicHomeSection.hiddenKey) private var hiddenSections = ""
    @StoredSetting(MusicBrowse.hiddenShelvesKey) private var hiddenShelves = ""
    @StoredSetting(MusicBrowse.shelfOrderKey) private var shelfOrder = ""
    @State private var data = PageData(.music)

    private struct Shown: Equatable { var popular: MusicCommunity.Popular?, sections: [MusicBrowseSection], recent: [String], places: [String], now: String?, playing: Bool, source: String, loading: Bool, order: String }
    private var shown: Shown {
        let music = store.music, browse = store.musicHomes.model(source)
        return .init(popular: popular, sections: browse.sections, recent: music.library.history.prefix(30).map(\.id), places: places.map { "\($0.kind.identifier) \($0.count ?? -1)" }, now: (music.track ?? music.library.musicResumePoint?.queue.current)?.id,
                     playing: music.isPlaying, source: source.name, loading: browse.loading, order: [libraryOrder, sectionOrder, hiddenSections, hiddenShelves, shelfOrder].joined(separator: "|"))
    }
    private var popular: MusicCommunity.Popular? { musicHotShelvesVisible && !store.music.library.history.isEmpty ? MusicHotModel.shared.popular : nil }
    private var places: [MusicLibraryItem] { MusicLibraryItem.current(store, order: libraryOrder) }
    private func push<Page: View>(_ page: Page) { openRoute?(Route { AnyView(page) }) }

    var body: some View {
        if let (project, entry) = LayoutBoard.entry(.music) {
            LayoutBoard(page: .music, project: project, entry: entry, data: data).id(PlayerLayoutLibrary.shared.revision)
                .task(id: musicHotShelvesVisible) { if musicHotShelvesVisible { await MusicHotModel.shared.load() } }
                .onAppear {
                    data.connect(store, push: { openRoute?($0) }, search: { push(MusicView(isSearchPage: true)) })
                    data.does = ["settings": settings, "source": { push(MusicHomeSourcePicker()) }, "refresh": { Task { await store.musicHomes.model(source).load(refresh: true) } }, "player": openPlayer, "resume": resume]
                }
                .onChange(of: shown, initial: true) { fill() }
        }
    }
    /// Plays on, or pauses.
    private func resume() {
        if store.music.track != nil { store.music.toggle() } else if let point = store.music.library.musicResumePoint { store.music.resume(point) }
    }
    private func openPlayer() { if store.music.track != nil { store.music.presentsPlayer = true } else { resume() } }

    private func fill() {
        let music = store.music, now = music.track ?? music.library.musicResumePoint?.queue.current
        let song: (MusicTrack) -> PageData.Row = { .init(name: $0.displayTitle, artist: $0.displayArtistLine, album: $0.displayAlbum ?? "", duration: $0.duration, poster: $0.artwork, current: $0.id == now?.id) }
        let album: (MusicCollection) -> PageData.Row = { .init(name: ContentText.display($0.title), artist: $0.subtitle.map { ContentText.display($0) } ?? "", poster: $0.artwork) }
        var lists: [PageData.Shelf] = []
        for section in MusicHomeSection.shown(order: sectionOrder, hidden: hiddenSections) {
            switch section {
            case .library, .videos: break
            case .popular:
                let songs = (popular?.songs ?? []).compactMap { one in one.info.track.map { (one, $0) } }, tracks = songs.map(\.1), title = MusicHotShelves.songsTitle
                let rows = songs.map { one, track in var row = song(track); row.poster = one.info.artwork ?? row.poster; return row }
                lists.append(.init(id: "songs", title: title, kind: "songs", items: rows, open: { music.play(MusicQueue(tracks: tracks, start: $0, source: title)) }, all: { push(MusicHotSongsPage(songs: popular?.songs ?? [])) }))
                let albums = (popular?.albums ?? []).compactMap(\.info.collection)
                lists.append(.init(id: "albums", title: MusicHotShelves.albumsTitle, kind: "albums", items: albums.map(album), open: { push(MusicCollectionView(collection: albums[$0])) }, all: { push(MusicCollectionsPage(title: MusicHotShelves.albumsTitle, collections: albums)) }))
            case .source:
                for one in MusicBrowse.ordered(MusicBrowse.shown(store.musicHomes.model(source).sections, hidden: hiddenShelves), saved: shelfOrder) {
                    lists.append(.init(id: "source/" + one.id, title: one.title, kind: one.id == MusicBrowse.charts || one.id == MusicBrowse.moreCharts ? "charts" : one.id == MusicBrowse.albums ? "albums" : "playlists", items: one.collections.prefix(40).map(album),
                                       open: { push(MusicCollectionView(collection: one.collections[$0])) }, all: { push(MusicCollectionsPage(title: one.title, collections: one.collections)) }))
                }
            case .recent:
                let tracks = music.library.history.compactMap(\.track).prefix(30)
                lists.append(.init(id: "recent", title: L10n.text("Recently Played"), kind: "recent", items: tracks.map(song), open: { music.play(music.library.recentQueue(from: tracks[$0])) }, all: { push(MusicRecentlyPlayedView()) }))
            }
        }
        data.music(lists, places: places.map { one in
            .init(id: one.kind.identifier, name: one.short, symbol: String(one.kind.identifier.split(separator: ".").dropFirst().first ?? ""), count: one.count, open: { push(one.kind.destination) })
        }, now: now.map(song), playing: music.isPlaying, source: source.name, loading: store.musicHomes.model(source).loading)
    }
}
#else
/// The Music tab: only the iPhone and iPad have layout projects.
private struct MusicPageLayout<Standard: View>: View {
    let applies: Bool
    let source: MusicHomeSource
    let settings: () -> Void
    @ViewBuilder let standard: () -> Standard
    var body: some View { standard() }
}
#endif

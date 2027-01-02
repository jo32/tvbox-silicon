import SwiftUI
import TVCore
import AVKit

/// Catalog detail uses the same independent, full-bleed paint layer as the home hero.
/// Available actions use Yingxia's source search and system share sheet.
struct DiscoverDetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var appColorScheme
    let item: TMDBCatalog.Item
    /// The name the card this page opened from had, when that was Douban's (#2744). Sources list a title under the
    /// name it was released here under ("可能的爱"), which TMDB's zh-TW name for it ("假如愛有如果") never matches.
    var doubanItem: DoubanCatalog.Item? = nil
    @State private var model = DiscoverDetailModel()
    @State private var doubanScore: DoubanRating.Score?
    @State private var seasonRating: (title: CatalogRatingTitle, score: DoubanRating.Score)?
    @State private var manualDouban: (key: String, match: DoubanRating.Match)?
    @State private var editingDouban = false
    @State private var seasonNumber: Int?
    @State private var season: TMDBMatch.Season?
    @State private var loadingSeason = false
    @State private var seasonFailure: Error?
    private var seasonFailed: Bool { seasonFailure != nil }
    /// Bumped to load the details or the season again (Try Again, or back in the app while one failed): each restarts
    /// its `.task`, so a load still waiting to retry stops when the page goes away.
    @State private var detailsAttempt = 0
    @State private var seasonAttempt = 0
    /// The next load is the page's own retry, not the viewer's: what is on screen stays until it succeeds.
    @State private var quietDetailsRetry = false
    @State private var quietSeasonRetry = false
    @State private var lastQuietRetry = Date.distantPast
    @State private var onScreen = false
    @State private var overviewShown = false
    @State private var seasonsShown = false
    /// Change Source, presented from the page itself (below), not from the episode section.
    @State private var changingSources = false
    @State private var trailerShown = false
    @State private var searchShown = false
    /// Recommend this title with a note (signed in; not on Apple TV).
    @State private var recommendShown = false
    @State private var still: DiscoverStill?
    @State private var episode: DiscoverEpisode?
    /// The latest season's air dates while it airs (#1186).
    @State private var airing: AirSchedule?
    @State private var airCalendarShown = false
    /// The title on the viewer's sources, searched while the page is on screen.
    @State private var sources: DiscoverSources?
    /// What the embedded episode list would play, for the main button (#6941, #4597).
    @State private var embedPlay = DetailEmbedPlay()
    @Environment(\.discoverCompactActions) private var compactActions
    #if os(iOS)
    /// This page hid the music strip (#10490), so leaving it brings the strip back exactly once.
    @State private var hidMusicStrip = false
    #endif
    #if os(tvOS)
    /// Whether the page plays its trailer behind the title by itself (#6905).
    @StoredSetting("discover.autoplayTrailers") private var autoplaysTrailers = true
    #endif
    /// Whether the page searches the viewer's sources by itself when it opens (#6742).
    @StoredSetting("discover.autoSearchSources") private var autoSearchesSources = true
    /// Whether the top button starts the search on this page, where its results show: with automatic search off, until
    /// that search has begun (#6742). Otherwise it opens the search page, and is named for that (#9717).
    private var searchesHere: Bool { !autoSearchesSources && sources == nil }
    private var findSourcesTitle: String {
        store.subscription == nil ? "Add Subscription" : searchesHere ? "Search Sources" : "Global Search"
    }
    #if !os(tvOS)
    /// The Copy Title button hides until the title is tapped, then fades away by itself.
    @State private var copyShown = false
    @State private var titleCopied = false
    @State private var copyReset: Task<Void, Never>?
    #endif
    #if os(tvOS)
    @State private var tvScrolled = false
    @State private var tvOverviewShown = false
    #endif
    private var details: TMDBMatch.Details? { model.details }
    /// The overview: TMDB's when it has one, else the matched source's synopsis (#2367).
    /// A source's synopsis comes from vod_content, so it only helps when the source sends one.
    /// With Settings › Keep the Source's Own Intro on, the source's own leads and TMDB's is the fallback (#3381).
    @AppStorage(TMDBMatch.introKey) private var keepsSourceIntro = false
    private var overview: String {
        let source = sources?.chosen?.video.synopsis ?? ""
        if keepsSourceIntro, !source.isEmpty { return DetailScript.display(source) }
        let tmdb = details?.overview ?? item.overview
        if !tmdb.isEmpty { return DetailScript.display(tmdb) }
        return DetailScript.display(source)
    }
    private var dark: Bool { model.paint?.isDark ?? true }
    /// The name Search Sources and the page's search look the title up by: Douban's when the card was Douban's (#2744),
    /// else TMDB's. The page still shows the TMDB name.
    var searchName: String { doubanSearchName ?? item.name }
    /// Douban's name when it can be searched for: one that isn't blank.
    private var doubanSearchName: String? {
        guard let name = doubanItem?.title.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
    private var seasons: [TMDBMatch.SeasonSummary] { details?.seasons.filter { $0.number > 0 } ?? [] }
    private var catalogSeason: Int? { seasonNumber ?? doubanItem?.season ?? seasons.first?.number }
    #if os(iOS)
    private var displayedSeason: Int? {
        if let explicit = seasonNumber ?? doubanItem?.season { return explicit }
        // The season the match found it to be: also one a source numbers with a bare number (种地吧 3, #7865).
        if let chosen = sources?.chosen { return chosen.laterSeason ?? SeasonTitles.parse(chosen.video.name).season ?? 1 }
        return catalogSeason
    }
    #endif

    private var seasonRatingTitle: CatalogRatingTitle? {
        guard item.mediaType == .tv else { return nil }
        #if os(iOS)
        let current = displayedSeason
        #else
        let current = catalogSeason
        #endif
        guard let current else { return nil }
        let seasonYear = seasons.first { $0.number == current }?.year
            ?? (season?.number == current ? season?.year : nil)
        return CatalogRatingTitle(followItem, season: current, seasonYear: seasonYear)
    }

    private var displayedDoubanScore: DoubanRating.Score? {
        if let manualDouban, manualDouban.key == doubanChoiceKey { return manualDouban.match.score }
        if DoubanRating.chosenSubject(for: doubanChoiceKey) != nil { return nil }
        if usesDoubanItem { return doubanItem?.score }
        guard let title = seasonRatingTitle else { return doubanScore }
        if let seasonRating, seasonRating.title == title { return seasonRating.score }
        if title.season == 1, seasons.count == 1, doubanScore?.season == nil { return doubanScore }
        return doubanScore?.season == title.season ? doubanScore : nil
    }

    /// Douban's cover for this title (#10806): the viewer's own match first, else the Douban card the page
    /// opened from. It only stands in while the title has no cover of its own (`existingCover`).
    private var doubanPoster: URL? {
        if let manualDouban, manualDouban.key == doubanChoiceKey { return manualDouban.match.poster }
        return usesDoubanItem ? doubanItem?.cover : nil
    }

    /// What following and Favorites keep: with Douban's cover when the title has none (#10806). Apart from `followItem`,
    /// which the Douban match itself is looked up by.
    private var followedCard: TMDBCatalog.Item {
        let work = followItem
        guard work.poster == nil, let cover = doubanPoster else { return work }
        return TMDBCatalog.Item(id: work.id, mediaType: work.mediaType, name: work.name, originalName: work.originalName,
                                year: work.year, overview: work.overview, poster: cover, backdrop: work.backdrop,
                                rating: work.rating, genreIDs: work.genreIDs, date: work.date)
    }

    /// The cover the page already has, from TMDB or the card it opened from; Douban's never replaces it.
    private var existingCover: URL? {
        details?.heroPoster ?? item.poster ?? details?.poster ?? details?.backdrop ?? item.backdrop
    }

    private var usesDoubanItem: Bool {
        guard let doubanItem else { return false }
        if let season = doubanItem.season { return season == seasonRatingTitle?.season }
        return seasonNumber == nil
    }

    private var doubanChoiceKey: String {
        DoubanRating.catalogKey(tmdbID: item.id, mediaType: item.mediaType, season: seasonRatingTitle?.season)
    }

    /// What the scores' badges need to open the title's page on their sites (#8751): TMDB's and IMDb's IDs from the
    /// details, Douban's subject from the same match the score came from (the viewer's own choice first).
    private var ratingLinkContext: RatingLinkContext {
        let title = seasonRatingTitle
        var context = RatingLinkContext(mediaType: details?.mediaType ?? item.mediaType, tmdbID: details?.id ?? item.id,
                                        name: details?.name ?? item.name, year: title?.year ?? details?.year ?? item.year,
                                        imdbID: details?.imdbID)
        if let manualDouban, manualDouban.key == doubanChoiceKey {
            context.doubanID = manualDouban.match.id
        } else if usesDoubanItem {
            context.doubanID = doubanItem?.id
        } else {
            context.doubanID = DoubanRating.cachedSubjectID(tmdbID: item.id, mediaType: item.mediaType, season: title?.season, year: title?.year)
                ?? DoubanRating.cachedSubjectID(tmdbID: item.id, mediaType: item.mediaType)
        }
        return context
    }

    private var doubanEditor: some View {
        let key = doubanChoiceKey
        let season = seasonRatingTitle?.season
        let oneSeason = seasons.count == 1
        let knownID = usesDoubanItem ? doubanItem?.id : nil
        return DoubanSubjectEditor(current: DoubanRating.chosenSubject(for: key) ?? knownID, accepts: { match in
            guard item.mediaType == match.mediaType else { return false }
            return match.season == season || (match.season == nil && season == 1 && oneSeason)
        }) { match in
            DoubanRating.choose(match, for: key)
            manualDouban = (key, match)
        }
    }

    var body: some View {
        let selectedRatingTitle = seasonRatingTitle
        let choiceKey = doubanChoiceKey
        page
        .modifier(DiscoverSearchPresentation(isPresented: $searchShown))
        .onAppear {
            onScreen = true
            #if os(iOS)
            // A video's page: the music strip gives way while it is up (#10490); the music plays on.
            if !hidMusicStrip { hidMusicStrip = true; store.music.hideStrip() }
            #endif
            // The season last opened for this show, unless the card this page came from named one (#4726).
            if seasonNumber == nil, doubanItem?.season == nil, let remembered = TitleChoice.season(for: item.key) {
                seasonNumber = remembered
            }
            startSources()
        }
        .onDisappear {
            onScreen = false; stopSources()
            #if os(iOS)
            if hidMusicStrip { hidMusicStrip = false; store.music.showStrip() }
            #endif
            #if !os(tvOS)
            copyReset?.cancel(); copyShown = false; titleCopied = false
            #endif
        }
        .task(id: DiscoverLoadAttempt(key: item.key, attempt: detailsAttempt)) {
            let quiet = quietDetailsRetry
            quietDetailsRetry = false
            await model.load(item, quiet: quiet)
        }
        // A page left on Try Again (a failed request outlasted its retries) tries once more when the viewer comes back
        // to the app, which is also when a lost network has usually come back. It shows nothing unless it succeeds: with
        // the server refusing, every click back into the window swapped the button for a spinner and moved the page.
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in retryFailedLoads() }
        #else
        .onChange(of: scenePhase) { _, phase in
            // In the background its source search only drained the battery (#9088); it goes on when the viewer is back.
            if phase == .background { stopSources() }
            if phase == .active {
                retryFailedLoads()
                if sources != nil { startSources() }
            }
        }
        #endif
        .task(id: item.key) {
            guard doubanItem == nil else { return }
            doubanScore = nil
            let score = await CatalogRatingTitle(item).doubanScore()
            if !Task.isCancelled { doubanScore = score }
        }
        .task(id: selectedRatingTitle) {
            guard !usesDoubanItem, DoubanRating.chosenSubject(for: choiceKey) == nil,
                  let title = selectedRatingTitle else { return }
            let score = await title.doubanScore()
            if !Task.isCancelled { seasonRating = score.map { (title, $0) } }
        }
        .task(id: choiceKey) {
            guard let id = DoubanRating.chosenSubject(for: choiceKey) else { return }
            guard let match = try? await DoubanRating.subject(id), !Task.isCancelled,
                  DoubanRating.chosenSubject(for: choiceKey) == match.id else { return }
            manualDouban = (choiceKey, match)
        }
        #if !os(tvOS)
        .sheet(isPresented: $editingDouban) { doubanEditor }
        #endif
        // Matched to Douban and still coverless: Douban's cover stands in (#10806). The match already
        // fetched the subject for its score, so this asks Douban nothing more; a cover of the title's own
        // arriving later paints over it (`paintCover`), and one already there is never replaced.
        .task(id: [doubanPoster?.absoluteString, details.map { "\($0.id)" }]) {
            guard existingCover == nil, let doubanPoster else { return }
            await model.paintFallback(doubanPoster)
        }
        .onChange(of: details?.id) { _, _ in
            if sources == nil { startSources() }
        }
        .onChange(of: details?.otherNames) { _, names in
            if let names { sources?.addNames(names) }
        }
        .onChange(of: Incognito.shared.sessionID) { _, _ in
            let started = sources != nil
            stopSources()
            sources = nil
            startSources(manual: started)
        }
        .onChange(of: store.hiddenSources.revision) { _, _ in startSources() }
        .onChange(of: store.subscription?.importedAt) { _, _ in startSources() }
        // A video playing over the page (the player covers it without the page going away) pauses the search for the
        // title's other sources until it closes: their plugins ran flat out under the video and warmed the phone (#1428).
        .onChange(of: store.playing == nil) { _, idle in if idle { startSources() } else { stopSources() } }
        .task(id: DiscoverLoadAttempt(key: catalogSeason, attempt: seasonAttempt)) { await loadSeason() }
        // The season the page shows is the one this show opens on next time: the viewer's pick, or the one remembered
        // as the page appeared (#4726).
        .onChange(of: seasonNumber) { _, season in
            if let season { TitleChoice.remember(season: season, for: item.key) }
        }
        .task(id: details?.id) { await loadAiring() }
        #if DEBUG
        .task(id: details?.id) {
            // QA: -qaToggleFollow <seconds> follows or unfollows the series that long after its details load, for the toast.
            let delay = UserDefaults.standard.double(forKey: "qaToggleFollow")
            guard details != nil, delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { DiscoverFollowing.toggle(followedCard, in: store) }
        }
        .task(id: details?.id) {
            // QA: -qaRecommend 1 opens Recommend once the details load.
            if details != nil, UserDefaults.standard.bool(forKey: "qaRecommend") { recommendShown = true }
        }
        #endif
        .modifier(DiscoverAirCalendarPresentation(isPresented: $airCalendarShown, schedule: airing, show: followItem))
        #if !os(tvOS)
        .sheet(isPresented: $recommendShown, onDismiss: reloadNotes) { RecommendSheet(item: followItem) }
        #endif
        .modifier(DiscoverToastHost(active: !airCalendarShown))
        .sheet(isPresented: $overviewShown) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(ContentText.display(details?.name ?? item.name)).font(.title2.bold())
                        if let tagline = details?.tagline, !tagline.isEmpty { Text(tagline).font(.headline).foregroundStyle(.secondary) }
                        Text(overview).font(.body).lineSpacing(5).selectable()
                    }.padding(24)
                }.navigationTitle(L10n.text("Overview"))
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { overviewShown = false } } }
            }.presentationDetents([.medium, .large]).discoverSheetSize(width: 560, height: 480)
        }
        #if os(iOS)
        // Hosted on the detail page itself rather than inside DiscoverSourceEpisodes or VideoDetailView, so source
        // search updates, a match arriving, or detail loading never dismiss the season list while scrolling (#2464).
        .sheet(isPresented: $seasonsShown) {
            DiscoverSeasonPicker(seasons: seasons, current: displayedSeason) { seasonNumber = $0 }
                .foregroundStyle(Color.primary)
                .environment(\.colorScheme, appColorScheme)
                .preferredColorScheme(appColorScheme)
        }
        #endif
        // Change Source is hosted here for the same reason as the season list: inside
        // DiscoverSourceEpisodes, a match arriving, the details' other names restarting the match,
        // or the episode section swapping its branch took the list away about a second after it
        // opened (#9038). The picker still reads the live `sources`, so answers keep arriving in it.
        #if os(tvOS)
        .fullScreenCover(isPresented: $changingSources) { sourcePicker.task { sources?.start(store) } }
        #else
        .sheet(isPresented: $changingSources) {
            // Passed on by hand: an iPad app on a Mac lost the store in sheets (#1163).
            // The page draws in its art's look (white text, dark scheme) and the sheet inherits both, while its
            // background follows the app: on iOS 17 and 18 the sources were white on white (#1355, #1356).
            // `Color.primary`, not `.primary`: that is the inherited style's first level, the page's white.
            sourcePicker.modifier(AppColorScheme(scheme: appColorScheme))
        }
        #endif
        #if os(tvOS)
        // Full-screen pages, as the TV presents things: the iPhone's sheets froze the TV app when they opened.
        .fullScreenCover(item: $episode) { selection in tvEpisodeScreen(selection.value) }
        .fullScreenCover(item: $still) { selection in
            DiscoverStillGallery(selection: selection).preferredColorScheme(.dark)
        }
        #else
        .sheet(item: $episode) { selection in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        PosterImage(url: selection.value.still ?? details?.backdrop).aspectRatio(16.0 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 16))
                        Text(selection.value.name).font(.title2.bold())
                        Text(selection.value.overview).lineSpacing(4)
                        episodeSheetButton
                    }.padding(20)
                }.navigationTitle(selection.value.name)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { episode = nil } } }
            }.presentationDetents([.medium, .large]).discoverSheetSize(width: 600, height: 640)
        }
        .sheet(item: $still) { selection in
            NavigationStack {
                DiscoverStillGallery(selection: selection)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { still = nil } } }
            }.preferredColorScheme(.dark).discoverSheetSize(width: 1000, height: 640)
        }
        #endif
        #if os(tvOS)
        // The system player, full screen: the iPhone's sheet with SwiftUI's VideoPlayer froze the TV app.
        .fullScreenCover(isPresented: $trailerShown) {
            if let trailer = details?.trailer { DiscoverTVTrailerScreen(trailer: trailer) }
        }
        .fullScreenCover(isPresented: $tvOverviewShown) { tvOverviewScreen }
        // Full screen, as the TV's other covers: a sheet on a pushed page hangs tvOS 27.
        .fullScreenCover(isPresented: $recommendShown, onDismiss: reloadNotes) { RecommendSheet(item: followItem) }
        #elseif os(iOS)
        // The movie player, full screen: SwiftUI's VideoPlayer in a sheet had no full screen, Fill or speed (#300).
        .fullScreenCover(isPresented: $trailerShown) {
            // Store handed in, as for every full-screen cover: the iPad app on a Mac leaves environment objects behind.
            if let trailer = details?.trailer { DiscoverMobileTrailerScreen(trailer: trailer, title: details?.name ?? item.name).environment(store) }
        }
        #else
        .sheet(isPresented: $trailerShown) {
            if let trailer = details?.trailer { DiscoverTrailerScreen(trailer: trailer, title: item.name).discoverSheetSize(width: 960, height: 600) }
        }
        #endif
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        tvPage
        #else
        GeometryReader { geometry in
            let width = geometry.size.width
            let coverHeight = width < 600 ? width * 1.5 : min(760, width * 0.7)
            let leads = DiscoverLayout.heroLeads(geometry.size)
            ZStack(alignment: .top) {
                DiscoverDetailBackground(model: model, width: width, height: coverHeight, leads: leads,
                                         active: onScreen && scenePhase == .active && !trailerShown && !searchShown && still == nil && !overviewShown && !seasonsShown && !changingSources)
                ScrollView {
                    #if os(iOS)
                    LayoutDetail(page: .detail, title: layoutTitle, part: { name, _ in layoutPart(name, width: width) }) { blocks(width: width, coverHeight: coverHeight, leads: leads, room: geometry.size) }
                    if let page = PlayerLayoutLibrary.shared.drawn(.detail)?.pages[.detail], !page.standard, let details { tmdbLink(details) }
                    #else
                    blocks(width: width, coverHeight: coverHeight, leads: leads, room: geometry.size)
                    #endif
                }
                .scrollIndicators(.hidden)
                .modifier(DiscoverDetailScroll(model: model))
            }
        }
        .foregroundStyle(dark ? Color.white : Color.black)
        .environment(\.colorScheme, dark ? .dark : .light)
        .ignoresSafeArea(edges: .top)
        .navigationTitle("")
        #if os(macOS)
        .artUnderToolbar(dark ? .dark : .light)
        .macCircularBackButton()
        #else
        .toolbar(.visible, for: .navigationBar)
        // The bar keeps its background, transparent over the art at the top: the synopsis and rails ran under its
        // buttons once scrolled (#3972).
        .barsColorScheme(dark ? .dark : .light)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { searchShown = true } label: { Label(L10n.text("Search Catalog"), systemImage: "text.magnifyingglass") }
                    .accessibilityLabel(L10n.text("Search Catalog"))
                    .accessibilityIdentifier("discover.detail.search")
                #if !os(tvOS)
                // One Share button: signed in, its menu has Recommend (a note, a link and a picture) and the TMDB link.
                let link = details?.link ?? URL(string: "https://www.themoviedb.org/\(item.mediaType.rawValue)/\(item.id)")!
                if AccountStore.shared.signedIn {
                    Menu {
                        Button { recommendShown = true } label: { Label(L10n.text("Recommend"), menuIcon: "quote.bubble") }
                            .accessibilityIdentifier("discover.detail.recommend")
                        ShareLink(item: link) { Label(L10n.text("Share Link"), menuIcon: "link") }
                    } label: {
                        Label(L10n.text("Share"), systemImage: "square.and.arrow.up")
                    }
                    .accessibilityLabel(L10n.text("Share"))
                    .accessibilityIdentifier("discover.detail.share")
                } else {
                    ShareLink(item: link) { Label(L10n.text("Share"), systemImage: "square.and.arrow.up") }.accessibilityLabel(L10n.text("Share"))
                }
                #endif
            }
        }
        #endif
    }

    #if !os(tvOS)
    @ViewBuilder private func blocks(width: CGFloat, coverHeight: CGFloat, leads: Bool, room: CGSize) -> some View {
        #if os(iOS)
        LayoutSections(page: .detail, wide: leads, title: layoutTitle, part: { name, _ in
            layoutSection(name, width: width, height: min(room.height * 0.86, coverHeight + 60), leads: leads) ?? layoutPart(name, width: width)
        }) { lines(width: width, coverHeight: coverHeight, leads: leads, room: room) }
        #else
        lines(width: width, coverHeight: coverHeight, leads: leads, room: room)
        #endif
    }
    private func lines(width: CGFloat, coverHeight: CGFloat, leads: Bool, room: CGSize) -> some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            // One block: Play at the top asks the episodes below it, which a lazy stack drops once they are off screen (#6941).
            VStack(alignment: .leading, spacing: 30) {
                if leads {
                    wideIdentity(width: width, height: min(room.height * 0.86, coverHeight + 60))
                } else {
                    identity(width: width)
                }
                if let failure = model.failure {
                    DiscoverLoadFailure(error: failure) { detailsAttempt += 1 }.padding(.horizontal, 20)
                }
                discoverEpisodes(showsCalendar: !leads)
            }
            if let details {
                if !details.cast.isEmpty { people(details.cast, title: L10n.text("Cast")) }
                if details.crew.contains(where: { $0.profile != nil }) { people(details.crew, title: L10n.text("Crew")) }
                if let studios = details.studios, !studios.isEmpty { studioRail(studios) }
                if !details.genres.isEmpty { genreRail(details) }
                if let images = details.stills, !images.isEmpty { stillRail(images) }
                if details.trailer != nil { trailerCard(wide: leads || Self.isWide(width)) }
                if !model.notes.notes.isEmpty { TitleNotesSection(item: followItem, model: model.notes) }
                facts(details, columns: leads || Self.isWide(width) ? 4 : 2)
                if let recommendations = details.recommendations, !recommendations.isEmpty { related(recommendations) }
                tmdbLink(details)
            }
        }.padding(.bottom, 40)
    }
    #endif

    #if os(iOS)
    // MARK: Layout projects (ScriptAssets/layouts/guide.md)

    private var layoutTitle: PageData.Title {
        .init(id: "title/" + item.key, name: ContentText.display(details?.name ?? item.name), overview: overview, kind: item.mediaType.rawValue, genres: details?.genres.joined(separator: " / ") ?? item.genreNames,
              year: details?.year ?? item.year, rating: details?.rating ?? item.rating, minutes: details?.runtime.map { Double($0) }, poster: existingCover, backdrop: details?.backdrop ?? item.backdrop)
    }
    /// The sections of the page as it is, for a script whose base is standard.
    private func layoutSection(_ name: String, width: CGFloat, height: CGFloat, leads: Bool) -> AnyView? {
        let pad = Self.isWide(width)
        switch name {
        case "top": return AnyView(wideIdentity(width: width, height: height))
        case "art": return AnyView(Color.clear.frame(height: artRoom(width)))
        case "title": return AnyView(titleLogo(width))
        case "facts": return AnyView(factsLine(pad))
        case "actions": return AnyView(titleActions(sourceWidth: pad ? 320 : nil))
        case "overview": return AnyView(overviewButton(pad))
        case "ratings": return AnyView(ratings(size: 15))
        case "audience": return AnyView(AudienceRow(item: followItem))
        case "loading": return model.loading && details == nil ? AnyView(ProgressView().padding(10)) : nil
        case "failure": return model.failure.map { AnyView(DiscoverLoadFailure(error: $0) { detailsAttempt += 1 }.padding(.horizontal, 20)) }
        case "episodes": return AnyView(discoverEpisodes(showsCalendar: !leads))
        case "cast", "crew", "studios", "genres", "stills", "notes", "related": return layoutPart(name.prefix(1).uppercased() + name.dropFirst(), width: width)
        case "trailer": return details?.trailer == nil ? nil : AnyView(trailerCard(wide: leads || pad))
        case "about": return details.map { AnyView(facts($0, columns: leads || pad ? 4 : 2)) }
        case "link": return details.map { AnyView(tmdbLink($0)) }
        default: return nil
        }
    }
    /// The page's blocks by the names a script has for them. Each keeps its own margins.
    private func layoutPart(_ name: String, width: CGFloat) -> AnyView? {
        switch name {
        case "Heading":
            AnyView(VStack(spacing: 10) {
                if let logo = details?.logo { TMDBArtwork(url: logo, maxPixels: 1000, fill: false).frame(width: min(width * 0.82, 440), height: 116).accessibilityLabel(details?.name ?? item.name) }
                else { Text(ContentText.display(details?.name ?? item.name)).font(.system(size: 38, weight: .semibold)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6) }
                Text(metadata).font(.system(size: 13)).multilineTextAlignment(.center).opacity(0.88)
                if model.loading, details == nil { ProgressView().padding(10) }
                if let failure = model.failure { DiscoverLoadFailure(error: failure) { detailsAttempt += 1 } }
            }.frame(maxWidth: .infinity).padding(.horizontal, 20))
        case "Actions": AnyView(titleActions().frame(maxWidth: .infinity).padding(.horizontal, 20))
        case "Overview": overview.isEmpty ? nil : AnyView(Button { overviewShown = true } label: {
            Text(overview).font(.system(size: 14)).lineSpacing(2).lineLimit(4).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 20))
        case "Ratings": AnyView(ratings(size: 15).frame(maxWidth: .infinity).padding(.horizontal, 20))
        case "Audience": AnyView(AudienceRow(item: followItem).padding(.horizontal, 20))
        case "Episodes": AnyView(VStack(alignment: .leading, spacing: 30) { discoverEpisodes(showsCalendar: true) })
        case "Cast": details.flatMap { $0.cast.isEmpty ? nil : AnyView(people($0.cast, title: L10n.text("Cast"))) }
        case "Crew": details.flatMap { one in one.crew.contains { $0.profile != nil } ? AnyView(people(one.crew, title: L10n.text("Crew"))) : nil }
        case "Studios": details?.studios.flatMap { $0.isEmpty ? nil : AnyView(studioRail($0)) }
        case "Genres": details.flatMap { $0.genres.isEmpty ? nil : AnyView(genreRail($0)) }
        case "Stills": details?.stills.flatMap { $0.isEmpty ? nil : AnyView(stillRail($0)) }
        case "Trailer": details?.trailer == nil ? nil : AnyView(trailerCard(wide: Self.isWide(width)))
        case "Notes": model.notes.notes.isEmpty ? nil : AnyView(TitleNotesSection(item: followItem, model: model.notes))
        case "Facts": details.map { AnyView(facts($0, columns: Self.isWide(width) ? 4 : 2)) }
        case "Related": details?.recommendations.flatMap { $0.isEmpty ? nil : AnyView(related($0)) }
        default: nil
        }
    }
    #endif

    /// After Recommend closes, the notes row asks again, so a note just written, changed or removed shows there.
    private func reloadNotes() {
        Task { await model.notes.load(followItem.key, reload: true) }
    }

    /// An iPad's page, but for a narrow window: in portrait the title is centred under a tall picture, in a column of its own
    /// width (`identity`); in landscape, and on the Mac, it goes across the picture's foot (`wideIdentity`).
    /// The phone's page stretched across either had a button as wide as the screen under small type.
    private static func isWide(_ width: CGFloat) -> Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad && width >= 700
        #else
        false
        #endif
    }

    #if !os(tvOS)
    /// The title over the foot of its picture: the logo, its facts and scores at the leading side; across from them, in one
    /// line, who watched it, the round buttons and Search Sources, all in glass; under a hairline, the story.
    private func wideIdentity(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    HeroLeadingLogo(name: ContentText.display(details?.name ?? item.name), logo: details?.logo,
                                    box: CGSize(width: min(380, width * 0.42), height: 130))
                        .id(details?.logo)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleCopy() }
                        .overlay(alignment: .topLeading) { copyTitleButton.offset(y: -36) }
                        .accessibilityAction(named: L10n.text("Copy Title")) { copyTitle() }
                        .padding(.bottom, 4)
                    Text(metadata).font(.system(size: 15, weight: .semibold))
                    ratings(size: 16)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                // Who watched it goes above the buttons where one line has no room for both.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { AudienceRow(item: followItem); wideActions }
                    VStack(alignment: .trailing, spacing: 12) { AudienceRow(item: followItem); wideActions }
                }
            }
            if !overview.isEmpty || airing != nil {
                Rectangle().fill((dark ? Color.white : Color.black).opacity(0.18)).frame(height: 1)
                HStack(alignment: .top, spacing: 24) {
                    if !overview.isEmpty {
                        Button { overviewShown = true } label: {
                            Text(overview).font(.system(size: 15)).lineSpacing(3).lineLimit(3).opacity(0.9)
                                .multilineTextAlignment(.leading).frame(maxWidth: 760, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("discover.detail.overview")
                    }
                    Spacer(minLength: 0)
                    if let airing {
                        DiscoverAirCalendarRow(schedule: airing, inset: 0) { DiscoverFollowing.present { airCalendarShown = true } }
                            .frame(width: min(300, width * 0.36))
                    }
                }
            }
            if model.loading, details == nil { ProgressView().padding(.vertical, 6) }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
    }

    private var wideActions: some View {
        HStack(spacing: 12) { actionButtons; sourceButton }
            .fixedSize()
            .environment(\.discoverCompactActions, true)
    }
    #endif

    private func identity(width: CGFloat) -> some View {
        let pad = Self.isWide(width)
        return VStack(spacing: pad ? 18 : 16) {
            Color.clear.frame(height: artRoom(width))
            titleLogo(width)
            factsLine(pad)
            titleActions(sourceWidth: pad ? 320 : nil)
            overviewButton(pad)
            ratings(size: 15)
            // Who watched it: the latest faces, opening the Audience page.
            AudienceRow(item: followItem)
            if model.loading, details == nil { ProgressView().padding(10) }
        }
        .padding(.horizontal, 20).padding(.bottom, 0)
    }

    /// The room the picture has over the title.
    private func artRoom(_ width: CGFloat) -> CGFloat { width < 600 ? width * 0.95 : width * (Self.isWide(width) ? 0.42 : 0.25) }
    private func titleLogo(_ width: CGFloat) -> some View {
        Group {
            if let logo = details?.logo {
                TMDBArtwork(url: logo, maxPixels: 1000, fill: false)
                    .frame(width: min(width * 0.82, 440), height: 116)
                    .accessibilityLabel(details?.name ?? item.name)
            } else {
                Text(ContentText.display(details?.name ?? item.name)).font(.system(size: 38, weight: .semibold))
                    .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
                    .frame(minHeight: 70)
            }
        }
        #if !os(tvOS)
        .contentShape(Rectangle())
        .onTapGesture { toggleCopy() }
        .overlay(alignment: .top) { copyTitleButton.offset(y: -14) }
        .accessibilityAction(named: L10n.text("Copy Title")) { copyTitle() }
        #endif
    }
    private func factsLine(_ pad: Bool) -> some View {
        Text(metadata).font(.system(size: pad ? 15 : 13)).multilineTextAlignment(.center).opacity(0.88)
    }
    private func overviewButton(_ pad: Bool) -> some View {
        Button { overviewShown = true } label: {
            Text(overview).font(.system(size: pad ? 15 : 12)).lineSpacing(pad ? 3 : 0).lineLimit(pad ? 4 : 3)
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("discover.detail.overview")
    }
    #if !os(tvOS)
    private func tmdbLink(_ details: TMDBMatch.Details) -> some View {
        Link(destination: details.link) { Label(L10n.text("View on TMDB"), systemImage: "arrow.up.right.square") }
            .font(.footnote).frame(maxWidth: .infinity).padding(.vertical, 15)
    }
    #endif

    /// With both Follow and Favorite, give Search Sources its own line when the buttons would squeeze it out.
    private func titleActions(sourceWidth: CGFloat? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sourceButton.frame(maxWidth: sourceWidth); actionButtons }
            VStack(spacing: 12) {
                sourceButton.frame(maxWidth: sourceWidth)
                HStack(spacing: 12) { actionButtons }
            }
        }
    }

    /// The round buttons beside Search Sources.
    @ViewBuilder private var actionButtons: some View {
        if let trailer = details?.trailer, trailer.site == "IMDb" {
            Button { trailerShown = true } label: {
                Image(systemName: "play.rectangle").modifier(DiscoverRoundPlate(size: 21, weight: .regular))
                    .glassSurface(.regular, in: Circle())
            }.buttonStyle(.plain).accessibilityLabel(L10n.text("Trailer"))
                .accessibilityIdentifier("discover.detail.playTrailer")
        }
        watchTogetherButton
        // Write a note about it: the Recommend page, one tap from the title (the Share menu has it too, which is where a
        // phone finds it when a trailer takes the room beside Play).
        if AccountStore.shared.signedIn, compactActions || Self.roomy || details?.trailer?.site != "IMDb" {
            Button { recommendShown = true } label: {
                Image(systemName: "quote.bubble").modifier(DiscoverRoundPlate())
                    .glassSurface(.regular, in: Circle())
            }.buttonStyle(.plain).help(L10n.text("Recommend")).accessibilityLabel(L10n.text("Recommend"))
                .accessibilityIdentifier("discover.detail.recommendButton")
        }
        if item.mediaType == .tv { DiscoverFollowButton(item: followedCard) }
        DiscoverFavoriteButton(item: followedCard)
    }

    private static var roomy: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }
    /// A room for this title: friends join by link, and everyone plays it from their own sources.
    private var watchTogetherButton: some View {
        Button { watchTogether() } label: {
            Image(systemName: watchTogetherSymbol).modifier(DiscoverRoundPlate(size: 19))
                .glassSurface(.regular, in: Circle())
        }.buttonStyle(.plain).help(L10n.text("Watch Together")).accessibilityLabel(L10n.text("Watch Together"))
            .accessibilityIdentifier("discover.detail.watchTogether")
    }
    private func watchTogether() { WatchTogether.shared.open(WatchTitle(followItem, details: details, season: seasonNumber), copy: nil, store: store) }

    #if !os(tvOS)
    private var plainTitle: String {
        let name = details?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ContentText.display(name.isEmpty ? item.name : name)
    }

    /// A small pill over the title, there only after the title is tapped.
    @ViewBuilder private var copyTitleButton: some View {
        if copyShown {
            Button { copyTitle() } label: {
                Label(titleCopied ? L10n.text("Copied") : L10n.text("Copy Title"),
                      systemImage: titleCopied ? "checkmark" : "doc.on.doc")
                    .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                    .glassSurface(.regular, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("discover.detail.copyTitle")
            .transition(.opacity)
        }
    }

    private func scheduleHide(after seconds: Double) {
        copyReset?.cancel()
        copyReset = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { copyShown = false; titleCopied = false }
        }
    }

    private func toggleCopy() {
        if copyShown { copyReset?.cancel(); withAnimation(.easeOut(duration: 0.25)) { copyShown = false; titleCopied = false } }
        else { withAnimation(.easeOut(duration: 0.2)) { copyShown = true }; scheduleHide(after: 4) }
    }

    private func copyTitle() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plainTitle, forType: .string)
        #else
        UIPasteboard.general.string = plainTitle
        #endif
        withAnimation { copyShown = true; titleCopied = true }
        scheduleHide(after: 1.5)
    }
    #endif

    /// The title's scores as logo badges on one line (`RatingBadgeRow`): Douban's (the picked season's), then the other
    /// sites' that came with TMDB's details. A Douban score matched to the wrong title is put right from its menu (#2898).
    @ViewBuilder
    private func ratings(size: CGFloat) -> some View {
        let doubanScore = displayedDoubanScore
        let values = RatingValue.all(tmdb: details.map { $0.voteCount >= 10 ? $0.rating : nil } ?? item.tmdbScore, douban: doubanScore, external: details?.ratings ?? item.ratings)
        HStack(spacing: size * 0.6) {
            RatingBadgeRow(values: values, size: size)
                .environment(\.ratingLinkContext, ratingLinkContext)
                .accessibilityIdentifier(doubanScore == nil ? "rating.\(item.key)" : "rating.douban.\(item.key)")
                #if !os(tvOS)
                .contextMenu {
                    if doubanScore != nil { Button(L10n.text("Match Douban Title"), menuIcon: "link") { editingDouban = true } }
                }
                #endif
            // A match with too few ratings has no score (#2901): the page showed nothing different
            // after matching, only the same link button. Show the matched title, so the match is visible.
            if doubanScore == nil, let manualDouban, manualDouban.key == doubanChoiceKey {
                Text(L10n.text("Douban: %@", manualDouban.match.title))
                    .font(.system(size: size * 0.92, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            #if !os(tvOS)
            // A bare link glyph right after the scores reads as a link to Douban, but it opens the manual
            // matcher (#2898). Show it only while the score still needs to be matched: once a score is
            // shown keep the button for a match the viewer made, so it can still be changed; an automatic match is
            // corrected from the scores' context menu.
            if doubanScore == nil || DoubanRating.chosenSubject(for: doubanChoiceKey) != nil {
                Button { editingDouban = true } label: { Image(systemName: "link").font(.system(size: size * 0.85)) }
                    .accessibilityLabel(L10n.text("Match Douban Title"))
                    .accessibilityIdentifier("discover.douban.match")
            }
            #endif
        }
    }

    private var metadata: String {
        var values = [details?.date ?? item.year.map(String.init) ?? ""]
        if let details {
            values += [countries(details), details.genres.prefix(2).joined(separator: " / ")]
            if let runtime = details.runtime, runtime > 0 { values.append("\(Int(runtime)) " + L10n.text("min")) }
        } else { values.append(item.genreNames) }
        return values.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The most recent unfinished watch for this title, if any. Continue Playing takes the place of Search Sources,
    /// which the page already does on its own, and carries on where the viewer stopped. iPhone only.
    /// From visible history only (#2202): a hidden source's entry for this title must not offer to carry on.
    #if os(iOS)
    private var resumeEntry: PlaybackHistoryEntry? {
        let name = item.name
        return store.visibleHistory
            .filter { !$0.completed }
            // The same name only: a name inside another ("家" in "一家人", a first season in its sequel's "… 第二季") would
            // carry on with a different title. Without one, Search Sources finds it.
            .filter {
                $0.context.videoName.trimmingCharacters(in: .whitespaces)
                    .compare(name.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            }
            .max(by: { $0.updatedAt < $1.updatedAt })
    }
    #endif

    /// The page's main button: Continue Playing where the viewer left off, else Play once the page's own
    /// search has a match with episodes to play (#6941, #4597) — that search already found the source, so
    /// the button no longer sends the viewer to search for it again. Until then it is Search Sources.
    @ViewBuilder private var sourceButton: some View {
        #if os(iOS)
        if let entry = resumeEntry { continueButton(entry) }
        else if embedPlay.canPlay { playButton }
        else { searchButton }
        #else
        if embedPlay.canPlay { playButton } else { searchButton }
        #endif
    }

    /// Play, or Continue on the matched source, starting where the embedded episode list would.
    private var playButton: some View {
        Button { embedPlay.play() } label: {
            Label(L10n.text(embedPlay.continues ? "Continue" : "Play"), systemImage: "play.fill")
                .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                .modifier(DiscoverSourcePlate(dark: dark))
        }.buttonStyle(.plain).accessibilityIdentifier("discover.play")
    }

    /// In a catalog episode's sheet the button keeps its old job: the headline Play may start another
    /// episode than the one the sheet is about.
    @ViewBuilder private var episodeSheetButton: some View {
        #if os(iOS)
        if let entry = resumeEntry { continueButton(entry) } else { searchButton }
        #else
        searchButton
        #endif
    }

    #if os(iOS)
    private func continueButton(_ entry: PlaybackHistoryEntry) -> some View {
        Button {
            store.resume(entry)
        } label: {
            VStack(spacing: 3) {
                Label(L10n.text("Continue Playing"), systemImage: "play.fill")
                    .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                Text(HistoryFormat.status(entry)).font(.system(size: 12)).lineLimit(1).opacity(0.8)
            }
            .modifier(DiscoverSourcePlate(dark: dark))
        }
        .buttonStyle(.plain).accessibilityIdentifier("discover.continuePlaying")
    }
    #endif

    private var searchButton: some View {
        Button {
            episode = nil
            if store.subscription == nil { store.section = .settings }
            else if searchesHere { startSources(manual: true) }
            else { store.searchVideos(searchName, preferredYear: followItem.year) }
        } label: {
            // One line in every language: the round buttons beside it leave it room; shrinking a little is the last resort.
            Label(L10n.text(findSourcesTitle), systemImage: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                .modifier(DiscoverSourcePlate(dark: dark))
        }.buttonStyle(.plain).accessibilityIdentifier("discover.findSources")
    }

    /// The title's sources start searching when the page shows, with a subscription to search, and pause when it goes
    /// or a video plays over it.
    /// A page opened with only the title's id (a link) has no name to search for until its details are in.
    private func startSources(manual: Bool = false) {
        guard onScreen, store.playing == nil else { return }
        // With automatic search off, the sources wait until Search Sources is tapped (#6742). A search already
        // started on this page carries on as before.
        guard autoSearchesSources || manual || sources != nil else { return }
        guard store.subscription != nil else {
            stopSources()
            sources = nil
            return
        }
        let work = followItem
        guard !work.name.isEmpty else { return }
        let model = DiscoverSources.of(work, name: doubanSearchName)
        if sources !== model { sources?.stop(); sources = model }
        model.start(store)
        // The details may already be in (a page reopened): match on TMDB's other names too (#2608).
        if let names = details?.otherNames { model.addNames(names) }
    }
    private func stopSources() {
        sources?.stop()
    }

    /// The match whose episodes show, as `DiscoverSourceEpisodes` works it out: the chosen one, or
    /// the chosen season's once the search has finished.
    private var currentSourceMatch: SourceTitleMatch.Candidate? {
        guard let sources else { return nil }
        return SourceTitleMatch.pick(matches: sources.matches, chosen: sources.chosen, season: seasonNumber,
                                     finished: sources.finished, pickedByViewer: sources.pickedByViewer)
    }

    /// The season the match found it to be: also one a source numbers with a bare number (种地吧 3, #7865).
    private static func season(of match: SourceTitleMatch.Candidate) -> Int {
        match.laterSeason ?? SeasonTitles.parse(match.video.name).season ?? 1
    }

    @ViewBuilder private var sourcePicker: some View {
        if let sources {
            DiscoverSourcePicker(sources: sources, selected: currentSourceMatch, searchName: searchName) { match in
                // Picking a source keeps the season being looked at when that source has it, or holds the
                // series as a whole: the two choices coexist instead of undoing each other (#10089).
                if let seasonNumber, Self.season(of: match) != seasonNumber,
                   let same = sources.matches.first(where: { $0.site.key == match.site.key && Self.season(of: $0) == seasonNumber }) {
                    sources.choose(same, byViewer: true)
                } else {
                    sources.choose(match, byViewer: true)
                    if !SourceTitleMatch.isWholeSeries(match) { seasonNumber = Self.season(of: match) }
                }
            }
            .environment(store)
        }
    }

    /// The air calendar leads the episodes, unless it stands beside the story (`wideIdentity`).
    @ViewBuilder private func discoverEpisodes(showsCalendar: Bool = true) -> some View {
        #if !os(tvOS)
        if showsCalendar, let airing {
            DiscoverAirCalendarRow(schedule: airing) { DiscoverFollowing.present { airCalendarShown = true } }
        }
        #endif
        if let sources {
            DiscoverSourceEpisodes(sources: sources, item: followItem, searchName: searchName, appColorScheme: appColorScheme, selectedSeason: $seasonNumber, changing: $changingSources, play: embedPlay,
                                   seasonControl: { number in seasons.isEmpty ? nil : AnyView(catalogSeasonMenu(number)) }) { number in
                if number == nil || number == catalogSeason {
                    catalogEpisodes(showsSeasonControl: number == nil)
                }
            }
        } else {
            // With automatic search off, the search waits here behind Search Sources, where its results will show:
            // the button at the top may be Continue Playing instead (#6742).
            if !autoSearchesSources, store.subscription != nil, !followItem.name.isEmpty {
                waitingForSearch
            } else {
                catalogEpisodes()
            }
        }
    }

    /// The page's main button already searches the sources in this state, unless Continue Playing or Play
    /// took its place: then this section's own button is the only way to start the search (#8619).
    private var topButtonSearchesSources: Bool {
        #if os(iOS)
        resumeEntry == nil && !embedPlay.canPlay
        #else
        !embedPlay.canPlay
        #endif
    }

    private var waitingForSearch: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("Episodes")).font(.title3.weight(.semibold))
                if !topButtonSearchesSources {
                    Button { startSources(manual: true) } label: {
                        Label(L10n.text("Search Sources"), systemImage: "magnifyingglass")
                    }
                    #if os(tvOS)
                    .glassPill()
                    #else
                    .controlButton()
                    #endif
                    .accessibilityIdentifier("discover.sources.start")
                }
            }
            .padding(.horizontal, episodesInset)
            catalogEpisodes()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var episodesInset: CGFloat {
        #if os(tvOS)
        DiscoverLayout.gutter
        #else
        20
        #endif
    }

    @ViewBuilder private func catalogSeasonMenu(_ current: Int?) -> some View {
        let title = seasons.first { $0.number == current }?.name ?? L10n.text("Seasons")
        #if os(macOS)
        DiscoverMacSeasonButton(title: title, seasons: seasons, current: current, appColorScheme: appColorScheme) { seasonNumber = $0 }
            .accessibilityIdentifier("discover.detail.season")
        #elseif os(iOS)
        Button { seasonsShown = true } label: {
            EpisodeDropdownLabel(title: title).fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("discover.detail.season")
        #else
        Menu {
            ForEach(seasons, id: \.number) { value in
                Button { seasonNumber = value.number } label: {
                    if current == value.number { Label(value.name, menuIcon: "checkmark") } else { Text(value.name) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
        }
        .menuStyle(.button).buttonStyle(DiscoverTVChipStyle(active: false))
        .accessibilityIdentifier("discover.detail.season")
        #endif
    }

    @ViewBuilder private func catalogEpisodes(showsSeasonControl: Bool = true) -> some View {
        if !seasons.isEmpty {
            #if os(tvOS)
            tvEpisodes(showsSeasonControl: showsSeasonControl)
            #else
            episodes(showsSeasonControl: showsSeasonControl)
            #endif
        }
    }

    private func episodes(showsSeasonControl: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsSeasonControl { catalogSeasonMenu(catalogSeason).padding(.horizontal, 20) }
            if loadingSeason { ProgressView().frame(maxWidth: .infinity).frame(height: 120) }
            else if let seasonFailure { DiscoverLoadFailure(error: seasonFailure) { seasonAttempt += 1 }.padding(.horizontal, 20) }
            else if let season {
                DiscoverRail(arrowCenter: 73) {
                    LazyHStack(alignment: .top, spacing: 13) {
                        ForEach(season.episodes, id: \.number) { value in
                            DiscoverButton { episode = DiscoverEpisode(value: value) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    PosterImage(url: value.still ?? details?.backdrop).frame(width: 260, height: 146.25)
                                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                        .overlay(alignment: .bottomTrailing) {
                                            if let runtime = value.runtime { Text("\(Int(runtime)) " + L10n.text("min")).font(.caption2).padding(5).background(.black.opacity(0.55), in: Capsule()).padding(8).foregroundStyle(.white) }
                                        }
                                    Text("\(value.number). \(value.name)").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    Text(value.overview).font(.system(size: 12)).lineLimit(2).opacity(0.65)
                                }.frame(width: 260, alignment: .leading)
                            }.buttonStyle(.plain).accessibilityIdentifier("discover.detail.episode.\(value.number)")
                        }
                    }.padding(.horizontal, 20)
                }
            }
        }
    }

    private func people(_ people: [TMDBMatch.Person], title: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(title)
            DiscoverRail(arrowCenter: 41.5) {
                LazyHStack(alignment: .top, spacing: 13) {
                    ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                        if let id = person.id {
                            RouteLink { DiscoverPersonView(id: id, name: person.name, profile: person.profile) } label: { personCard(person) }
                                .buttonStyle(.plain).accessibilityIdentifier("discover.detail.person.\(id)")
                        } else { personCard(person) }
                    }
                }.padding(.horizontal, 20)
            }
        }
    }

    private func personCard(_ person: TMDBMatch.Person) -> some View {
        VStack(spacing: 7) {
            PosterImage(url: person.profile, symbol: "person.fill").frame(width: 83, height: 83).clipShape(Circle())
            VStack(spacing: 2) {
                Text(person.name).font(.system(size: 13)).lineLimit(1)
                if let role = person.role { Text(role).font(.system(size: 11)).lineLimit(1).opacity(0.55) }
            }
        }.frame(width: 99)
    }

    private func studioRail(_ studios: [TMDBMatch.Studio]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("Studios & Networks"))
            DiscoverRail {
                HStack(spacing: 13) {
                    ForEach(Array(studios.enumerated()), id: \.offset) { _, studio in
                        if let id = studio.id {
                            RouteLink { DiscoverBrowseView(title: studio.name, filter: .studio(id, type: studio.kind == "network" ? .tv : .movie), logo: studio.logo) } label: { studioCard(studio) }
                                .buttonStyle(.plain).accessibilityIdentifier("discover.detail.studio.\(id)")
                        } else { studioCard(studio) }
                    }
                }.padding(.horizontal, 20)
            }
        }
    }

    private func studioCard(_ studio: TMDBMatch.Studio) -> some View {
        VStack(spacing: 10) {
            LogoImage(url: MetadataProxy.route(studio.logo), pixels: 320) { Image(systemName: "film.stack") }
                .frame(width: 100, height: 44)
            Text(studio.name).font(.system(size: 11)).lineLimit(1)
        }.padding(15).frame(width: 145).background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func genreRail(_ details: TMDBMatch.Details) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("Genres"))
            DiscoverRail {
                HStack(spacing: 10) {
                    if let genres = details.genreItems, !genres.isEmpty {
                        ForEach(genres) { genre in
                            RouteLink { DiscoverBrowseView(title: genre.name, filter: .genre(genre.id, type: item.mediaType)) } label: { genreChip(genre.name) }
                                .buttonStyle(.plain).accessibilityIdentifier("discover.detail.genre.\(genre.id)")
                        }
                    } else {
                        ForEach(details.genres, id: \.self) { genreChip($0) }
                    }
                }.padding(.horizontal, 20)
            }
        }
    }
    private func genreChip(_ name: String) -> some View {
        Text(name).font(.system(size: 14, weight: .medium)).padding(.horizontal, 20).padding(.vertical, 12)
            .background(.primary.opacity(0.08), in: Capsule())
    }

    private func stillRail(_ images: [URL]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("Stills"))
            DiscoverRail(arrowCenter: 73) {
                LazyHStack(spacing: 13) {
                    ForEach(Array(images.enumerated()), id: \.offset) { index, url in
                        DiscoverButton { still = DiscoverStill(urls: images, index: index) } label: {
                            PosterImage(url: url).frame(width: 260, height: 146.25).clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }.buttonStyle(.plain).accessibilityIdentifier("discover.detail.still")
                    }
                }.padding(.horizontal, 20)
            }
        }
    }

    private func trailerCard(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("Trailer"))
            Button { trailerShown = true } label: {
                PosterImage(url: details?.backdrop ?? item.backdrop).frame(width: wide ? 420 : nil, height: wide ? 236 : 210)
                    .overlay { Image(systemName: "play.fill").font(.system(size: 28)).frame(width: 64, height: 64).glassSurface(.regular, in: Circle()) }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }.buttonStyle(.plain).padding(.horizontal, 20).accessibilityIdentifier("discover.detail.trailer")
        }
    }

    private func facts(_ details: TMDBMatch.Details, columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("Information"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: columns), alignment: .leading, spacing: 18) {
                fact(L10n.text("Original Title"), details.originalName)
                fact(L10n.text("Release Date"), details.date ?? "—")
                fact(L10n.text("Country / Region"), countries(details))
                fact(L10n.text("Status"), details.status.map { L10n.text($0) } ?? "—")
                if !details.crew.isEmpty { fact(L10n.text("Crew"), details.crew.map(\.name).joined(separator: " / ")) }
            }.padding(18).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 20)
        }
    }
    private func fact(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11)).opacity(0.55)
            Text(value).font(.system(size: 14)).lineLimit(3)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func related(_ items: [TMDBMatch.Candidate]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading(L10n.text("You May Like"))
            DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                    ForEach(items, id: \.key) { candidate in
                        RouteLink { DiscoverDetailView(item: candidate.catalogItem) } label: { DiscoverTile(item: candidate.catalogItem).frame(width: DiscoverLayout.posterWidth) }.tmdbCardButton()
                    }
                }.padding(.horizontal, 20)
            }
        }
    }
    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 19, weight: .semibold)).padding(.horizontal, 20)
    }
    private func countries(_ details: TMDBMatch.Details) -> String {
        let locale = Locale(identifier: TMDBMatch.language)
        return details.countries.map { locale.localizedString(forRegionCode: $0) ?? $0 }.joined(separator: " / ")
    }
    /// The page's details with what the list it came from had, for following the series.
    private var followItem: TMDBCatalog.Item {
        guard let details else { return item }
        return TMDBCatalog.Item(id: item.id, mediaType: item.mediaType, name: details.name.isEmpty ? item.name : details.name,
                                originalName: details.originalName, year: details.year ?? item.year,
                                overview: details.overview.isEmpty ? item.overview : details.overview,
                                // The show's poster is very often season one's; when a later season is selected,
                                // keep its own artwork on the followed card (#3271).
                                poster: season?.poster ?? details.poster ?? item.poster,
                                backdrop: details.backdrop ?? item.backdrop,
                                rating: details.rating ?? item.rating, genreIDs: item.genreIDs, date: details.date ?? item.date)
    }

    /// The air calendar, for a series still airing or followed: one more request for its latest season, kept 12 hours.
    private func loadAiring() async {
        guard let details, details.mediaType == .tv else { return }
        let current = ["Returning Series", "In Production", "Planned", "Pilot"].contains(details.status ?? "")
        guard current || store.followedShows.contains(details.id) else { airing = nil; return }
        let value = await AirSchedules.shared.schedule(details.id, details: details)
        guard !Task.isCancelled else { return }
        airing = value?.isAiring(today: DiscoverFollowing.today) == true ? value : nil
        #if DEBUG
        // QA: -qaAirCalendar 1 opens the air calendar once it loads.
        if airing != nil, UserDefaults.standard.bool(forKey: "qaAirCalendar") { DiscoverFollowing.present { airCalendarShown = true } }
        #endif
    }

    private func retryFailedLoads() {
        guard model.failed || seasonFailed, Date().timeIntervalSince(lastQuietRetry) >= 30 else { return }
        lastQuietRetry = Date()
        if model.failed { quietDetailsRetry = true; detailsAttempt += 1 }
        if seasonFailed { quietSeasonRetry = true; seasonAttempt += 1 }
    }

    private func loadSeason() async {
        let quiet = quietSeasonRetry
        quietSeasonRetry = false
        guard let number = catalogSeason else { return }
        if !quiet { loadingSeason = true; seasonFailure = nil; season = nil }
        defer { if !Task.isCancelled { loadingSeason = false } }
        do {
            // A dropped connection or a busy server is tried again by itself before the row offers Try Again.
            let value = try await TransientRetry.retrying { try await TMDBMatch.details(item.mediaType, id: item.id, season: number) }
            if !Task.isCancelled { season = value.season; seasonFailure = nil }
        } catch { if !Task.isCancelled { seasonFailure = error } }
    }
}

/// Why the details or a season didn't load, and Try Again where that can help: not once today's requests are used up.
private struct DiscoverLoadFailure: View {
    let error: Error
    let retry: () -> Void

    var body: some View {
        let resetsAt = (error as? TMDBMatch.Failure)?.resetsAt.flatMap { $0 > Date() ? $0 : nil }
        VStack(alignment: .leading, spacing: 10) {
            Text(message(resetsAt)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if resetsAt == nil { Button(L10n.text("Try Again"), action: retry) }
        }
    }

    private func message(_ resetsAt: Date?) -> String {
        if let resetsAt {
            return String(format: L10n.text("Too many title details were requested from your network today. They load again after %@."),
                          resetsAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return L10n.text("No internet connection. Check your network and try again.")
        }
        return L10n.text("Couldn't load this title's details.")
    }
}

/// What restarts one of the page's loads: what it loads, and how many times the viewer (or coming back) asked again.
private struct DiscoverLoadAttempt<Key: Hashable>: Hashable {
    let key: Key
    let attempt: Int
}

@MainActor @Observable private final class DiscoverDetailModel {
    var details: TMDBMatch.Details?
    var paint: DiscoverPaint?
    var loading = true
    var failure: Error?
    var failed: Bool { failure != nil }
    var scrollY: CGFloat = 0
    /// The notes people wrote on the title (App/DiscoverTitleNotes.swift), asked for alongside its details.
    let notes = TitleNotesModel()
    @ObservationIgnored private var notesLoad: Task<Void, Never>?
    /// `quiet`: the page's own retry of a failed load. The page stays as it is, Try Again included, until it succeeds.
    func load(_ item: TMDBCatalog.Item, quiet: Bool = false) async {
        if !quiet {
            details = nil; paint = nil; fallbackPainted = nil
            notesLoad?.cancel()
            notesLoad = Task { [notes] in await notes.load(item.key) }
            loading = true; failure = nil
        }
        defer { if !quiet { loading = false } }
        do {
            // A dropped connection or a busy server is tried again by itself (twice, within a few seconds) before the
            // page offers Try Again: one hiccup left a whole page without its backdrop, logo and stills.
            let value = try await TransientRetry.retrying { try await TMDBMatch.details(item.mediaType, id: item.id, season: nil) }
            guard !Task.isCancelled else { return }
            details = value; failure = nil
            await paintCover(value, item)
        } catch { if !Task.isCancelled { failure = error } }
    }

    /// An iPad's and the Mac's cover area is wide: it takes the landscape backdrop, as Discover's hero does, where the poster showed only
    /// a strip of its middle.
    @ObservationIgnored private var wide = false
    @ObservationIgnored private var painted: (item: TMDBCatalog.Item, wide: Bool)?
    /// The Douban cover standing in for a missing one (#10806), so a changed match can replace it while a
    /// cover of the title's own cannot be painted over by it.
    @ObservationIgnored private var fallbackPainted: URL?
    /// The cover area is this shape now: a cover chosen for the other one is replaced.
    func fit(wide: Bool) async {
        self.wide = wide
        guard let details, let painted, painted.wide != wide else { return }
        await paintCover(details, painted.item)
    }

    private func paintCover(_ value: TMDBMatch.Details, _ item: TMDBCatalog.Item) async {
        let wide = wide
        painted = (item, wide)
        let posters = [value.heroPoster, item.poster, value.poster]
        // A cover that fails to load must not leave the page black: try each in order, as Discover's hero does
        // (#4564), skipping repeats so a failed URL isn't fetched twice.
        var seen = Set<URL>()
        for url in (wide ? [value.backdrop, item.backdrop] + posters : posters + [value.backdrop]).compactMap({ $0 }) where seen.insert(url).inserted {
            let cover = await DiscoverPainter.shared.paint(url)
            // Turned meanwhile: the other shape's cover is on its way.
            guard !Task.isCancelled, self.wide == wide else { return }
            if let cover { paint = cover; fallbackPainted = nil; break }
        }
    }

    /// Douban's cover for a title with none of its own (#10806): painted only while the page has no cover
    /// yet, or the cover it has is an earlier Douban one. A cover of the title's own, whenever it arrives,
    /// paints over it in `paintCover` and clears the marker, so this can never replace it afterwards.
    func paintFallback(_ url: URL) async {
        guard paint == nil || fallbackPainted != nil, fallbackPainted != url else { return }
        let cover = await DiscoverPainter.shared.paint(url)
        guard !Task.isCancelled, paint == nil || fallbackPainted != nil else { return }
        if let cover { paint = cover; fallbackPainted = url }
    }
}

#if os(macOS)
private struct DiscoverMacSeasonButton: View {
    let title: String
    let seasons: [TMDBMatch.SeasonSummary]
    let current: Int?
    let appColorScheme: ColorScheme
    let choose: (Int) -> Void
    @State private var showingSeasons = false

    var body: some View {
        Button { showingSeasons.toggle() } label: {
            EpisodeDropdownLabel(title: title).fixedSize()
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showingSeasons) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(seasons, id: \.number) { season in
                        Button {
                            showingSeasons = false
                            choose(season.number)
                        } label: {
                            HStack(spacing: 8) {
                                Text(season.name)
                                Spacer(minLength: 12)
                                if season.number == current { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .padding(.horizontal, 10).frame(minHeight: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(season.number == current ? .isSelected : [])
                    }
                }
                .padding(8)
            }
            .frame(width: 210, height: CGFloat(min(seasons.count, 8)) * 34 + 12)
            .foregroundStyle(.primary)
            .preferredColorScheme(appColorScheme)
        }
    }
}
#endif

#if os(iOS)
/// Season list for Discover's detail page (#2464): a SwiftUI Menu eagerly instantiates every season on each update
/// and dismisses or resets back to the first season while scrolling long series such as 百家讲坛 (500+ seasons) or
/// when source search updates the section underneath. A List sheet virtualizes rows and stays open across updates.
private struct DiscoverSeasonPicker: View {
    let seasons: [TMDBMatch.SeasonSummary]
    let current: Int?
    let choose: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(seasons, id: \.number) { season in
                    let selected = season.number == current
                    Button {
                        choose(season.number)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(season.name)
                                    .font(.body)
                                let detail = Self.detail(for: season)
                                if !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Brand.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(season.number)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("discover.detail.season.\(season.number)")
                }
                .listStyle(.insetGrouped)
                .task {
                    if let current, current != seasons.first?.number, seasons.contains(where: { $0.number == current }) {
                        proxy.scrollTo(current, anchor: .center)
                    }
                }
            }
            .navigationTitle(L10n.text("Seasons"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .foregroundStyle(.primary)
        .tint(.accentColor)
        .presentationDetents(seasons.count > 12 ? [.large] : [.medium, .large])
        .presentationBackground(Color.groupedBackground(colorScheme))
    }

    private static func detail(for season: TMDBMatch.SeasonSummary) -> String {
        var parts: [String] = []
        if let year = season.year { parts.append(String(year)) }
        if season.episodeCount > 0 { parts.append(L10n.text("%@ Episodes", String(season.episodeCount))) }
        return parts.joined(separator: " · ")
    }
}
#endif

// MARK: The title on the viewer's sources

/// Discover's title page looks for its title on the viewer's sources with a search of its own: the Search tab's
/// results, history and tab stay as they were. The best match's episodes show on the page, the other matches under
/// Change Source. One per title for the session, so coming back to a title doesn't search again.
@MainActor @Observable final class DiscoverSources {
    let search: SearchModel
    private let context: TitleSearchOverride.Context
    private static var current: TitleSearchOverride.Context { .init(profile: Profiles.shared.currentID) }
    var isCurrent: Bool { context == Self.current }
    /// The results that are the title, best first (`SourceTitleMatch.ranked`).
    private(set) var matches: [SourceTitleMatch.Candidate] = []
    /// The one whose episodes show: the best match, or the one chosen under Change Source.
    private(set) var chosen: SourceTitleMatch.Candidate?
    /// The viewer picked `chosen` under Change Source themselves, rather than the page settling on the best
    /// match: their source then stands while they change season (#10089).
    private(set) var pickedByViewer = false
    /// Every source asked has answered.
    private(set) var finished = false
    /// Explicitly stopped by the viewer, unlike suspending a search when leaving its page.
    private(set) var userStopped = false
    /// The name the title is searched by when the viewer set no keyword for it (#8141).
    @ObservationIgnored private let name: String
    /// The title's own id, which its season and source are kept under (#4726), and the source kept there.
    private let titleKey: String
    @ObservationIgnored private var rememberedSource: String?
    /// The remembered source is among the sources this search asks, and whether it has answered (#5853).
    @ObservationIgnored private var rememberedAsked = false
    @ObservationIgnored private var answeredSources: Set<String> = []
    @ObservationIgnored private var graceExpired = false
    /// The subscription being searched, for the sources the first search left out.
    @ObservationIgnored private var subscribed: Subscription?
    @ObservationIgnored private var wanted: SourceTitleMatch.Wanted
    /// The names the page matches results by (#2744), and TMDB's other names once its details came (#2608): the viewer's
    /// keyword is matched as one more, never instead of them.
    @ObservationIgnored private let ownNames: [String]
    @ObservationIgnored private var otherNames: [String] = []
    @ObservationIgnored private let year: Int?
    @ObservationIgnored private let numberedSeasons: Bool
    /// The title's kind, so a film and a series of one name don't mix their copies (#4770).
    @ObservationIgnored private let kind: SourceTitleMatch.Kind
    /// The keyword and source the running search asks with, so a change to either searches again.
    @ObservationIgnored private var searchedWith: String?
    /// A private reset (nil choice) also overrides the saved value for this session.
    @ObservationIgnored private var unsaved: TitleSearchOverride.Choice?
    @ObservationIgnored private var editedPrivately = false
    /// The viewer's keyword, while the search asks by it; nil when the title's own name is asked.
    private(set) var keyword: String?
    /// The one source the viewer chose to ask, while it is the only one asked.
    private(set) var onlySource: Site?
    /// The group the viewer chose to ask, by its name, while its sources are the only ones asked.
    private(set) var onlyGroup: String?
    /// The viewer chose a source that is no longer among the sources, or a group with none left, so the search is paused.
    private(set) var chosenSourceGone = false
    @ObservationIgnored private var found: [SourceTitleMatch.Candidate] = []
    /// The Watch Now row's order, by source key: the best match comes from the source highest in it.
    @ObservationIgnored private var order: [String: Int] = [:]
    /// Whether that is the viewer's own order, which matches follow more closely (#10777).
    @ObservationIgnored private var followsOwnOrder = false
    @ObservationIgnored private var subscription: String?
    /// Answers still being matched off the main thread.
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var grace: Task<Void, Never>?

    private static var cacheContext: TitleSearchOverride.Context?
    static func discardStaleSearches() {
        guard cacheContext != current else { return }
        for model in kept.values {
            model.stop()
            model.search.reset()
            model.unsaved = nil
        }
        kept.removeAll()
        recent.removeAll()
        cacheContext = current
    }

    private static var kept: [String: DiscoverSources] = [:]
    private static var recent: [String] = []

    /// The title's sources; the last dozen titles opened keep theirs.
    /// `name` is the Douban name the page opened from, when it had one (#2744): the search and the match ask for the
    /// title by it, and TMDB's names are matched too.
    static func of(_ item: TMDBCatalog.Item, name: String? = nil) -> DiscoverSources {
        discardStaleSearches()
        // The name is part of the key: the same title opened from a Douban card and from a TMDB one searches for it
        // by different names, and neither entry's search should answer for the other.
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let douban = (name?.isEmpty == false) ? name : nil
        let key = "\(item.key)|\(douban ?? "")"
        recent.removeAll { $0 == key }
        recent.append(key)
        if let sources = kept[key] { return sources }
        let sources = DiscoverSources(item, name: douban)
        kept[key] = sources
        if recent.count > 12 { kept[recent.removeFirst()] = nil }
        return sources
    }

    private init(_ item: TMDBCatalog.Item, name: String?) {
        context = Self.current
        self.search = context.searchModel()
        let search = name ?? item.name
        self.name = search
        titleKey = item.key
        rememberedSource = TitleChoice.source(for: item.key)
        // Douban's name first, TMDB's kept: a source may list the title under either (#2744).
        ownNames = [search, item.name, item.originalName]
        year = item.year
        numberedSeasons = item.mediaType == .tv
        kind = item.mediaType == .tv ? .series : .movie
        wanted = SourceTitleMatch.Wanted(names: ownNames, year: year, numberedSeasons: numberedSeasons, kind: kind)
    }

    /// The sources the page may ask: the shown ones that take a search, without the listening sources it never asks (#2293).
    static func askable(_ store: Store, _ config: Subscription) -> [Site] {
        store.automaticSites(config).filter { $0.searchable && !AudioSources.isCandidate($0, origin: config.origin) }
    }

    /// What the viewer set for this title in the open profile: this session's while Incognito kept it unsaved.
    var choice: TitleSearchOverride.Choice? {
        guard isCurrent else { return nil }
        if editedPrivately { return unsaved }
        return TitleSearchOverride.choice(for: titleKey, defaults: Profiles.shared.currentDefaults)
    }

    /// The viewer set a keyword or a source for the title, or cleared them: kept in the open profile, or only while
    /// Incognito is on, and the title is searched again with them. False when the keyword is refused.
    @discardableResult func set(keyword text: String, source: TitleSearchOverride.Source?, group: String? = nil, _ store: Store) -> Bool {
        let checked = TitleSearchOverride.keyword(text)
        guard isCurrent, checked != .invalid, source?.isValid != false else { return false }
        if Incognito.shared.remembers {
            guard TitleSearchOverride.set(keyword: text, source: source, group: group, for: titleKey,
                                          defaults: Profiles.shared.currentDefaults) else { return false }
            unsaved = nil
        } else {
            var word: String?
            if case .keyword(let value) = checked { word = value }
            let entry = TitleSearchOverride.Choice(keyword: word, source: source, group: group)
            editedPrivately = true
            unsaved = entry.isEmpty ? nil : entry
        }
        restart(store)
        return true
    }

    /// The page is on screen: the first time it searches; later it carries on a search the page left unfinished.
    func start(_ store: Store) {
        guard isCurrent, let config = store.subscription else { return }
        subscribed = config
        // `rememberedSource` is a match: its source, then its title there. The source last played is asked even when it is further down than the first sources asked (#4925, #4726).
        search.keeping = rememberedSource.map { [TitleChoice.sourceKey(of: $0)] } ?? []
        let identity = "\(config.origin)|\(config.importedAt.timeIntervalSince1970)"
        // The viewer's keyword and source for the title (#8141); with neither, the search is the one it always was.
        let current = self.choice
        let sites = Self.askable(store, config)
        let only = TitleSearchOverride.onlySite(current, in: sites, origin: config.origin)
        let query = TitleSearchOverride.searchKeyword(name, choice: current)
        let asks = current?.source
        // A group of the viewer's own: its sources are the ones asked, as a single chosen source is.
        let folders = store.sourceFolders.folders
        let groupSites = TitleSearchOverride.groupSites(current, in: sites, folders: folders, origin: config.origin)
        let groupKeys = groupSites.map { Set($0.map { SourceFolders.key($0, origin: config.origin) }) }
        let signature = query + "\u{1F}" + (asks.map { $0.origin + "\u{1F}" + $0.key } ?? "")
            + "\u{1F}" + (groupKeys.map { $0.sorted().joined(separator: ",") } ?? "")
        let unavailable = asks != nil && only == nil || groupSites?.isEmpty == true
        let rememberedKey = rememberedSource.map { TitleChoice.sourceKey(of: $0) }
        if let only { rememberedAsked = only.key == rememberedKey }
        else if let groupKeys { rememberedAsked = rememberedKey.map { groupKeys.contains($0) } ?? false }
        else {
            rememberedAsked = sites.contains {
                $0.key == rememberedKey && !store.leftOutOfSearch($0, origin: config.origin)
            }
        }
        if subscription != identity || searchedWith != signature || chosenSourceGone != unavailable {
            subscription = identity
            searchedWith = signature
            generation += 1; pending = 0
            grace?.cancel(); grace = nil
            found = []; matches = []; chosen = nil; pickedByViewer = false; finished = false; userStopped = false
            answeredSources = []; graceExpired = false
            wanted = SourceTitleMatch.Wanted(names: TitleSearchOverride.names(ownNames + otherNames, choice: current),
                                             year: year, numberedSeasons: numberedSeasons, kind: kind)
            search.reset()
        }
        if keyword != current?.keyword { keyword = current?.keyword }
        if onlySource != only { onlySource = only }
        let groupName = current?.group.flatMap { id in folders.first { $0.id == id }?.name }
        if onlyGroup != groupName { onlyGroup = groupName }
        chosenSourceGone = unavailable
        guard !unavailable else { finished = true; return }
        order = Dictionary(store.recommendationSites(config).enumerated().map { ($1.key, $0) }) { first, _ in first }
        followsOwnOrder = store.sourceOrder.enabled
        search.order = store.sourceOrder
        search.onResult = { [weak self] in self?.absorb($0) }
        search.onProgress = { [weak self] in self?.settle() }
        if search.keyword.isEmpty {
            // #4925: on its own the page asks the first 30 sources, 20 seconds each. A source or a group the viewer
            // chose for this title is asked whole: that choice is already the narrowing.
            search.limits = asks == nil && groupKeys == nil ? .discover : nil
            // A title is a film or a series. A listening source's album or chapter with the same name is not
            // it, and its episodes open in the music player, so those sources are not asked (#2293). Sources
            // left out of search aren't asked here either (#1552).
            if let asks {
                // The one source the viewer chose for this title: asked even when Sources to Search leaves it out.
                search.search(query, config: config) { site in !asks.matches(site, origin: config.origin) }
            } else if let groupKeys {
                // The sources of the group chosen for this title, the same way.
                search.search(query, config: config) { site in !groupKeys.contains(SourceFolders.key(site, origin: config.origin)) }
            } else {
                search.search(query, config: config) { [store] site in
                    store.leftOutOfSearch(site, origin: config.origin) || AudioSources.isCandidate(site, origin: config.origin)
                }
            }
            // Answered from the model's own cache, the results are in already.
            for result in search.results { absorb(result) }
        } else if search.suspended && !userStopped {
            search.resumeSuspended(config: config)
        }
        settle()
    }

    /// The Search Range changed: every source is asked again under it, and the source watched stays chosen if it is still
    /// searched and still has the title.
    func restart(_ store: Store) {
        // An automatic fallback is not the viewer's last choice: it must not replace the remembered source (#5853).
        if let chosen, pickedByViewer || rememberedSource == nil
            || TitleChoice.isRemembered(chosen.id, remembered: rememberedSource) {
            rememberedSource = chosen.id
        }
        subscription = nil
        start(store)
    }

    /// The page left: the search pauses (the sources that answered keep their results), and so does the wait to choose.
    func stop() {
        search.suspend()
        grace?.cancel(); grace = nil
    }

    /// Stop asking sources, keeping every answer already received, including answers waiting to be matched.
    func stopByViewer() {
        guard isCurrent, search.busy else { return }
        userStopped = true
        grace?.cancel(); grace = nil
        search.stop()
        settle()
    }

    /// Only an explicit resume (or a changed search range/keyword) starts this search again.
    func resumeByViewer(_ store: Store) {
        guard isCurrent, userStopped, let config = store.subscription else { return }
        userStopped = false
        start(store)
        search.resume(config: config)
        settle()
    }

    func choose(_ candidate: SourceTitleMatch.Candidate, byViewer: Bool = false) {
        grace?.cancel(); grace = nil
        chosen = candidate
        if byViewer { pickedByViewer = true }
        // The source the page played from is the one it opens on next time (#4726). An automatic fallback from
        // another source while the remembered one is slow or failing must not overwrite it (#5853); the
        // viewer's own pick, a first pick, and the same source's new copy all update it.
        if !byViewer, rememberedSource != nil,
           !TitleChoice.isRemembered(candidate.id, remembered: rememberedSource) { return }
        rememberedSource = candidate.id
        if isCurrent, context.session == nil, let config = subscribed,
           Incognito.remembers(.video, origin: candidate.site.origin(or: config.origin), sourceKey: candidate.site.sourceKey) {
            TitleChoice.remember(source: candidate.id, for: titleKey)
        }
    }

    /// The chosen match's details failed to load, or loaded with no episodes: drop it and let `settle()` pick
    /// the next one (#2366, #3524). "Then it stays" is intentional for the success path — this only runs on a
    /// detail-load failure or an empty success, and only while another match is left to try; the last one keeps
    /// its error card and Retry. A source the viewer picked themselves is not dropped either: silently
    /// falling back to the previous source read as Change Source doing nothing (#11766), so their pick
    /// keeps its error card and Retry, and they can pick another source from there.
    func dropFailed(_ candidate: SourceTitleMatch.Candidate) {
        guard chosen?.id == candidate.id, matches.count > 1, !pickedByViewer else { return }
        found.removeAll { $0.id == candidate.id }
        matches.removeAll { $0.id == candidate.id }
        chosen = nil; pickedByViewer = false
        settle()
    }

    /// TMDB's other names for the title arrived with its details: widen the match and re-match the
    /// answers already in, so a source listing it under another name is found (#2608). A match
    /// already showing stays showing; new matches go under Change Source.
    func addNames(_ names: [String]) {
        guard let widened = wanted.widened(with: names) else { return }
        wanted = widened
        otherNames += names
        generation += 1
        pending = 0
        grace?.cancel(); grace = nil; graceExpired = false; answeredSources = []
        found = []; matches = []
        for result in search.results { absorb(result) }
        settle()
    }

    private func absorb(_ result: SearchSourceResult) {
        guard let videos = result.page?.videos, !videos.isEmpty else {
            answeredSources.insert(result.site.key); settle(); return
        }
        let site = result.site, wanted = wanted, generation = generation
        pending += 1
        Task {
            // Normalizing titles (traditional to simplified, widths) runs off the main thread, once per answer.
            let more = await Task.detached(priority: .userInitiated) { SourceTitleMatch.candidates(videos, site: site, wanted: wanted) }.value
            guard generation == self.generation else { return }
            pending -= 1
            answeredSources.insert(site.key)
            if !more.isEmpty {
                found += more
                matches = SourceTitleMatch.ranked(found, sourceOrder: order, followsOwnOrder: followsOwnOrder)
            }
            settle()
        }
    }

    /// The best match shows once nothing can beat it (the title itself, from its year), once every source answered, or
    /// four seconds after the first match, so a slow source doesn't hold the page up. Then it stays: a better match
    /// that comes later goes under Change Source rather than swapping the episodes under the viewer.
    /// The source last played is chosen as soon as it has the title again (#4726).
    private func settle() {
        let done = pending == 0 && (userStopped || (!search.suspended && search.completed >= search.total))
        // None of the first sources has the title: the others are asked without a tap (#4925), rather than the page saying
        // no source has it. `onProgress` comes once more when the search has stopped.
        if done, !userStopped, matches.isEmpty, !search.leftOut.isEmpty, let subscribed {
            if !search.busy { search.askLeftOut(config: subscribed) }
            return
        }
        if finished != done { finished = done }
        guard chosen == nil, let best = preferred() else { return }
        // The last chosen source is given the grace to answer before another source settles the page, however
        // decisive that other match is (#5853); then the best match shows as before.
        let waiting = rememberedAsked && TitleChoice.waitsForRemembered(
            remembered: rememberedSource, among: matches.map(\.id), finished: done, graceExpired: graceExpired,
            rememberedAnswered: rememberedSource.map { answeredSources.contains(TitleChoice.sourceKey(of: $0)) } ?? false)
        if done || TitleChoice.isRemembered(best.id, remembered: rememberedSource)
            || (!waiting && best.decisive) { choose(best); return }
        guard grace == nil else { return }
        grace = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.grace = nil; self.graceExpired = true
            guard self.chosen == nil, let best = self.preferred() else { return }
            self.choose(best)
        }
    }

    /// The source last chosen for this title, when it has the title again (under any of its copies); else the
    /// search's best.
    private func preferred() -> SourceTitleMatch.Candidate? {
        guard let id = TitleChoice.preferred(remembered: rememberedSource, among: matches.map(\.id)) else { return nil }
        return matches.first { $0.id == id }
    }
}

/// One episode section uses source playback when available and catalog episodes while it searches.
private struct DiscoverSourceEpisodes<CatalogEpisodes: View>: View {
    @Environment(Store.self) private var store
    let sources: DiscoverSources
    let item: TMDBCatalog.Item
    /// The name Search Sources looks the title up by (#2744): Douban's when the page came from a Douban card.
    let searchName: String
    let appColorScheme: ColorScheme
    @Binding var selectedSeason: Int?
    /// Change Source is presented by the detail page, not here (#9038); this only asks for it.
    @Binding var changing: Bool
    /// The detail page's headline Play, offered by the embedded episode list (#6941, #4597).
    let play: DetailEmbedPlay
    let seasonControl: (Int) -> AnyView?
    @ViewBuilder let catalogEpisodes: (Int?) -> CatalogEpisodes
    /// The keyword and source this title is searched by (#8141).
    @State private var editingSearch = false
    @State private var editingRange = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var currentMatch: SourceTitleMatch.Candidate? {
        SourceTitleMatch.pick(matches: sources.matches, chosen: sources.chosen, season: selectedSeason,
                              finished: sources.finished, pickedByViewer: sources.pickedByViewer)
    }

    /// The season the match found it to be: also one a source numbers with a bare number (种地吧 3, #7865).
    private static func season(of match: SourceTitleMatch.Candidate) -> Int {
        match.laterSeason ?? SeasonTitles.parse(match.video.name).season ?? 1
    }

    var body: some View {
        Group {
            if let chosen = currentMatch, let config = store.subscription {
                // A whole series kept for the season being looked at shows that season, not its first (#10089).
                let number = selectedSeason.flatMap { SourceTitleMatch.isWholeSeries(chosen) ? $0 : nil } ?? Self.season(of: chosen)
                VideoDetailView(video: chosen.video, client: CatalogClient(site: chosen.site, origin: config.origin, jarURL: config.spiderURL),
                                embed: DetailEmbed(work: item, season: number, seasonControl: seasonControl(number),
                                                   catalogFallback: { AnyView(catalogEpisodes(number)) },
                                                   changeSource: { changing = true }, play: play, appColorScheme: appColorScheme),
                                onDetailFailed: { [sources, chosen] in sources.dropFailed(chosen) })
                    .id(chosen.id)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        heading
                        DiscoverSourceSearchLimit(search: sources.search, stopped: sources.userStopped)
                        DiscoverTitleSearchNote(sources: sources)
                        if sources.userStopped {
                            DiscoverSourceSearchControls(sources: sources)
                            if !sources.matches.isEmpty {
                                Button { changing = true } label: {
                                    Label(L10n.text("Change Source"), systemImage: "magnifyingglass")
                                }
                                #if os(tvOS)
                                .glassPill()
                                #else
                                .controlButton()
                                #endif
                            }
                            titleSearchButton
                        } else if sources.finished {
                            if !sources.chosenSourceGone {
                                Text(L10n.text(selectedSeason == nil ? "None of your sources has this title." : "None of your sources has this season."))
                                    .font(.subheadline).foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Button {
                                        if sources.matches.isEmpty { store.searchVideos(searchName, preferredYear: item.year) } else { changing = true }
                                    } label: {
                                        Label(L10n.text(sources.matches.isEmpty ? "Global Search" : "Change Source"), systemImage: "magnifyingglass")
                                    }
                                    #if os(tvOS)
                                    .glassPill()
                                    #else
                                    .controlButton()
                                    #endif
                                    .accessibilityIdentifier("discover.sources.search")
                                    // The sources left out of the search may be the ones that have it (owner, 12-20).
                                    Button { editingRange = true } label: { Label(L10n.text("Sources to Search"), menuIcon: "checklist") }
                                        #if os(tvOS)
                                        .glassPill()
                                        #else
                                        .controlButton()
                                        #endif
                                        .accessibilityIdentifier("discover.sources.range")
                                    if roomy { titleSearchButton }
                                }
                            }
                            if !roomy || sources.chosenSourceGone { titleSearchButton }
                        } else {
                            DiscoverSourceSearchProgress(search: sources.search)
                                .accessibilityIdentifier("discover.sources.searching")
                            DiscoverSourceSearchControls(sources: sources)
                        }
                    }
                    .padding(.horizontal, horizontalInset)
                    catalogEpisodes(nil)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(tvOS)
        .fullScreenCover(isPresented: $editingSearch) { titleSearch }
        .modifier(SearchRangeSheet(isPresented: $editingRange, sources: sources))
        #else
        .sheet(isPresented: $editingSearch) { titleSearch.modifier(AppColorScheme(scheme: appColorScheme)) }
        .modifier(SearchRangeSheet(isPresented: $editingRange, sources: sources))
        #endif
    }

    /// An iPad has room for the three buttons on one line.
    private var roomy: Bool {
        #if os(iOS)
        horizontalSizeClass == .regular && verticalSizeClass == .regular
        #else
        false
        #endif
    }

    /// A source may list the title under another name, or only one source may have it (#8141).
    private var titleSearchButton: some View {
        Button { editingSearch = true } label: {
            Label(L10n.text("Search Keyword & Source…"), menuIcon: "slider.horizontal.3")
        }
        #if os(tvOS)
        .glassPill()
        #else
        .controlButton()
        #endif
        .accessibilityIdentifier("discover.sources.titleSearch")
    }

    private var titleSearch: some View {
        DiscoverTitleSearchSheet(sources: sources, defaultName: searchName).environment(store)
    }

    private var horizontalInset: CGFloat {
        #if os(tvOS)
        DiscoverLayout.gutter
        #else
        20
        #endif
    }

    private var heading: some View {
        Text(L10n.text("Episodes")).font(.title3.weight(.semibold))
    }
}

/// Isolated from `DiscoverSourceEpisodes` so each source answering only redraws the progress bar, not the catalog
/// episodes and season control below it (#2464).
private struct DiscoverSourceSearchLimit: View {
    @Environment(Store.self) private var store
    let search: SearchModel
    var stopped = false
    var body: some View {
        if let message = search.resultLimitMessage {
            Text(message).font(.footnote).foregroundStyle(.secondary)
        }
        // #4925: the page asks the first sources only. The others can be asked from here once it is done, or in
        // Global Search (Search Sources), which asks every source.
        if !stopped, !search.leftOut.isEmpty {
            Text(L10n.text("Only the first %lld of %lld sources are searched here.", search.total, search.total + search.leftOut.count))
                .font(.footnote).foregroundStyle(.secondary)
            if !search.busy, let config = store.subscription {
                Button { search.askLeftOut(config: config) } label: {
                    Label(L10n.text("Search the Other %lld Sources", search.leftOut.count), systemImage: "magnifyingglass")
                }
                #if os(tvOS)
                .glassPill()
                #else
                .controlButton()
                #endif
                .accessibilityIdentifier("discover.sources.leftOut")
            }
        }
    }
}

private struct DiscoverSourceSearchControls: View {
    @Environment(Store.self) private var store
    let sources: DiscoverSources

    var body: some View {
        if sources.userStopped || sources.search.busy {
            HStack {
                if sources.userStopped {
                    Text(L10n.text("Stopped.")).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    withAnimation(ContinuousMotion.settle) {
                        if sources.userStopped { sources.resumeByViewer(store) } else { sources.stopByViewer() }
                    }
                } label: {
                    Label(L10n.text(sources.userStopped ? "Resume" : "Stop"),
                          systemImage: sources.userStopped ? "play.fill" : "stop.fill")
                }
                #if os(tvOS)
                .glassPill()
                #else
                .controlButton()
                #endif
                .accessibilityIdentifier(sources.userStopped ? "discover.sources.resume" : "discover.sources.stop")
            }
        }
    }
}

private struct DiscoverSourceSearchProgress: View {
    let search: SearchModel
    var body: some View {
        if search.total > 0 {
            ProgressView(value: Double(search.completed), total: Double(search.total)) {
                Text(L10n.text("Searching for sources…")).font(.subheadline)
            } currentValueLabel: {
                Text(L10n.text("Searched %lld of %lld sources", search.completed, search.total))
                    .font(.footnote).monospacedDigit()
            }
            .progressViewStyle(.linear)
            if !search.activeSources.isEmpty {
                let names = search.activeSources.map { SourceLabel($0.site.name).text }.joined(separator: " · ")
                Text(L10n.text("Searching %@…", names))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
        } else {
            HStack(spacing: 10) {
                ProgressView().appControlSize(.small)
                Text(L10n.text("Searching for sources…")).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
    }
}

/// Change Source: the results that are the title, as they arrive, the one showing checked. As a book's source picker.
private struct DiscoverSourcePicker: View {
    let sources: DiscoverSources
    let selected: SourceTitleMatch.Candidate?
    /// The name the title is searched by when no keyword is set for it (#8141).
    let searchName: String
    let choose: (SourceTitleMatch.Candidate) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store
    @State private var editingSearch = false
    @State private var editingRange = false

    var body: some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text(L10n.text("Change Source")).font(.title2.bold())
                        Spacer()
                        Button(L10n.text("Done")) { dismiss() }.glassPill()
                    }
                    HStack(spacing: 20) {
                        Button { editingRange = true } label: {
                            Label(L10n.text("Sources to Search") + " · " + (store.searchSources.isLimited ? L10n.text("Limited") : L10n.text("All Sources")),
                                  menuIcon: "checklist")
                        }
                        .glassPill()
                        .accessibilityIdentifier("discover.sources.range")
                        Button { editingSearch = true } label: {
                            Label(L10n.text("Search Keyword & Source…"), menuIcon: "slider.horizontal.3")
                        }
                        .glassPill()
                        .accessibilityIdentifier("discover.sources.titleSearch")
                    }
                    .focusSection()
                    DiscoverTitleSearchNote(sources: sources)
                    LazyVStack(spacing: 14) { options }
                }
                .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 48)
            }
            .task {
                if let selected, sources.matches.contains(where: { $0.id == selected.id }) {
                    proxy.scrollTo(selected.id, anchor: .center)
                }
            }
        }
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $editingSearch) { titleSearch }
        .modifier(SearchRangeSheet(isPresented: $editingRange, sources: sources))
        #else
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(sources.matches) { match in
                            DiscoverSourceRow(match: match, checked: match.id == selected?.id) { choose(match); dismiss() }
                                .id(match.id)
                        }
                        listFooter
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                }
                .task {
                    if let selected, sources.matches.contains(where: { $0.id == selected.id }) {
                        proxy.scrollTo(selected.id, anchor: .center)
                    }
                }
            }
        }
        .foregroundStyle(.primary)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.groupedBackground(colorScheme))
        #else
        .frame(minWidth: 520, idealWidth: 600, minHeight: 480, idealHeight: 580)
        #endif
        // Which sources are asked, changed in place: closing it asks them again (owner, 12-20).
        .modifier(SearchRangeSheet(isPresented: $editingRange, sources: sources))
        .sheet(isPresented: $editingSearch) { titleSearch }
        #endif
    }

    private var titleSearch: some View {
        DiscoverTitleSearchSheet(sources: sources, defaultName: searchName).environment(store)
    }

    #if !os(tvOS)
    /// The sheet's head: its title over the title being looked for, Done, what is searched and how far the search has got.
    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.text("Change Source")).font(.title2.weight(.bold)).lineLimit(1)
                    Text(searchName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(L10n.text("Done")) { dismiss() }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("discover.sources.done")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    // Sources to Search, with whether every source is asked or only some.
                    chip(L10n.text("Sources to Search"), symbol: "checklist",
                         value: store.searchSources.isLimited ? L10n.text("Limited") : L10n.text("All Sources")) { editingRange = true }
                        .accessibilityIdentifier("discover.sources.range")
                    // The keyword and source this title is searched by (#8141).
                    chip(L10n.text("Search Keyword & Source…"), symbol: "slider.horizontal.3") { editingSearch = true }
                        .accessibilityIdentifier("discover.sources.titleSearch")
                }
            }
            .scrollIndicators(.hidden)
            VStack(alignment: .leading, spacing: 6) {
                DiscoverTitleSearchNote(sources: sources)
                if !sources.finished && !sources.userStopped {
                    ProgressView(value: Double(sources.search.completed), total: Double(max(1, sources.search.total)))
                        .progressViewStyle(.linear).tint(.secondary)
                    Text(L10n.text("Searched %lld of %lld sources", sources.search.completed, sources.search.total))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                DiscoverSourceSearchControls(sources: sources)
            }
        }
        .padding(.horizontal, 20)
        #if os(iOS)
        .padding(.top, 24)
        #else
        .padding(.top, 20)
        #endif
        .padding(.bottom, 14)
    }

    /// A setting of the search as a capsule: its icon, its name, what it's set to.
    private func chip(_ title: String, symbol: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Label(title, menuIcon: symbol).labelStyle(.titleAndIcon).lineLimit(1)
                if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Under the cards: why some results were left out, or that no source has the title.
    @ViewBuilder private var listFooter: some View {
        VStack(alignment: .leading, spacing: 8) { DiscoverSourceSearchLimit(search: sources.search, stopped: sources.userStopped) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        if sources.finished && !sources.userStopped && sources.matches.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.tertiary)
                Text(L10n.text("None of your sources has this title.")).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 48)
        }
    }
    #endif

    @ViewBuilder private var options: some View {
        ForEach(sources.matches) { match in
            let checked = match.id == selected?.id
            Button { choose(match); dismiss() } label: {
                NovelRow(symbol: checked ? "checkmark.circle.fill" : "circle", title: SourceLabel(match.site.name).text,
                         detail: [match.video.remarks.isEmpty ? match.video.year ?? "" : match.video.remarks,
                                  match.video.durationMinutes.map { L10n.text("%lld min", $0) } ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " · "), note: match.video.name)
            }
            #if os(tvOS)
            .glassRow()
            #else
            .buttonStyle(.plain)
            #endif
            .id(match.id)
            #if os(tvOS)
        .glassRow()
        #endif
        .accessibilityAddTraits(checked ? .isSelected : [])
            .accessibilityIdentifier("discover.sources.option")
        }
        DiscoverSourceSearchLimit(search: sources.search, stopped: sources.userStopped)
        DiscoverSourceSearchControls(sources: sources)
        if !sources.finished && !sources.userStopped {
            HStack(spacing: 10) {
                ProgressView().appControlSize(.small)
                Text(L10n.text("Searched %lld of %lld sources", sources.search.completed, sources.search.total))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
        } else if !sources.userStopped && sources.matches.isEmpty {
            Text(L10n.text("None of your sources has this title.")).foregroundStyle(.secondary)
        }
    }
}

#if !os(tvOS)
/// One copy of the title under Change Source, as a card: the source's initial (or its emoji) on a grey tile, its name
/// with its taglines ("4K") as tags, and the copy's own name and remarks under it. The one showing is outlined and checked.
private struct DiscoverSourceRow: View {
    let match: SourceTitleMatch.Candidate
    let checked: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let label = SourceLabel(match.site.name)
        let name = label.parts.first ?? label.title
        let tags = Array(label.parts.dropFirst().prefix(2))
        let remarks = match.video.remarks.isEmpty ? match.video.year ?? "" : match.video.remarks
        // With how long the copy runs when its source said, as the search page shows it (#11827, #7409):
        // a trailer and the feature itself look alike in this list.
        let detail = [match.video.name, remarks, match.video.durationMinutes.map { L10n.text("%lld min", $0) } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            HStack(spacing: 12) {
                Text(label.symbol ?? String(name.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Self.tint(name))
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(name).font(.body.weight(.semibold)).lineLimit(1)
                        ForEach(tags.indices, id: \.self) { index in
                            Text(tags[index]).font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                    if !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
            .overlay { if checked { shape.strokeBorder(Color.primary.opacity(0.35), lineWidth: 1.5) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("discover.sources.option")
    }

    private var fill: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color.primary.opacity(checked ? 0.08 : hovering ? 0.07 : 0.04)
        #endif
    }

    /// A colour of its own for each source's initial, the same every launch (String's hash changes between launches).
    private static func tint(_ name: String) -> Color {
        let seed = name.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ $1.value }
        return Color(hue: Double(seed % 360) / 360, saturation: 0.55, brightness: 0.8)
    }
}
#endif

/// The Search Range editor over the title's page or its Change Source list. Closed with the range changed, the title's
/// sources are searched again under it. Apple TV shows it full screen, as its other pages over these.
private struct SearchRangeSheet: ViewModifier {
    @Binding var isPresented: Bool
    let sources: DiscoverSources
    @Environment(Store.self) private var store
    @State private var revisionAtOpen = 0
    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, open in if open { revisionAtOpen = store.searchSources.revision } }
            #if os(tvOS)
            .fullScreenCover(isPresented: $isPresented, onDismiss: restart) { SearchSourcesEditor().environment(store) }
            #else
            .sheet(isPresented: $isPresented, onDismiss: restart) { SearchSourcesEditor().environment(store) }
            #endif
    }
    private func restart() {
        if store.searchSources.revision != revisionAtOpen { sources.restart(store) }
    }
}

/// Search Sources, or Continue Playing: the page's one solid button, as wide as it may be; small and in glass, as the
/// round buttons beside it, on the Mac and an iPad in landscape.
private struct DiscoverSourcePlate: ViewModifier {
    @Environment(\.discoverCompactActions) private var compact
    let dark: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if compact {
            content.padding(.horizontal, 18).frame(height: 44).glassSurface(.regular, in: Capsule()).contentShape(Capsule())
        } else {
            content.padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 54)
                .foregroundStyle(dark ? Color.black : Color.white)
                .background(dark ? Color.white : Color.black, in: Capsule())
        }
    }
}

private struct DiscoverDetailBackground: View {
    /// Whether the page plays its trailer by itself (#6905).
    @StoredSetting("discover.autoplayTrailers") private var autoplaysTrailers = true
    let model: DiscoverDetailModel
    let width: CGFloat
    let height: CGFloat
    let leads: Bool
    let active: Bool
    var body: some View {
        DiscoverBackdrop(paint: model.paint, width: width, heroHeight: height, scrollY: model.scrollY,
                         trailer: model.details?.trailer, playsTrailer: autoplaysTrailers && active && model.scrollY < height * 0.35, shadesLeading: leads)
            #if !os(tvOS)
            .task(id: width > height) { await model.fit(wide: width > height) }
            #endif
    }
}
private struct DiscoverDetailScroll: ViewModifier {
    let model: DiscoverDetailModel
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, value in model.scrollY = value }
        } else { content }
    }
}
/// Keep a snapshot of the rail in its displayed order, including the tapped position.
private struct DiscoverStill: Identifiable {
    let urls: [URL]
    let index: Int
    var id: Int { index }
}

private struct DiscoverStillGallery: View {
    let selection: DiscoverStill
    @State private var index: Int

    init(selection: DiscoverStill) {
        self.selection = selection
        _index = State(initialValue: selection.index)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            #if os(iOS)
            if selection.urls.count > 1 {
                TabView(selection: $index) {
                    ForEach(selection.urls.indices, id: \.self) { position in
                        artwork(position).tag(position)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .accessibilityIdentifier("discover.stills.pages")
            } else {
                artwork(index)
            }
            #else
            VStack(spacing: 8) {
                artwork(index)
                if selection.urls.count > 1 {
                    HStack {
                        Button { index -= 1 } label: {
                            Image(systemName: "chevron.left")
                        }
                        .accessibilityLabel(L10n.text("Previous"))
                        .disabled(index == 0)
                        #if os(macOS)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        #endif
                        Text(verbatim: "\(index + 1) / \(selection.urls.count)")
                            .monospacedDigit()
                        Button { index += 1 } label: {
                            Image(systemName: "chevron.right")
                        }
                        .accessibilityLabel(L10n.text("Next"))
                        .disabled(index == selection.urls.count - 1)
                        #if os(macOS)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        #endif
                    }
                    .padding()
                }
            }
            #endif
        }
        .foregroundStyle(.white)
    }

    private func artwork(_ position: Int) -> some View {
        TMDBArtwork(url: selection.urls[position], maxPixels: 2400, fill: false)
    }
}
private struct DiscoverEpisode: Identifiable { let value: TMDBMatch.EpisodeInfo; var id: Int { value.number } }

private struct DiscoverTrailerScreen: View {
    @Environment(\.dismiss) private var dismiss
    let trailer: TMDBMatch.Trailer
    let title: String
    @State private var player = AVPlayer()
    @State private var failed = false
    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                VideoPlayer(player: player)
                if failed { Text(L10n.text("Trailer Unavailable")).foregroundStyle(.white) }
            }.navigationTitle(title)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }.preferredColorScheme(.dark)
            .task {
                guard let stream = await DiscoverTrailerResolver.shared.resolve(trailer), !Task.isCancelled else { failed = true; return }
                let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
                player.replaceCurrentItem(with: AVPlayerItem(asset: asset)); player.play()
            }
            .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
    }
}

#if os(iOS)
/// A trailer in the movie player, so it fills the screen and has Fill, speed and Picture in Picture like any video.
/// The channel has no history context, so the trailer stays out of Continue Watching.
private struct DiscoverMobileTrailerScreen: View {
    @Environment(\.dismiss) private var dismiss
    let trailer: TMDBMatch.Trailer
    let title: String
    @State private var channel: Channel?
    @State private var failed = false
    var body: some View {
        if let channel {
            PlaybackView(channel: channel)
        } else {
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                Group {
                    if failed { Text(L10n.text("Trailer Unavailable")) } else { ProgressView() }
                }.foregroundStyle(.white).tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(.white).frame(width: 44, height: 44)
                }.accessibilityLabel(L10n.text("Close")).padding(.horizontal, 12)
            }.preferredColorScheme(.dark)
                .task {
                    guard let stream = await DiscoverTrailerResolver.shared.resolve(trailer), !Task.isCancelled else { failed = true; return }
                    channel = Channel(name: title, url: stream.url, headers: stream.headers)
                }
        }
    }
}
#endif

struct DiscoverSearchPresentation: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.openRoute) private var openRoute
    @Environment(Store.self) private var store
    /// This sheet's own name: the topmost catalog search sheet presents the player, so a sheet opened from
    /// another one does not tear the player down (#1618).
    @State private var token = UUID()
    func body(content: Content) -> some View {
        #if os(iOS)
        // Store handed in: the iPad app on a Mac presents a full-screen cover without the presenter's environment objects.
        content.fullScreenCover(isPresented: $isPresented) {
            DiscoverSearchView(token: token).environment(store)
                // Clear, so the page under the search shows while a swipe from the edge draws it aside (#2610).
                .presentationBackground(.clear)
                .onAppear { store.catalogSearchSheets.append(token) }
                .onDisappear { store.catalogSearchSheets.removeAll { $0 == token } }
        }
            // Search Sources on a detail page opened from here switches to the Search tab, which is behind this
            // full-screen sheet: close it so the source results show instead of the catalog search.
            .onChange(of: store.section) { if isPresented { isPresented = false } }
        #else
        // A page of its own (Back returns), rather than the iPhone's full-screen sheet: on the Mac with the toolbar's
        // search field, on the TV laid out for the remote.
        content.onChange(of: isPresented) { _, shown in
            guard shown else { return }
            isPresented = false
            #if os(macOS)
            openRoute?(Route { AnyView(DiscoverMacSearchView()) })
            #else
            openRoute?(Route { AnyView(DiscoverTVSearchView()) })
            #endif
        }
        #endif
    }
}

extension View {
    /// Artwork that runs under the bars. On the Mac it is laid out beside the sidebar: the split view's detail reports
    /// the sidebar's width as a leading inset, so ignoring every edge stretched the art under the sidebar. On macOS 26
    /// a mirrored, blurred copy fills the space under the floating sidebar instead, so the page has no hard edge there.
    @ViewBuilder func discoverFullBleed() -> some View {
        #if os(macOS)
        if #available(macOS 26, *) {
            // The art itself from the window's top edge; only the sidebar's side gets the mirrored copy. Extending
            // first laid the art out below the toolbar and filled the toolbar with a blurred copy of it.
            ignoresSafeArea(edges: .top).backgroundExtensionEffect()
        } else {
            ignoresSafeArea(edges: .top)
        }
        #else
        ignoresSafeArea()
        #endif
    }

    /// A sheet's size on the Mac, where a sheet otherwise shrinks to its content's smallest size.
    func discoverSheetSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width * 0.8, idealWidth: width, minHeight: height * 0.8, idealHeight: height)
        #else
        self
        #endif
    }
}

#if os(tvOS)
/// The detail page on the TV, laid out like Rex: the backdrop fills the screen with the logo, actions and summary at
/// its foot; below it, rows sized for the remote. Scrolling frosts the backdrop.
extension DiscoverDetailView {
    private static let tvGutter: CGFloat = 96

    var tvPage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 60) {
                // One block: Play at the top asks the episodes below it, which a lazy stack drops once they are off screen (#6941).
                VStack(alignment: .leading, spacing: 60) {
                    tvHero
                    if let failure = model.failure {
                        DiscoverLoadFailure(error: failure) { detailsAttempt += 1 }.padding(.horizontal, Self.tvGutter)
                    }
                    discoverEpisodes()
                }
                if let details {
                    if !details.cast.isEmpty { tvPeople(details.cast, title: L10n.text("Cast")) }
                    if details.crew.contains(where: { $0.profile != nil }) { tvPeople(details.crew, title: L10n.text("Crew")) }
                    if !details.genres.isEmpty { tvGenres(details) }
                    if let images = details.stills, !images.isEmpty { tvStills(images) }
                    if !model.notes.notes.isEmpty { TitleNotesSection(item: followItem, model: model.notes) }
                    if let recommendations = details.recommendations, !recommendations.isEmpty { tvRelated(recommendations) }
                }
            }.padding(.bottom, 90)
        }
        .scrollClipDisabled()
        // Only crossing the hero's edge matters. A per-frame offset re-rendered the page on every scroll step, and a
        // sheet's presentation fed back into it until the watchdog killed the app.
        .modifier(DiscoverTVScrolled(scrolled: $tvScrolled))
        .background { tvBackdrop }
        .ignoresSafeArea()
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var tvPlaysTrailer: Bool {
        autoplaysTrailers && onScreen && scenePhase == .active && !tvScrolled && !trailerShown && !searchShown && !tvOverviewShown && episode == nil && still == nil
    }

    private var tvBackdrop: some View {
        ZStack {
            Color.black
            if let url = details?.backdrop ?? item.backdrop { TMDBArtwork(url: url, maxPixels: 2400) }
            // The trailer plays behind the title, as in Rex, until the page scrolls or something covers it.
            if let trailer = details?.trailer, tvPlaysTrailer { DiscoverTrailer(trailer: trailer) }
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(.regularMaterial).opacity(tvScrolled ? 1 : 0)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.35), value: tvScrolled)
    }

    private var tvHero: some View {
        VStack(alignment: .leading, spacing: 34) {
            Group {
                if let logo = details?.logo {
                    TMDBArtwork(url: logo, maxPixels: 1400, fill: false)
                        .frame(width: 600, height: 240, alignment: .bottomLeading)
                        .accessibilityLabel(details?.name ?? item.name)
                } else {
                    Text(ContentText.display(details?.name ?? item.name)).font(.system(size: 76, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
                        .frame(maxWidth: 1000, alignment: .bottomLeading)
                }
            }.shadow(color: .black.opacity(0.4), radius: 12)
            HStack(alignment: .top, spacing: 56) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                    Button { if embedPlay.canPlay { embedPlay.play() } else { tvFindSources() } } label: {
                        Label(L10n.text(embedPlay.canPlay ? (embedPlay.continues ? "Continue" : "Play") : findSourcesTitle),
                              systemImage: embedPlay.canPlay ? "play.fill" : "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DiscoverTVActionStyle(height: 82, font: 30))
                    .accessibilityIdentifier(embedPlay.canPlay ? "discover.play" : "discover.findSources")
                        Button { watchTogether() } label: { Image(systemName: watchTogetherSymbol) }
                            .buttonStyle(DiscoverTVActionStyle(height: 82, font: 28, padding: 24))
                            .accessibilityLabel(L10n.text("Watch Together")).accessibilityIdentifier("discover.detail.watchTogether")
                    }
                    HStack(spacing: 6) {
                        if details?.trailer != nil {
                            tvIconButton("play.rectangle", "Trailer", "discover.detail.playTrailer") { trailerShown = true }
                        }
                        tvIconButton("text.alignleft", "Overview", "discover.detail.overview") { tvOverviewShown = true }
                        if item.mediaType == .tv {
                            let following = store.followedShows.contains(item.id)
                            tvIconButton(following ? "calendar.badge.checkmark" : "calendar.badge.plus", following ? "Unfollow Show" : "Follow Show",
                                         "discover.detail.follow") { DiscoverFollowing.toggle(followedCard, in: store) }
                        }
                        let favorited = store.followedTitles.contains(item)
                        tvIconButton(favorited ? "star.fill" : "star", favorited ? "Remove from Favorites" : "Add to Favorites",
                                     "discover.detail.favorite") { DiscoverFollowing.toggleFavorite(followedCard, in: store) }
                        if AccountStore.shared.signedIn {
                            tvIconButton("quote.bubble", "Recommend", "discover.detail.recommend") { recommendShown = true }
                        }
                        if airing != nil {
                            tvIconButton("calendar", "Air Calendar", "discover.detail.airCalendar") { airCalendarShown = true }
                        }
                        tvIconButton("text.magnifyingglass", "Search Catalog", "discover.detail.search") { searchShown = true }
                    }
                }.frame(width: 368).focusSection()
                VStack(alignment: .leading, spacing: 14) {
                    Text(overview).font(.system(size: 28)).lineLimit(2).lineSpacing(4)
                    Text(metadata).font(.system(size: 26)).opacity(0.65).lineLimit(1)
                    ratings(size: 28)
                    AudienceRow(item: followItem)
                    if model.loading, details == nil { ProgressView() }
                }
                .frame(maxWidth: 1150, alignment: .leading)
                // The whole column is the section, so Right from the actions finds who watched: it sits below the
                // actions' foot, and a section only as big as the row itself was never in Right's path.
                .focusSection()
            }
        }
        .padding(.horizontal, Self.tvGutter)
        .frame(maxWidth: .infinity, minHeight: 950, alignment: .bottomLeading)
    }

    /// Up to seven buttons share the 368 pt under Search Sources on a series' page.
    private func tvIconButton(_ symbol: String, _ label: String, _ identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(maxWidth: .infinity) }
            .buttonStyle(DiscoverTVActionStyle(height: 75, font: 30, corner: 24, padding: item.mediaType == .tv ? 3 : 6))
            .accessibilityLabel(L10n.text(label))
            .accessibilityIdentifier(identifier)
    }

    /// The whole overview, over the dimmed backdrop: the hero shows only two lines of it.
    private var tvOverviewScreen: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            if let url = details?.backdrop ?? item.backdrop { TMDBArtwork(url: url, maxPixels: 2400).opacity(0.35) }
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.3)], startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 24) {
                Text(ContentText.display(details?.name ?? item.name)).font(.system(size: 56, weight: .bold)).lineLimit(2)
                if let tagline = details?.tagline, !tagline.isEmpty { Text(tagline).font(.system(size: 30, weight: .medium)).opacity(0.7) }
                Text(overview).font(.system(size: 30)).lineSpacing(6).lineLimit(14)
                Text(metadata).font(.system(size: 26)).opacity(0.6)
            }
            .frame(maxWidth: 1300, alignment: .leading)
            .padding(Self.tvGutter)
            // Something must hold focus for Menu to close the page.
            .focusable()
        }
        .ignoresSafeArea().foregroundStyle(.white).preferredColorScheme(.dark)
    }

    private func tvFindSources() {
        episode = nil
        if store.subscription == nil { store.section = .settings }
        else if searchesHere { startSources(manual: true) }
        else { store.searchVideos(searchName, preferredYear: followItem.year) }
    }

    func tvEpisodeScreen(_ value: TMDBMatch.EpisodeInfo) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            PosterImage(url: value.still ?? details?.backdrop).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.92), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 24) {
                Text("\(value.number). \(value.name)").font(.system(size: 56, weight: .bold)).lineLimit(2)
                if !value.overview.isEmpty {
                    Text(value.overview).font(.system(size: 28)).lineSpacing(4).lineLimit(4).opacity(0.8)
                        .frame(maxWidth: 1300, alignment: .leading)
                }
                Button { tvFindSources() } label: {
                    Label(L10n.text(findSourcesTitle), systemImage: "magnifyingglass")
                        .frame(width: 380)
                }
                .buttonStyle(DiscoverTVActionStyle(height: 86, font: 30))
                .accessibilityIdentifier("discover.episode.findSources")
            }.padding(Self.tvGutter)
        }
        .ignoresSafeArea().foregroundStyle(.white).preferredColorScheme(.dark)
    }

    private func tvRow(_ title: String?, spacing: CGFloat = 40, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(.system(size: 34, weight: .medium)).opacity(0.6).padding(.horizontal, DiscoverLayout.gutter) }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) { content() }
                    .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
            }.scrollClipDisabled()
        }.focusSection()
    }

    private func tvEpisodes(showsSeasonControl: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsSeasonControl { catalogSeasonMenu(catalogSeason).padding(.horizontal, DiscoverLayout.gutter) }
            if loadingSeason { ProgressView().frame(maxWidth: .infinity).frame(height: 300) }
            else if let seasonFailure { DiscoverLoadFailure(error: seasonFailure) { seasonAttempt += 1 }.padding(.horizontal, DiscoverLayout.gutter) }
            else if let season {
                tvRow(nil) {
                    ForEach(season.episodes, id: \.number) { value in
                        Button { episode = DiscoverEpisode(value: value) } label: {
                            tvLandscape(value.still ?? details?.backdrop, width: 420,
                                        badge: value.runtime.map { "\(Int($0)) " + L10n.text("min") }) {
                                Text("\(value.number). \(value.name)").font(.system(size: 26, weight: .semibold)).lineLimit(1)
                                Text(value.overview).font(.system(size: 22)).lineLimit(2).opacity(0.6)
                            }
                        }
                        .cardButton(.roundedRectangle(radius: 16))
                        .accessibilityIdentifier("discover.detail.episode.\(value.number)")
                    }
                }
            }
        }
    }

    /// A landscape image over left-aligned captions; only the image lifts with focus.
    private func tvLandscape(_ url: URL?, width: CGFloat, badge: String? = nil, @ViewBuilder captions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PosterImage(url: url).frame(width: width, height: width * 9 / 16)
                .posterClip(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .coverOverlay(alignment: .bottomTrailing) {
                    if let badge {
                        Text(badge).font(.system(size: 20, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.black.opacity(0.6), in: Capsule()).padding(12)
                    }
                }
            VStack(alignment: .leading, spacing: 4) { captions() }.padding(.horizontal, 4).cardCaption()
        }.frame(width: width, alignment: .leading)
    }

    private func tvPeople(_ people: [TMDBMatch.Person], title: String) -> some View {
        tvRow(title, spacing: 36) {
            ForEach(Array(people.enumerated()), id: \.offset) { _, person in
                if let id = person.id {
                    RouteLink { DiscoverPersonView(id: id, name: person.name, profile: person.profile) } label: { tvPerson(person) }
                        .cardButton(.circle)
                        .accessibilityIdentifier("discover.detail.person.\(id)")
                } else { tvPerson(person) }
            }
        }
    }

    private func tvPerson(_ person: TMDBMatch.Person) -> some View {
        VStack(spacing: 12) {
            PosterImage(url: person.profile, symbol: "person.fill").frame(width: 190, height: 190).posterClip(Circle())
            VStack(spacing: 4) {
                Text(person.name).font(.system(size: 26)).lineLimit(1)
                if let role = person.role { Text(role).font(.system(size: 22)).lineLimit(1).opacity(0.55) }
            }.cardCaption()
        }.frame(width: 210)
    }

    private func tvGenres(_ details: TMDBMatch.Details) -> some View {
        tvRow(L10n.text("Genres"), spacing: 20) {
            if let genres = details.genreItems, !genres.isEmpty {
                ForEach(genres) { genre in
                    RouteLink { DiscoverBrowseView(title: genre.name, filter: .genre(genre.id, type: item.mediaType)) } label: { Text(genre.name) }
                        .buttonStyle(DiscoverTVChipStyle(active: false))
                        .accessibilityIdentifier("discover.detail.genre.\(genre.id)")
                }
            } else {
                ForEach(details.genres, id: \.self) { name in
                    Text(name).font(.system(size: 26, weight: .medium)).padding(.horizontal, 30).frame(height: 62)
                        .background(.white.opacity(0.14), in: Capsule())
                }
            }
        }
    }

    private func tvStills(_ images: [URL]) -> some View {
        tvRow(L10n.text("Stills")) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, url in
                Button { still = DiscoverStill(urls: images, index: index) } label: {
                    PosterImage(url: url).frame(width: 560, height: 315).posterClip(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .cardButton(.roundedRectangle(radius: 16))
                .accessibilityIdentifier("discover.detail.still")
            }
        }
    }

    private func tvRelated(_ items: [TMDBMatch.Candidate]) -> some View {
        tvRow(L10n.text("You May Like")) {
            ForEach(items, id: \.key) { candidate in
                let value = candidate.catalogItem
                RouteLink { DiscoverDetailView(item: value) } label: {
                    tvLandscape(value.backdrop ?? value.poster, width: 380) {
                        Text(value.name).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 10) {
                            CatalogRatings(item: value, size: 22, compact: true)
                            if let year = value.year { Text(String(year)).opacity(0.6) }
                        }.font(.system(size: 22))
                        Text(value.overview).font(.system(size: 22)).lineLimit(2).opacity(0.6)
                    }
                }
                .cardButton(.roundedRectangle(radius: 16))
                .accessibilityIdentifier("discover.detail.related.\(value.key)")
            }
        }
    }
}

/// Whether a page has scrolled past its hero, which frosts the backdrop (Discover's title page, Bilibili's video page).
struct DiscoverTVScrolled: ViewModifier {
    @Binding var scrolled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(tvOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 120 } action: { _, value in scrolled = value }
        } else { content }
    }
}

/// A trailer on the TV in the system player; Menu returns to the page.
private struct DiscoverTVTrailerScreen: View {
    let trailer: TMDBMatch.Trailer
    @State private var failed = false
    var body: some View {
        ZStack {
            Color.black
            DiscoverTVTrailerPlayer(trailer: trailer, failed: $failed)
            if failed { Text(L10n.text("Trailer Unavailable")).font(.system(size: 32)).foregroundStyle(.white) }
        }.ignoresSafeArea()
    }
}

private struct DiscoverTVTrailerPlayer: UIViewControllerRepresentable {
    let trailer: TMDBMatch.Trailer
    @Binding var failed: Bool
    final class Coordinator { var task: Task<Void, Never>? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let player = AVPlayer()
        controller.player = player
        let failed = $failed
        context.coordinator.task = Task { @MainActor in
            guard let stream = await DiscoverTrailerResolver.shared.resolve(trailer) else { failed.wrappedValue = true; return }
            guard !Task.isCancelled else { return }
            let asset = AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            player.play()
        }
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.task?.cancel()
        controller.player?.pause()
        controller.player?.replaceCurrentItem(with: nil)
    }
}

/// The detail page's actions: Liquid Glass plates that turn white under focus.
struct DiscoverTVActionStyle: ButtonStyle {
    let height: CGFloat
    let font: CGFloat
    var corner: CGFloat?
    var padding: CGFloat = 18
    /// How much focus lifts it: a full-width field lifts less, so it stays inside its page's edges.
    var lift: CGFloat = 1.06
    func makeBody(configuration: Configuration) -> some View { Action(configuration: configuration, style: self) }
    private struct Action: View {
        let configuration: ButtonStyleConfiguration
        let style: DiscoverTVActionStyle
        @Environment(\.isFocused) private var focused
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: style.corner ?? style.height / 2, style: .continuous)
            configuration.label
                .font(.system(size: style.font, weight: .medium)).lineLimit(1)
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal, style.padding).frame(height: style.height)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.9)).interactive() : .regular.interactive(), in: shape)
                .scaleEffect(configuration.isPressed ? 0.97 : focused ? style.lift : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 16, y: 10)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
#endif

// MARK: The title's own search keyword and source (#8141)


/// The keyword and the source Discover's title page looks its title up by (#8141): some sources list a work under
/// another name than TMDB's or Douban's, and some titles are only worth asking one source for. Saved for the title in
/// the open profile; while Incognito is on, used for that session only. Reset goes back to the title's own
/// name and every source.
private struct DiscoverTitleSearchSheet: View {
    let sources: DiscoverSources
    /// The name the page searches by when no keyword is set.
    let defaultName: String
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    @State private var source: TitleSearchOverride.Source?
    /// A group of the viewer's own, picked instead of one source.
    @State private var group: String?
    @State private var filter = ""
    @State private var loaded = false
    @State private var rejected = false
    #if os(tvOS)
    private enum TVFocus: Hashable { case keyword }
    @FocusState private var tvFocus: TVFocus?
    @State private var editingKeyword = false
    @State private var keywordDraft = ""
    @State private var editingFilter = false
    @State private var filterDraft = ""
    #endif

    private var checked: TitleSearchOverride.Keyword { TitleSearchOverride.keyword(keyword) }
    private var askable: [Site] { store.subscription.map { DiscoverSources.askable(store, $0) } ?? [] }
    /// The sources listed, narrowed by the filter; the chosen one stays listed so it can be seen checked.
    private var listed: [Site] {
        let words = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let origin = store.subscription?.origin else { return askable }
        return askable.filter { site in
            SourceLabel(site.name).text.localizedCaseInsensitiveContains(words) || source?.matches(site, origin: origin) == true
        }
    }

    var body: some View {
        page
            .onChange(of: Incognito.shared.sessionID) { _, _ in dismiss() }
            .onAppear(perform: load)
    }

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        tvPage
        #else
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("Search Keyword"), text: $keyword, prompt: Text(defaultName))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("discover.titleSearch.keyword")
                } header: {
                    Text(L10n.text("Search Keyword"))
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if checked == .invalid {
                            Text(L10n.text("Up to %lld characters, on one line.", TitleSearchOverride.maxKeywordLength))
                                .foregroundStyle(.red)
                        } else {
                            Text(L10n.text("Leave it blank to search by the title's name, %@.", defaultName))
                        }
                        if Incognito.shared.covers(.video) {
                            Text(L10n.text("This choice lasts only until you leave Incognito."))
                        }
                    }
                }
                Section {
                    if askable.count > 8 {
                        TextField(L10n.text("Filter Sources"), text: $filter, prompt: Text(L10n.text("Filter Sources")))
                            .labelsHidden()
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("discover.titleSearch.filter")
                    }
                    row(L10n.text("All Sources"), checked: source == nil && group == nil) { source = nil; group = nil }
                    ForEach(groups, id: \.folder.id) { item in
                        row(item.folder.name, icon: "folder", checked: group == item.folder.id) { group = item.folder.id; source = nil }
                    }
                    if let origin = store.subscription?.origin {
                        ForEach(Array(listed.enumerated()), id: \.offset) { _, site in
                            row(SourceLabel(site.name).text, checked: group == nil && source?.matches(site, origin: origin) == true) {
                                source = TitleSearchOverride.Source(site, origin: origin); group = nil
                            }
                        }
                    }
                } header: {
                    Text(L10n.text("Sources to Ask"))
                } footer: {
                    Text(L10n.text("A source chosen here is the only one asked for this title, even when Sources to Search leaves it out."))
                }
                Section {
                    if rejected {
                        Text(L10n.text("This source can’t be saved. Choose another source or reset to default.")).foregroundStyle(.red)
                    }
                    Button(role: .destructive, action: reset) {
                        Label(L10n.text("Reset to Default"), menuIcon: "arrow.counterclockwise")
                    }
                        .disabled(isDefault)
                        .accessibilityIdentifier("discover.titleSearch.reset")
                }
            }
            // Without it the Mac lays a form out in two columns: the rows ran off the right edge and under Cancel and Save,
            // and a long list of sources couldn't scroll.
            .formStyle(.grouped)
            .navigationTitle(L10n.text("Search This Title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save"), action: save).disabled(checked == .invalid)
                        .accessibilityIdentifier("discover.titleSearch.save")
                }
            }
        }
        #if os(macOS)
        // A fixed size, as Sources to Search's: with only a minimum the Mac sized the sheet to every source in the list,
        // taller than the window, so its foot was cut off and the list couldn't scroll.
        .frame(width: 520, height: 640)
        #endif
        #endif
    }

    #if os(tvOS)
    /// Apple TV, designed for the couch (owner, 12-22): the page's title and its Cancel and Save across the top, always in
    /// reach; the keyword as one wide search field; the sources as a grid of cards, the chosen one ringed and ticked, so
    /// a long list is a few presses across and down rather than a scroll through rows. Opaque, over its own glow.
    private var tvPage: some View {
        ZStack {
            TitleSearchTVBackdrop()
            VStack(alignment: .leading, spacing: 44) {
                HStack(alignment: .center, spacing: 28) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.text("Search This Title")).font(.system(size: 58, weight: .bold)).lineLimit(1)
                        Text(defaultName).font(.system(size: 30, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 40)
                    if !isDefault {
                        Button(action: reset) { Label(L10n.text("Reset to Default"), systemImage: "arrow.counterclockwise") }
                            .buttonStyle(DiscoverTVActionStyle(height: 76, font: 26, padding: 30))
                            .accessibilityIdentifier("discover.titleSearch.reset")
                    }
                    Button { dismiss() } label: { Text(L10n.text("Cancel")).frame(minWidth: 150) }
                        .buttonStyle(DiscoverTVActionStyle(height: 76, font: 26, padding: 30))
                    Button(action: save) { Label(L10n.text("Save"), systemImage: "checkmark").frame(minWidth: 170) }
                        .buttonStyle(DiscoverTVActionStyle(height: 76, font: 26, padding: 30))
                        .disabled(checked == .invalid).opacity(checked == .invalid ? 0.4 : 1)
                        .accessibilityIdentifier("discover.titleSearch.save")
                }
                .focusSection()
                ScrollView {
                    VStack(alignment: .leading, spacing: 56) {
                        VStack(alignment: .leading, spacing: 16) {
                            tvHeading(L10n.text("Search Keyword"))
                            Button { keywordDraft = keyword; editingKeyword = true } label: {
                                HStack(spacing: 22) {
                                    Image(systemName: "magnifyingglass").font(.system(size: 32, weight: .semibold))
                                    Text(keyword.isEmpty ? defaultName : keyword).font(.system(size: 34, weight: .medium)).lineLimit(1)
                                        .opacity(keyword.isEmpty ? 0.5 : 1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            // A slight lift: at the full width the usual one ran past the page's edges and was cut off.
                            .buttonStyle(DiscoverTVActionStyle(height: 104, font: 34, padding: 40, lift: 1.012))
                            .focused($tvFocus, equals: .keyword)
                            .accessibilityIdentifier("discover.titleSearch.keyword")
                            Text(keywordNote).font(.system(size: 23))
                                .foregroundStyle(checked == .invalid ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Color.white.opacity(0.5)))
                                .padding(.leading, 40)
                        }
                        .focusSection()
                        // The viewer's own groups, as Search Range lists them on iPhone: picking one asks its sources alone
                        // (owner, 12-22).
                        if !groups.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                tvHeading(L10n.text("Groups"))
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: 4), spacing: 32) {
                                    ForEach(groups, id: \.folder.id) { item in
                                        TitleSearchSourceCard(label: nil, group: (item.folder.name, item.count),
                                                              selected: group == item.folder.id) { group = item.folder.id; source = nil }
                                    }
                                }
                                .padding(.top, 10)
                            }
                            .focusSection()
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            HStack(alignment: .firstTextBaseline, spacing: 24) {
                                tvHeading(L10n.text("Sources to Ask"))
                                Spacer(minLength: 20)
                                if askable.count > 8 {
                                    Button { filterDraft = filter; editingFilter = true } label: {
                                        Label(filter.isEmpty ? L10n.text("Filter Sources") : filter, systemImage: "line.3.horizontal.decrease")
                                    }
                                    .buttonStyle(DiscoverTVActionStyle(height: 62, font: 24, padding: 26))
                                    .accessibilityIdentifier("discover.titleSearch.filter")
                                }
                            }
                            Text(rejected ? L10n.text("This source can’t be saved. Choose another source or reset to default.")
                                          : L10n.text("A source or group chosen here is the only one asked for this title, even when Sources to Search leaves it out."))
                                .font(.system(size: 23))
                                .foregroundStyle(rejected ? AnyShapeStyle(Color.orange) : AnyShapeStyle(Color.white.opacity(0.5)))
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: 4), spacing: 32) {
                                TitleSearchSourceCard(label: nil, selected: source == nil && group == nil) { source = nil; group = nil }
                                if let origin = store.subscription?.origin {
                                    ForEach(Array(listed.enumerated()), id: \.offset) { _, site in
                                        TitleSearchSourceCard(label: SourceLabel(site.name),
                                                              selected: group == nil && source?.matches(site, origin: origin) == true) {
                                            source = TitleSearchOverride.Source(site, origin: origin); group = nil
                                        }
                                    }
                                }
                            }
                            .padding(.top, 10)
                        }
                        .focusSection()
                    }
                    // Room inside the clip for a focused card's lift; the clip keeps rows that scroll up from drawing over
                    // the title and its buttons (owner, 12-22).
                    .padding(.horizontal, 24).padding(.vertical, 24)
                }
                .padding(.horizontal, -12)
            }
            .padding(.horizontal, 96).padding(.top, 64)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .defaultFocus($tvFocus, .keyword)
        .alert(L10n.text("Search Keyword"), isPresented: $editingKeyword) {
            TextField(defaultName, text: $keywordDraft).autocorrectionDisabled()
            Button(L10n.text("Done")) { keyword = keywordDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        .alert(L10n.text("Filter Sources"), isPresented: $editingFilter) {
            TextField(L10n.text("Filter Sources"), text: $filterDraft).autocorrectionDisabled()
            Button(L10n.text("Done")) { filter = filterDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    private func tvHeading(_ title: String) -> some View {
        Text(title).font(.system(size: 30, weight: .bold)).foregroundStyle(.white.opacity(0.85)).accessibilityAddTraits(.isHeader)
    }

    /// What the keyword field says under it: the limit when the keyword is too long, else what a blank one searches by.
    private var keywordNote: String {
        var lines = [checked == .invalid ? L10n.text("Up to %lld characters, on one line.", TitleSearchOverride.maxKeywordLength)
                                         : L10n.text("Leave it blank to search by the title's name, %@.", defaultName)]
        if Incognito.shared.covers(.video) { lines.append(L10n.text("This choice lasts only until you leave Incognito.")) }
        return lines.joined(separator: "\n")
    }
    #endif

    private var isDefault: Bool { checked == .cleared && source == nil && group == nil }

    private func reset() { keyword = ""; source = nil; group = nil; rejected = false }

    /// The viewer's own groups that hold a source this title could be asked on, with how many.
    private var groups: [(folder: SourceFolder, count: Int)] {
        guard let origin = store.subscription?.origin else { return [] }
        let keys = Set(askable.map { SourceFolders.key($0, origin: origin) })
        return store.sourceFolders.folders.compactMap { folder in
            let count = folder.keys.filter(keys.contains).count
            return count > 0 || folder.id == group ? (folder, count) : nil
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let saved = sources.choice
        keyword = saved?.keyword ?? ""
        source = saved?.source
        group = saved?.group
    }

    private func row(_ title: String, icon: String = "server.rack", checked: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack {
                Label(title, menuIcon: icon).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 8)
                if checked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(.rect)
        }
        #if os(macOS)
        // A row of the list, not a grey push button in it.
        .buttonStyle(.plain)
        #endif
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("discover.titleSearch.source")
    }

    private func save() {
        guard sources.isCurrent else { dismiss(); return }
        guard sources.set(keyword: keyword, source: group == nil ? source : nil, group: group, store) else { rejected = true; return }
        dismiss()
    }
}

#if os(tvOS)
/// A source on the TV's Search This Title page: its emoji, or its first letter on a colour of its own, and its name;
/// the chosen one ringed in the accent and ticked. Focused, it lifts onto white as the page's other buttons do.
private struct TitleSearchSourceCard: View {
    /// Nil for All Sources and for a group.
    let label: SourceLabel?
    /// One of the viewer's own groups: its name and how many of its sources can be asked.
    var group: (name: String, count: Int)? = nil
    let selected: Bool
    let choose: () -> Void

    private static let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo, .red, .cyan, .mint]

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 18) {
                glyph
                VStack(alignment: .leading, spacing: 4) {
                    Text(group?.name ?? label.map { $0.title } ?? L10n.text("All Sources")).font(.system(size: 27, weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.8)
                    if let group {
                        Text(L10n.text("%lld sources", group.count)).font(.system(size: 20)).opacity(0.55).lineLimit(1)
                    } else if let tags = label?.parts, !tags.isEmpty {
                        Text(tags.joined(separator: " · ")).font(.system(size: 20)).opacity(0.55).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        }
        .buttonStyle(Style(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("discover.titleSearch.source")
    }

    @ViewBuilder private var glyph: some View {
        let size: CGFloat = 60
        if group != nil {
            GlyphTile(symbol: "k-folder-blue", tint: .blue, size: size)
        } else if let label {
            let tint = Self.palette[label.title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % Self.palette.count]
            Text(label.symbol ?? String(label.title.prefix(1)).uppercased())
                .font(.system(size: label.symbol == nil ? 28 : 30, weight: .bold)).foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            Image(systemName: "square.grid.2x2.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private struct Style: ButtonStyle {
        let selected: Bool
        func makeBody(configuration: Configuration) -> some View { Card(configuration: configuration, selected: selected) }
        private struct Card: View {
            let configuration: ButtonStyleConfiguration
            let selected: Bool
            @Environment(\.isFocused) private var focused
            var body: some View {
                let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
                configuration.label
                    .foregroundStyle(focused ? Color.black : Color.white)
                    .glassSurface(focused ? .regular.tint(.white.opacity(0.92)).interactive() : .regular.interactive(), in: shape)
                    .overlay { if selected { shape.strokeBorder(Brand.accent, lineWidth: 4) } }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Brand.accent).offset(x: 10, y: -10)
                        }
                    }
                    .scaleEffect(configuration.isPressed ? 0.97 : focused ? 1.06 : 1)
                    .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, y: 14)
                    .animation(.easeOut(duration: 0.18), value: focused)
            }
        }
    }
}

/// The TV page's ground: near-black with the accent's glow at the top and a violet one at the foot.
private struct TitleSearchTVBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.02, green: 0.025, blue: 0.05)
            RadialGradient(colors: [Brand.accent.opacity(0.32), .clear], center: .topLeading, startRadius: 0, endRadius: 1100)
            RadialGradient(colors: [Color.purple.opacity(0.22), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 1000)
        }
        .ignoresSafeArea()
    }
}
#endif

/// What the viewer set for the title, under the page's source search: the keyword asked by, the one source asked, or that
/// the source chosen is gone and the search paused.
private struct DiscoverTitleSearchNote: View {
    let sources: DiscoverSources
    var body: some View {
        if !sources.chosenSourceGone, let keyword = sources.keyword {
            Text(L10n.text("Searching by “%@”", keyword)).font(.footnote).foregroundStyle(.secondary)
        }
        if let site = sources.onlySource {
            Text(L10n.text("Asking only %@", SourceLabel(site.name).text)).font(.footnote).foregroundStyle(.secondary)
        } else if !sources.chosenSourceGone, let group = sources.onlyGroup {
            Text(L10n.text("Asking only the sources in %@", group)).font(.footnote).foregroundStyle(.secondary)
        } else if sources.chosenSourceGone {
            Text(L10n.text("The selected source is unavailable. Choose another source or reset to default to search again."))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

#if os(iOS)
extension Color {
    /// The grouped background in `scheme`, fixed. A sheet's background resolves in the presenting page's scheme, and
    /// the detail page takes its scheme from the poster art: over light art the sheet was white while its rows, in the
    /// app's dark scheme, stayed dark, and its title and Done were white on white (owner, 12-22).
    static func groupedBackground(_ scheme: ColorScheme) -> Color {
        Color(uiColor: UIColor.systemGroupedBackground.resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)))
    }
}
#endif

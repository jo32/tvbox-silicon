import SwiftUI
import TVCore

/// Catalog browsing is independent of the subscription; opening a title can search the viewer's sources.
///
/// Every list here is kept on disk once it has loaded (`AnswerCache`, keyed by the app's language and the server): the
/// page opens on the kept lists at once and asks for new ones in the background, which replace them as they arrive. A
/// list that fails to load keeps the copy on screen. Pulling the page down or ↻ always asks again.
@MainActor @Observable final class DiscoverModel {
    /// One for the app's life, read from disk as the app opens (`DiscoverPreload`): the page is built again whenever it
    /// comes back (the Mac's sidebar, another profile) and the first time its tab is picked, and a model of its own had
    /// nothing to show on that first frame. The page's static shelves (Browse by Genre) drew alone at the top, then the
    /// hero and the shelves arrived a moment later and pushed them down the screen.
    static let shared = DiscoverModel()
    var featured: [TMDBCatalog.Item] {
        let charts = items(.featured).filter { $0.poster != nil }
        guard charts.isEmpty, featuredAnswered else { return Array(charts.prefix(10)) }
        return Array(items(.trending).filter { $0.poster != nil }.prefix(8))
    }
    /// One feed's titles, observed by themselves: a list landing redraws the shelves that show it, not the whole page.
    @MainActor @Observable final class Shelf { fileprivate(set) var page: TMDBCatalog.Page? }
    @ObservationIgnored private let shelves = Dictionary(uniqueKeysWithValues: DiscoverModel.feeds.map { ($0, Shelf()) })
    /// Every list. Reading it follows all of them: a single shelf reads `page(_:)`.
    var pages: [TMDBCatalog.Feed: TMDBCatalog.Page] { shelves.compactMapValues(\.page) }
    /// No list has a title.
    private(set) var empty = true
    private(set) var failures = Set<TMDBCatalog.Feed>()
    private(set) var collections: TMDBCatalog.Collections?
    private(set) var collectionsFailed = false
    private(set) var loading = false
    /// The first load finished. Before it the page is still loading, not empty: its first frame comes before `load` starts.
    private(set) var loaded = false
    /// The kept lists were read (or there were none): before then the page shows neither a spinner nor an empty state.
    private(set) var restored = false
    /// The featured charts answered once, with titles or not: until then the carousel doesn't fall back to trending.
    private(set) var featuredAnswered = false
    /// A manual refresh retries missing covers even if the charts answer with the same titles.
    private(set) var coverRefresh = 0
    /// Douban's hot lists, only fetched while their section is shown. A list that fails is just left out.
    private(set) var douban: [DoubanCatalog.Feed: [DoubanCatalog.Item]] = [:]
    /// This week's anime calendar; series are kept by region in DiscoverSeriesCalendars.
    private(set) var calendar: [TMDBCalendar.Kind: TMDBCalendar.Week] = [:]
    /// The followed series' schedules (the Following Calendar shelf), by TMDB id: the kept copies at once, then fresh ones.
    private(set) var following: [Int: AirSchedule] = [:]
    static let feeds: [TMDBCatalog.Feed] = [.featured, .trending, .nowPlaying, .onTheAir, .variety, .chinese, .television, .animation, .topMovies, .topTelevision, .family, .kids, .netflix, .disney, .appleTV, .hbo, .primeVideo, .paramountPlus, .warner, .universal, .paramount, .sony, .waltDisney]
    func page(_ feed: TMDBCatalog.Feed) -> TMDBCatalog.Page? { shelves[feed]?.page }
    func items(_ feed: TMDBCatalog.Feed) -> [TMDBCatalog.Item] { page(feed)?.items ?? [] }
    private func show(_ page: TMDBCatalog.Page?, _ feed: TMDBCatalog.Feed) {
        guard let shelf = shelves[feed] else { return }
        // The same titles again (most refreshes): nothing to draw.
        if let old = shelf.page, let page, old.items == page.items, old.totalPages == page.totalPages { return }
        if shelf.page == nil, page == nil { return }
        shelf.page = page
        let none = shelves.values.allSatisfy { $0.page?.items.isEmpty ?? true }
        if empty != none { empty = none }
    }

    /// Loads under way, by name.
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]
    /// One load of a kind at a time, which belongs to the model, not to the page that asked: a page built again while it
    /// loads (the app opening, the Mac's sidebar) took the first page's requests down with it, and its own ask was turned
    /// away because one was running, so Discover stayed empty. Everyone who asks waits for the one running; `again` (a
    /// refresh by hand) then runs once more.
    private func share(_ name: String, again: Bool, _ work: @escaping @MainActor () async -> Void) async {
        if let task = running[name] {
            await task.value
            guard again else { return }
            if let next = running[name] { return await next.value }
        }
        let task = Task {
            await work()
            running[name] = nil
        }
        running[name] = task
        await task.value
    }

    /// A kept list younger than this isn't asked for again when the page opens (the Worker builds its answers every
    /// 30 minutes; a list this young is what it would answer anyway).
    static let freshFor: TimeInterval = 5 * 60
    /// Back in the app after a while: lists this old are asked for again.
    static let foregroundFreshFor: TimeInterval = 30 * 60
    private let answers = AnswerCache.shared
    /// The language the lists are in: a change asks for every list again.
    private var language = TMDBMatch.language

    /// What people watch on Yingxia lately, hottest first (the Popular on Yingxia shelf). Empty until it loads, and when
    /// the server or TMDB doesn't answer: the shelf is just left out.
    private(set) var popular: [TMDBCatalog.Item] = []
    static let popularShown = 20

    /// The films and series still to come (the Coming Soon shelf, #9110). Empty until it loads, and when nothing answers.
    private(set) var upcoming: [TMDBCatalog.Item] = []

    private enum List {
        static func feed(_ feed: TMDBCatalog.Feed) -> String { "catalog.\(feed.rawValue)" }
        static let collections = "collections"
        static let animeCalendar = "calendar.anime"
        static func douban(_ feed: DoubanCatalog.Feed) -> String { "douban.\(feed.rawValue)" }
        static let popular = "popular"
        static let commented = "commented"
        static let upcoming = "catalog.upcoming"
    }
    private func key(_ list: String) -> String { AnswerCache.discoverKey(list, language: language) }

    /// The kept lists, read off the main thread and shown together, before anything is asked for.
    func restore() async {
        guard !restored else { return }
        // The app's opening read and the page's own ask for the same lists: one read, both wait for it.
        if let restoring { return await restoring.value }
        let task = Task { await read() }
        restoring = task
        await task.value
    }
    private var restoring: Task<Void, Never>?

    private func read() async {
        let language = language
        let feeds = Self.feeds
        let kept = await Task.detached(priority: .userInitiated) { Kept.read(language, feeds: feeds) }.value
        defer { restored = true }
        for (feed, kept) in kept.pages where page(feed) == nil { show(kept, feed) }
        if kept.pages[.featured] != nil { featuredAnswered = true }
        if collections == nil { collections = kept.collections }
        for (kind, week) in kept.calendar where calendar[kind] == nil && week.current() { calendar[kind] = week }
        for (feed, items) in kept.douban where douban[feed] == nil { douban[feed] = items }
        if popular.isEmpty { popular = kept.popular }
        if commented.isEmpty { commented = kept.commented }
        if upcoming.isEmpty { upcoming = kept.upcoming }
    }

    /// Everything kept for one language, as `restore` shows it.
    private struct Kept: Sendable {
        var pages: [TMDBCatalog.Feed: TMDBCatalog.Page] = [:]
        var collections: TMDBCatalog.Collections?
        var calendar: [TMDBCalendar.Kind: TMDBCalendar.Week] = [:]
        var douban: [DoubanCatalog.Feed: [DoubanCatalog.Item]] = [:]
        var popular: [TMDBCatalog.Item] = []
        var commented: [CommentedTitle] = []
        var upcoming: [TMDBCatalog.Item] = []

        static func read(_ language: String, feeds: [TMDBCatalog.Feed]) -> Kept {
            let answers = AnswerCache.shared
            func key(_ list: String) -> String { AnswerCache.discoverKey(list, language: language) }
            var kept = Kept()
            for feed in feeds { kept.pages[feed] = answers.kept(TMDBCatalog.Page.self, for: key(List.feed(feed)))?.value }
            kept.collections = answers.kept(TMDBCatalog.Collections.self, for: key(List.collections))?.value
            kept.calendar[.anime] = answers.kept(TMDBCalendar.Week.self, for: key(List.animeCalendar))?.value
            for feed in DoubanCatalog.Feed.allCases { kept.douban[feed] = answers.kept([DoubanCatalog.Item].self, for: key(List.douban(feed)))?.value }
            kept.popular = answers.kept([TMDBCatalog.Item].self, for: key(List.popular))?.value ?? []
            kept.commented = answers.kept([CommentedTitle].self, for: key(List.commented))?.value ?? []
            kept.upcoming = answers.kept([TMDBCatalog.Item].self, for: key(List.upcoming))?.value ?? []
            return kept
        }
    }

    func loadPopular(force: Bool = false, freshFor: TimeInterval = DiscoverModel.freshFor) async {
        await share("popular", again: force) { await self.fetchPopular(force: force, freshFor: freshFor) }
    }

    private func fetchPopular(force: Bool, freshFor: TimeInterval) async {
        await restore()
        let kept = popular
        let outcome = await answers.refresh(key(List.popular), freshFor: popular.isEmpty ? 0 : freshFor, force: force) {
            // Past the device's HTTP cache every time: the accounts site's edge stretches these answers' max-age to
            // 4 hours on a cache hit, and the list kept here already covers the time in between.
            let list = try await Audience.popular(reload: true)
            // A title TMDB has no Chinese name for keeps the kept list's, instead of flipping to its
            // original name as the fresh list lands (#10754).
            return await DiscoverTitles.items(list.works.compactMap { $0.title }.prefix(Self.popularShown)).compactMap { $0 }
                .keepingKeptNames(from: kept)
        }
        if case .fetched(let found) = outcome, popular != found { popular = found }
    }

    func loadUpcoming(force: Bool = false, freshFor: TimeInterval = DiscoverModel.freshFor) async {
        await share("upcoming", again: force) {
            await self.restore()
            let language = self.language
            let kept = self.upcoming
            let outcome = await self.answers.refresh(self.key(List.upcoming), freshFor: self.upcoming.isEmpty ? 0 : freshFor, force: force) {
                try await TMDBUpcoming.list(language: language, reload: force).keepingKeptNames(from: kept)
            }
            if case .fetched(let found) = outcome { self.upcoming = found }
        }
    }

    /// The titles people write about most on Yingxia lately, with their newest notes (the Most Commented on Yingxia shelf).
    /// Empty until it loads, and when the server or TMDB doesn't answer: the shelf is just left out.
    private(set) var commented: [CommentedTitle] = []

    func loadCommented(force: Bool = false, freshFor: TimeInterval = DiscoverModel.freshFor) async {
        await share("commented", again: force) { await self.fetchCommented(force: force, freshFor: freshFor) }
    }

    private func fetchCommented(force: Bool, freshFor: TimeInterval) async {
        await restore()
        let outcome = await answers.refresh(key(List.commented), freshFor: commented.isEmpty ? 0 : freshFor, force: force) {
            // Past the device's HTTP cache, as Popular's (above).
            let list = try await Audience.commented(reload: true)
            let entries = list.works.filter { $0.title != nil && !$0.notes.isEmpty }
            let found = await DiscoverTitles.items(entries.compactMap { $0.title })
            return zip(entries, found).compactMap { entry, item in item.map { CommentedTitle(item: $0, entry: entry) } }
        }
        if case .fetched(let found) = outcome { commented = found }
    }

    /// A note was reported or deleted: it leaves its card at once (and the card, with its last note). The kept copy loses
    /// it too, and is asked for again on the next visit.
    func dropNote(_ id: String) {
        commented = commented.compactMap { title in
            var title = title
            title.entry.notes.removeAll { $0.id == id }
            return title.entry.notes.isEmpty ? nil : title
        }
        answers.store(commented, for: key(List.commented), fetched: .distantPast)
    }


    /// Shows what is kept, then asks for each list not asked for within `freshFor` (all of them when `refresh`). A list
    /// that doesn't answer keeps its copy; only one with nothing to show counts as failed.
    /// `first`: the lists to ask for before the others, those nearest the top of the page.
    func load(refresh: Bool = false, freshFor: TimeInterval = DiscoverModel.freshFor, first: [TMDBCatalog.Feed] = []) async {
        if refresh { coverRefresh += 1 }
        let region = TMDBCalendar.Region.saved(in: Profiles.shared.currentDefaults)
        async let series = DiscoverSeriesCalendars.shared.load(region, refresh: refresh, freshFor: freshFor)
        await share("lists", again: refresh) { await self.fetchLists(refresh: refresh, freshFor: freshFor, first: first) }
        _ = await series
    }

    /// Lists asked for at once.
    private static let lanes = 8

    private func fetchLists(refresh: Bool, freshFor: TimeInterval, first: [TMDBCatalog.Feed]) async {
        if language != TMDBMatch.language {
            // The app's language changed: the lists on show are in the old one.
            language = TMDBMatch.language
            for feed in Self.feeds { show(nil, feed) }
            collections = nil; calendar = [:]; douban = [:]; popular = []; commented = []; upcoming = []
            featuredAnswered = false; restored = false; restoring = nil
        }
        loading = true
        defer { loading = false; loaded = true }
        await restore()
        let language = language
        let answers = answers
        func fresh(_ shown: Bool) -> TimeInterval { shown ? freshFor : 0 }
        var asked = Set<TMDBCatalog.Feed>()
        let pending = (first + Self.feeds).filter { asked.insert($0).inserted }.map { feed in (feed, key(List.feed(feed)), fresh(page(feed) != nil), page(feed)) }
        async let metadata = answers.refresh(key(List.collections), freshFor: fresh(collections != nil), force: refresh) {
            try await TMDBCatalog.collections(language: language, reload: refresh)
        }
        async let anime = answers.refresh(key(List.animeCalendar), freshFor: fresh(calendar[.anime] != nil), force: refresh) {
            try await TMDBCalendar.week(.anime, language: language, reload: refresh)
        }
        await withTaskGroup(of: (TMDBCatalog.Feed, AnswerCache.Outcome<TMDBCatalog.Page>).self) { group in
            var remaining = pending.makeIterator()
            func ask() {
                guard let (feed, key, freshFor, kept) = remaining.next() else { return }
                group.addTask {
                    (feed, await answers.refresh(key, freshFor: freshFor, force: refresh) {
                        // Merged before it is kept on disk, so the next visit opens on the Chinese
                        // name too, not only this one (#10754).
                        try await TMDBCatalog.page(feed, language: language, reload: refresh).keepingKeptNames(from: kept)
                    })
                }
            }
            for _ in 0..<Self.lanes { ask() }
            for await (feed, outcome) in group {
                ask()
                switch outcome {
                case .fetched(let page):
                    if feed == .featured { featuredAnswered = true }
                    show(page, feed)
                    if failures.contains(feed) { failures.remove(feed) }
                case .fresh:
                    if feed == .featured { featuredAnswered = true }
                case .failed:
                    if feed == .featured { featuredAnswered = true }
                    // The carousel falls back to Trending This Week instead (and before the Worker serves `featured`).
                    else if self.page(feed) == nil { failures.insert(feed) }
                }
            }
        }
        let outcomes = (metadata: await metadata, anime: await anime)
        if case .fetched(let week) = outcomes.anime { calendar[.anime] = week }
        switch outcomes.metadata {
        case .fetched(let fresh): collections = fresh; collectionsFailed = false
        case .fresh: collectionsFailed = false
        case .failed: collectionsFailed = collections == nil
        }
    }

    func loadFollowing(_ ids: [Int]) async {
        guard !ids.isEmpty else { following = [:]; return }
        let kept = await AirSchedules.shared.cached(ids)
        if following.isEmpty { following = kept }
        let fresh = await AirSchedules.shared.schedules(ids)
        if !Task.isCancelled { following = kept.merging(fresh) { _, new in new } }
    }

    func loadDouban(_ feeds: [DoubanCatalog.Feed], refresh: Bool = false, freshFor: TimeInterval = DiscoverModel.freshFor) async {
        await withTaskGroup(of: Void.self) { group in
            for feed in feeds {
                // A feed already on its way is shared, but turning another category on needn't wait for it.
                group.addTask {
                    guard !Task.isCancelled else { return }
                    await self.loadDoubanFeed(feed, refresh: refresh, freshFor: freshFor)
                }
            }
        }
    }

    private func loadDoubanFeed(_ feed: DoubanCatalog.Feed, refresh: Bool, freshFor: TimeInterval) async {
        await share(List.douban(feed), again: refresh) {
            await self.restore()
            let outcome = await self.answers.refresh(self.key(List.douban(feed)), freshFor: self.douban[feed] == nil ? 0 : freshFor, force: refresh) {
                do {
                    let items = try await DoubanCatalog.items(feed, reload: refresh)
                    // An empty list is no answer: the shelf keeps what it had.
                    guard !items.isEmpty else { throw URLError(.zeroByteResource) }
                    return items
                } catch {
                    if !(error is CancellationError) { Diagnostics.shared.record(.warning, "douban", "list=\(feed.rawValue) failed=\(String(reflecting: error))") }
                    throw error
                }
            }
            if case .fetched(let items) = outcome { self.douban[feed] = items }
        }
    }
}

/// Reads Discover's kept lists from disk as the app opens, so the page has them on its first frame however it is first
/// opened (its tab, the sidebar, a heading's link). Nothing is asked of the network here: the page does that once shown.
enum DiscoverPreload {
    #if os(tvOS)
    @MainActor static var featured: [TMDBCatalog.Item] { DiscoverModel.shared.featured }

    @MainActor static func featuredItem(_ key: String) async -> TMDBCatalog.Item? {
        await DiscoverModel.shared.restore()
        return featured.first { $0.key == key }
    }
    #endif

    @MainActor static func start() {
        let region = TMDBCalendar.Region.saved(in: Profiles.shared.currentDefaults)
        Task {
            async let series: Void = DiscoverSeriesCalendars.shared.restore(region)
            await DiscoverModel.shared.restore()
            await series
        }
    }
}

#if os(iOS)
/// Explore's lists for a layout project's script (PageData): the same ones, loaded and kept as the page's own are.
struct LayoutPageFeed: ViewModifier {
    let page: LayoutProject.Page
    let data: PageData
    private var model: DiscoverModel { .shared }
    private static let lists: [(TMDBCatalog.Feed, DiscoverSection?)] = [(.featured, .hero), (.trending, .trending), (.nowPlaying, .nowPlaying), (.onTheAir, .onTheAir), (.animation, .animation), (.topMovies, nil), (.topTelevision, nil), (.netflix, nil), (.disney, nil), (.appleTV, nil), (.hbo, nil)]
    @ViewBuilder func body(content: Content) -> some View {
        if page == .explore {
            content.task { await model.restore(); await model.load() }
                .onChange(of: Self.lists.map { model.items($0.0).map(\.key) }, initial: true) {
                    data.explore(Self.lists.map { feed, section in (feed.rawValue, section?.title ?? feed.title, feed == .featured ? model.featured : model.items(feed)) })
                }
        } else { content }
    }
}
#endif

/// Catalog layout: a 1.5:1 portrait hero, 17 pt gutters,
/// 116 × 174 pt covers, and a wider landscape rail for the weekly trend list.
struct DiscoverView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var systemScheme
    #if !os(tvOS)
    @StoredSetting(HeroTintPreference.key) private var usesPosterTint = HeroTintPreference.standard
    #else
    private let usesPosterTint = true
    #endif
    @State private var model = DiscoverModel.shared
    @State private var seriesCalendars = DiscoverSeriesCalendars.shared
    @StoredSetting(TMDBCalendar.Region.preferenceKey, store: Profiles.shared.currentDefaults) private var seriesRegion = TMDBCalendar.Region.all
    @State private var heroState = DiscoverHeroState()
    @State private var onScreen = false
    /// Following Calendar or Favorite Movies got its first title from a bell on this page (#9110): the shelf waits until
    /// another section is opened, as coming in above it would push the bell away from under the finger.
    @State private var held: Set<DiscoverSection> = []
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing = false
    @State private var searchShown = false
    /// Scrolled past the hero's foot: on the Mac the toolbar's scroll edge comes back.
    @State private var pastHero = false
    #if !os(tvOS)
    /// Who watched the hero's title, for the toolbar's faces.
    @State private var heroAudience: Audience.Summary?
    /// A refresh from the toolbar is under way (#6393): the button stays out of reach until it lands.
    @State private var refreshingCovers = false
    #endif
    @Environment(\.openRoute) private var openRoute
    #if os(tvOS)
    @FocusState private var tvFocus: DiscoverTVFocus?
    #endif
    @StoredSetting("discover.hiddenSections") private var hiddenSections = ""
    /// The shelves in the viewer's order (#3663), Featured Titles always first.
    @StoredSetting("discover.sectionOrder") private var sectionOrder = ""
    /// Douban's lists are in Chinese: shown by default only when the app is.
    @StoredSetting("discover.doubanShown") private var doubanShown = TMDBMatch.language.hasPrefix("zh")
    @StoredSetting("discover.doubanMoviesShown") private var doubanMoviesShown = true
    @StoredSetting("discover.doubanSeriesShown") private var doubanSeriesShown = true
    @StoredSetting("discover.doubanVarietyShown") private var doubanVarietyShown = true

    /// Keep the master switch (and its language-dependent default), independently of saved feed choices.
    private var activeDoubanFeeds: [DoubanCatalog.Feed] {
        DoubanCatalog.Feed.visible(master: doubanShown, movies: doubanMoviesShown,
                                   series: doubanSeriesShown, variety: doubanVarietyShown)
    }

    private func doubanFeedShown(_ feed: DoubanCatalog.Feed) -> Binding<Bool> {
        switch feed {
        case .movies: $doubanMoviesShown
        case .television: $doubanSeriesShown
        case .variety: $doubanVarietyShown
        }
    }
    /// IMDb's and Douban's charts of the day (#631), or this week's TMDB trending titles when those didn't load.
    /// Not trending while they still may: the carousel would change under the viewer.
    private var featured: [TMDBCatalog.Item] { model.featured }
    /// The carousel's titles as shown. A newer list (a background refresh) comes in only once its first cover is painted,
    /// and the title on show stays where the new list still has it: the hero doesn't go blank or jump under the viewer.
    @State private var heroItems: [TMDBCatalog.Item] = []
    private var hero: [TMDBCatalog.Item] { heroItems.isEmpty ? featured : heroItems }

    private func adopt(_ next: [TMDBCatalog.Item]) async {
        let shown = heroItems
        guard !shown.isEmpty, !next.isEmpty, next.map(\.key) != shown.map(\.key) else { heroItems = next; return }
        let current = heroState.id ?? shown.first?.key
        let stays = next.contains { $0.key == current }
        if !stays, let first = next.first, heroState.paints[first.key] == nil {
            let (details, paint) = await DiscoverHeroBackground.warm(first, wide: heroState.wide)
            guard !Task.isCancelled else { return }
            if let details { heroState.details[first.key] = details }
            heroState.keep(paint, for: first.key)
        }
        heroItems = next
        if !stays { heroState.id = nil }
    }

    var body: some View {
        // Turning Featured Titles off in Edit Layout also drops its backdrop, trailer and colours (#447).
        let heroShown = visible(.hero)
        // Edit Layout and the TMDB note sit at the foot of the page: under the spinner they showed for a moment on every
        // first visit, then the shelves pushed them away (#2036).
        let waiting = hero.isEmpty && (!model.restored || model.loading || !model.loaded)
        GeometryReader { proxy in
            let heroHeight = DiscoverLayout.heroHeight(proxy.size.width)
            #if os(tvOS)
            let words = heroHeight, leads = false
            #else
            let words = DiscoverLayout.heroWords(proxy.size), leads = DiscoverLayout.heroLeads(proxy.size)
            #endif
            ZStack(alignment: .top) {
                if heroShown {
                    DiscoverHeroBackground(state: heroState, items: hero, refresh: model.coverRefresh, width: proxy.size.width, height: heroHeight, leads: leads,
                                           // The search's cover is see-through (#2610): the trailer stops under it.
                                           active: onScreen && scenePhase == .active && !searchShown, usesPosterTint: usesPosterTint)
                } else {
                    DiscoverBackdrop(paint: nil, width: proxy.size.width, heroHeight: heroHeight, scrollY: 0, trailer: nil, playsTrailer: false, plainFollowsScheme: true)
                }
                ScrollView {
                    let sections = DiscoverSection.ordered(sectionOrder).filter { visible($0) && ($0 != .douban || !activeDoubanFeeds.isEmpty) }
                    let heroFirst = sections.first == .hero
                    VStack(alignment: .leading, spacing: 30) {
                        // Nothing before the kept lists were read (a moment, only when the app opens on this page): the
                        // spinner would flash over them, and the shelves that need no list (Browse by Genre) came first
                        // and were pushed down the screen when the hero and the other shelves arrived.
                        if model.restored {
                            if waiting {
                                ProgressView().frame(maxWidth: .infinity).frame(height: heroShown ? min(proxy.size.width * 1.5, 660) : 160)
                            }
                            #if os(iOS)
                            let names = (heroFirst ? ["hero"] : []) + (waiting ? [] : ["sources"]) + sections.dropFirst(heroFirst ? 1 : 0).map(\.rawValue) + ["foot"]
                            LayoutSections(page: .explore, sections: names, wide: leads, part: { name, _ in
                                switch name {
                                case "sources": waiting ? nil : AnyView(DiscoverSourceRows())
                                case "foot": AnyView(VStack(alignment: .leading, spacing: 30) { foot(waiting: waiting) })
                                default: DiscoverSection(rawValue: name).map { section in AnyView(DiscoverScope { sectionView(section, width: proxy.size.width, words: words, leads: leads) }) }
                                }
                            }) {
                                rows(sections, heroFirst: heroFirst, waiting: waiting, width: proxy.size.width, words: words, leads: leads)
                            }
                            #else
                            rows(sections, heroFirst: heroFirst, waiting: waiting, width: proxy.size.width, words: words, leads: leads)
                            #endif
                        }
                    }
                    .padding(.bottom, 28)
                    #if os(tvOS)
                    // Without the hero the first shelf would sit under the search button.
                    .padding(.top, heroShown ? 0 : 150)
                    #endif
                    .modifier(DiscoverScrollReader(space: "discoverScroll"))
                }
                .coordinateSpace(name: "discoverScroll")
                .modifier(DiscoverScrollObserver { value in
                    // Past the hero's foot the backdrop has faded out and nothing else follows the scroll: the offset
                    // stops there, so scrolling the shelves no longer draws the backdrop again on every frame (#3412).
                    let y = min(value, heroHeight)
                    if heroState.scrollY != y { heroState.scrollY = y }
                    // Only crossing the hero's foot changes the toolbar, so scrolling doesn't evaluate the page again.
                    // The first report can come before the page has a width (hero height 0): that isn't past the hero,
                    // and without scrolling no second report came, so the cover's toolbar items stayed hidden.
                    // Coming back it changes a bar's height later. On a closed iPhone Duo the cover's toolbar item is all its
                    // top bar holds: the bar came back with it, its inset moved the offset past the foot again, the bar
                    // left, and so on every frame, until iOS ended the app (#11662).
                    let past = heroHeight > 0 && value > words - 140 - (pastHero ? 100 : 0)
                    if pastHero != past { pastHero = past }
                })
                .scrollIndicators(.hidden)
                #if DEBUG
                .modifier(DiscoverQAAnchor())
                #endif
                .refreshable {
                    PosterRetry.shared.ask()
                    if visible(.upcoming) { Task { await model.loadUpcoming(force: true) } }
                    if visible(.following) { Task { await model.loadFollowing(store.followedShows.shows.map(\.id)) } }
                    let feeds = activeDoubanFeeds
                    if !feeds.isEmpty {
                        async let douban: Void = model.loadDouban(feeds, refresh: true)
                        await model.load(refresh: true)
                        await douban
                    } else { await model.load(refresh: true) }
                }
            }
            #if os(macOS)
            // The reader's own frame ignoring the safe area isn't enough on the Mac: what it holds still starts below the
            // window toolbar, leaving a band over the hero.
            .ignoresSafeArea(edges: heroShown ? .top : [])
            #endif
        }
        .modifier(DiscoverHeroTheme(state: heroState, hero: heroShown && usesPosterTint, systemScheme: systemScheme))
        .navigationTitle("")
        .onChange(of: seriesRegion) { _, region in
            Task { await seriesCalendars.load(region) }
        }
        #if !os(macOS)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        #if os(tvOS)
        .barsColorScheme(.dark)
        #else
        .barsColorScheme(heroShown && usesPosterTint ? (heroState.paint?.isDark == false ? .light : .dark) : (systemScheme == .light ? .light : .dark))
        #endif
        #endif
        #if os(tvOS)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 24) {
                // The assistant, once turned on in Settings (App/Agent).
                AssistantTVButton()
                Button { searchShown = true } label: {
                    Image(systemName: "text.magnifyingglass").font(.system(size: 28))
                        .frame(width: 76, height: 76).glassSurface(.regular, in: Circle())
                }.tileButton()
                    .focused($tvFocus, equals: .search)
                    .onMoveCommand { direction in
                        if direction == .down, heroShown, !hero.isEmpty {
                            tvFocus = .page(hero.firstIndex { $0.key == heroState.id } ?? 0)
                        }
                    }
                    .accessibilityLabel(L10n.text("Search Catalog"))
                    .accessibilityIdentifier("discover.home.search")
            }
                .padding(.trailing, 50)
                .frame(maxWidth: .infinity, alignment: .trailing).focusSection()
                .padding(.top, 50)
        }
        #else
        .toolbar {
            // Who watched the title on the cover, at the top left while the cover shows; opens its Audience page.
            // A toolbar item, not drawn on the cover: the cover runs under the bars, where the system blurs it.
            if audienceLineupsVisible, visible(.hero), !pastHero, let item = heroItem, let summary = heroAudience, !summary.people.isEmpty {
                ToolbarItem(placement: Self.audiencePlacement) {
                    RouteLink { AudienceView(item: item) } label: {
                        AudienceStack(summary: summary, size: 26, ring: .white.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(AudienceRow.caption(summary))
                    .accessibilityIdentifier("discover.hero.audience")
                }
            }
            // Also at the foot of the page; up here it is found without scrolling to the end (#3663).
            ToolbarItem(placement: .primaryAction) {
                // Titles, not bare pictures: iPadOS moves what the bar has no room for into its … menu, which lists
                // titles only and didn't open without one (#11091).
                Button { editing = true } label: { Label(L10n.text("Edit Layout"), systemImage: "slider.horizontal.3") }
                    .accessibilityLabel(L10n.text("Edit Layout"))
                    .accessibilityIdentifier("discover.editLayout")
            }
            // The covers asked for again, as pulling the page down does (#6393): the hero kept the same covers for
            // days, and a tap is easier to find than the pull.
            ToolbarItem(placement: .primaryAction) {
                Button { refreshCovers() } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }
                    .disabled(refreshingCovers)
                    .accessibilityLabel(L10n.text("Refresh"))
                    .accessibilityIdentifier("discover.refresh")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { searchShown = true } label: { Label(L10n.text("Search Catalog"), systemImage: "text.magnifyingglass") }
                    .accessibilityLabel(L10n.text("Search Catalog"))
                    .accessibilityIdentifier("discover.home.search")
            }
        }
        #endif
        .modifier(DiscoverSearchPresentation(isPresented: $searchShown))
        #if !os(tvOS)
        // A toolbar doesn't observe the line-up itself: this hands it over, and the page's state redraws the toolbar.
        .background {
            if audienceLineupsVisible, let key = heroItem?.key { AudienceReader(work: key) { heroAudience = $0 }.id(key) }
        }
        #endif
        #if os(tvOS)
        .ignoresSafeArea()
        #else
        // Only the hero runs under the status and navigation bars; without it the first shelf starts below them.
        .ignoresSafeArea(edges: heroShown ? .top : [])
        #endif
        #if os(macOS)
        .heroUnderToolbar(heroShown && !pastHero, scheme: usesPosterTint ? (heroState.paint?.isDark == false ? .light : .dark) : systemScheme)
        #endif
        .onAppear { onScreen = true }
        .onDisappear {
            onScreen = false
            // Not for a page opened from here: coming back finds the place it was left at.
            if store.section != .discover { held = [] }
        }
        .onChange(of: store.followedTitles.titles.isEmpty) { _, empty in if !empty, onScreen { held.insert(.favorites) } }
        .onChange(of: store.followedShows.shows.isEmpty) { _, empty in if !empty, onScreen { held.insert(.following) } }
        #if DEBUG && !os(macOS)
        .onAppear { QAFramePacing.startIfAsked() }
        #endif
        .task { await model.load(first: feedsInOrder) }
        .task(id: featured) { await adopt(featured) }
        // Back in the app after a while: lists that have aged are asked for again, in the background.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, onScreen else { return }
            Task {
                await model.load(freshFor: DiscoverModel.foregroundFreshFor)
                await model.loadDouban(activeDoubanFeeds, freshFor: DiscoverModel.foregroundFreshFor)
                if visible(.upcoming) { await model.loadUpcoming(freshFor: DiscoverModel.foregroundFreshFor) }
                if visible(.following) { await model.loadFollowing(store.followedShows.shows.map(\.id)) }
            }
        }
        .task(id: visible(.upcoming)) { if visible(.upcoming) { await model.loadUpcoming() } }
        .task(id: store.visibleHistory.isEmpty) { if !store.visibleHistory.isEmpty, visible(.popular) { await model.loadPopular() } }
        .task(id: store.visibleHistory.isEmpty) { if !store.visibleHistory.isEmpty, visible(.commented) { await model.loadCommented() } }
        .task(id: activeDoubanFeeds) { await model.loadDouban(activeDoubanFeeds) }
        #if DEBUG
        // `-qaPage douban-list:<movie_hot_gaia|tv_hot|show_hot>` opens that list's See All once it has loaded.
        .task(id: model.douban.count) {
            guard !QALaunch.openedDoubanList, let page = QALaunch.page, page.hasPrefix("douban-list:"),
                  let feed = DoubanCatalog.Feed(rawValue: String(page.dropFirst(12))), let items = model.douban[feed], !items.isEmpty
            else { return }
            QALaunch.openedDoubanList = true
            openRoute?(Route { AnyView(DoubanListView(feed: feed, initial: items)) })
        }
        #endif
        .task(id: store.followedShows.shows.map(\.id)) { if visible(.following) { await model.loadFollowing(store.followedShows.shows.map(\.id)) } }
        .modifier(DiscoverToastHost())
        #if DEBUG
        .task { await qaFollowing() }
        #endif
        .sheet(isPresented: $editing) {
            NavigationStack {
                DiscoverLayoutEditor(order: $sectionOrder, shown: shown, doubanFeedShown: doubanFeedShown)
                    .navigationTitle(L10n.text("Edit Layout"))
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { editing = false } } }
            }.preferredColorScheme(.dark).discoverSheetSize(width: 420, height: 620)
        }
    }

    /// The hero and the shelves, one under the other.
    @ViewBuilder private func rows(_ sections: [DiscoverSection], heroFirst: Bool, waiting: Bool, width: CGFloat, words: CGFloat, leads: Bool) -> some View {
        // The hero at the top stays out of the lazy stack: in it, the hero was thrown away whenever it
        // scrolled off and its pager built again on the way back up, a dropped frame or two each time.
        if heroFirst { sectionView(.hero, width: width, words: words, leads: leads) }
        DiscoverRows {
            // The sources the viewer added (#10953).
            if !waiting { DiscoverSourceRows() }
            ForEach(heroFirst ? Array(sections.dropFirst()) : sections) { section in
                DiscoverScope { sectionView(section, width: width, words: words, leads: leads) }
            }
            foot(waiting: waiting)
        }
    }

    /// What didn't load, Edit Layout and TMDB's note, under the shelves.
    @ViewBuilder private func foot(waiting: Bool) -> some View {
        if !model.failures.isEmpty || model.collectionsFailed {
            Button { Task { await model.load() } } label: {
                Label(L10n.text("Some lists couldn't load. Try again."), systemImage: "arrow.clockwise")
                    #if !os(tvOS)
                    .font(.subheadline).frame(maxWidth: .infinity).padding()
                    #endif
            }
            #if os(tvOS)
            .controlButton().frame(maxWidth: .infinity)
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityIdentifier("discover.retry")
        }
        if !model.loading, model.loaded, model.empty {
            EmptyResults(symbol: "film", title: L10n.text("No Titles Available"), message: L10n.text("Please try again later."),
                         // The failure row above already offers a retry.
                         action: model.failures.isEmpty && !model.collectionsFailed ? L10n.text("Try Again") : nil) { Task { await model.load() } }
        }
        if !waiting {
            Button { editing = true } label: {
                Label(L10n.text("Edit Layout"), systemImage: "slider.horizontal.3")
                    #if !os(tvOS)
                    .font(.subheadline).padding(18).glassSurface(.regular, in: Capsule())
                    #endif
            }
            // On tvOS .plain lays its focus platter under the glass capsule; one glass control instead.
            #if os(tvOS)
            .controlButton()
            #else
            .buttonStyle(.plain)
            #endif
            .frame(maxWidth: .infinity).padding(.top, 10)
            HStack(spacing: 8) {
                TMDBBadge()
                Text(L10n.text("This product uses the TMDB API but is not endorsed or certified by TMDB."))
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 20)
        }
    }

    /// The lists in the order the page shows them; those of hidden shelves are left to the end.
    private var feedsInOrder: [TMDBCatalog.Feed] {
        DiscoverSection.ordered(sectionOrder).filter(visible).flatMap { section -> [TMDBCatalog.Feed] in
            switch section {
            case .hero: [.featured]
            case .nowPlaying: [.nowPlaying]
            case .onTheAir: [.onTheAir]
            case .trending: [.trending]
            case .collections: [.variety, .chinese, .television]
            case .animation: [.animation]
            case .networks: [.netflix, .disney, .appleTV, .hbo, .primeVideo, .paramountPlus]
            case .genres: [.family, .animation, .kids]
            case .rankings: [.topTelevision, .topMovies]
            case .companies: [.warner, .universal, .paramount, .sony, .waltDisney]
            case .following, .favorites, .popular, .commented, .airingAnime, .airingSeries, .douban, .upcoming, .people: []
            }
        }
    }

    /// The title the hero shows.
    private var heroItem: TMDBCatalog.Item? {
        let key = heroState.id ?? hero.first?.key
        return hero.first { $0.key == key }
    }

    #if os(iOS)
    private static var audiencePlacement: ToolbarItemPlacement { .topBarLeading }
    #else
    private static var audiencePlacement: ToolbarItemPlacement { .navigation }
    #endif

    #if !os(tvOS)
    /// Asks every feed for its covers again, the same as pulling the page down (#6393).
    private func refreshCovers() {
        guard !refreshingCovers else { return }
        refreshingCovers = true
        PosterRetry.shared.ask()
        if visible(.upcoming) { Task { await model.loadUpcoming(force: true) } }
        if visible(.following) { Task { await model.loadFollowing(store.followedShows.shows.map(\.id)) } }
        Task {
            let feeds = activeDoubanFeeds
            if !feeds.isEmpty {
                async let douban: Void = model.loadDouban(feeds, refresh: true)
                await model.load(refresh: true)
                await douban
            } else {
                await model.load(refresh: true)
            }
            refreshingCovers = false
        }
    }
    #endif

    private func visible(_ section: DiscoverSection) -> Bool {
        section == .douban ? doubanShown : !hiddenSections.split(separator: ",").contains(Substring(section.rawValue))
    }

    /// Whether Edit Layout shows the section on the page.
    private func shown(_ section: DiscoverSection) -> Binding<Bool> {
        Binding(get: { visible(section) }, set: { shown in
            if section == .douban { doubanShown = shown; return }
            var hidden = Set(hiddenSections.split(separator: ",").map(String.init))
            if shown { hidden.remove(section.rawValue) } else { hidden.insert(section.rawValue) }
            hiddenSections = hidden.sorted().joined(separator: ",")
        })
    }

    @ViewBuilder private func sectionView(_ section: DiscoverSection, width: CGFloat, words: CGFloat, leads: Bool) -> some View {
        switch section {
        case .hero:
            if !hero.isEmpty {
                #if os(tvOS)
                DiscoverHeroCarousel(items: hero, state: heroState, width: width, height: words, leads: leads, tvFocus: $tvFocus).padding(.bottom, -15)
                #else
                DiscoverHeroCarousel(items: hero, state: heroState, width: width, height: words, leads: leads, usesPosterTint: usesPosterTint).padding(.bottom, -15)
                #endif
            }
        case .douban: doubanShelves
        case .upcoming: upcomingShelf
        case .following: if !held.contains(.following) { following }
        case .favorites: favorites
        case .popular: popularShelf
        case .commented: commentedShelf
        case .airingAnime: airing(.anime)
        case .airingSeries: airing(.tv)
        case .nowPlaying: shelf(.nowPlaying)
        case .onTheAir: shelf(.onTheAir)
        case .trending: shelf(.trending, landscape: true)
        case .collections: collections(width: width)
        case .animation: shelf(.animation)
        case .people: people
        case .networks: brands(model.collections?.networks ?? [], title: section.title, width: 302)
        case .genres: genreCards
        case .rankings: rankings(width: width)
        case .companies: brands(model.collections?.companies ?? [], title: section.title, width: 197, studio: true)
        }
    }

    #if DEBUG
    /// QA: `-qaFollowShows 261315,…` follows those TMDB series; `-qaDiscoverOpen tv:<id>|movie:<id>|following` opens that page.
    private func qaFollowing() async {
        let defaults = UserDefaults.standard
        if let ids = defaults.string(forKey: "qaFollowShows"), !DiscoverQA.followSeeded {
            DiscoverQA.followSeeded = true
            // Unstructured, so the page being rebuilt at launch (the Mac's sidebar) doesn't cancel it halfway.
            let followed = store.followedShows
            await Task { @MainActor in
                for id in ids.split(separator: ",").compactMap({ Int($0) }) where !followed.contains(id) {
                    guard let value = try? await TMDBMatch.details(.tv, id: id, season: nil) else { continue }
                    followed.follow(TMDBCatalog.Item(id: id, mediaType: .tv, name: value.name, originalName: value.originalName, year: value.year,
                                                     overview: value.overview, poster: value.poster, backdrop: value.backdrop, rating: value.rating, genreIDs: []))
                }
            }.value
        }
        // `-qaEditLayout 1` opens Edit Layout, for its switches.
        if defaults.bool(forKey: "qaEditLayout"), !DiscoverQA.layoutOpened {
            DiscoverQA.layoutOpened = true
            editing = true
        }
        if let page = defaults.string(forKey: "qaDiscoverOpen"), !DiscoverQA.pageOpened {
            DiscoverQA.pageOpened = true
            if page == "following" { openRoute?(Route { AnyView(DiscoverFollowingView()) }) }
            else if let colon = page.firstIndex(of: ":"), let type = TMDBMatch.MediaType(rawValue: String(page[..<colon])),
                    let id = Int(page[page.index(after: colon)...]) {
                let item = TMDBCatalog.Item(id: id, mediaType: type, name: "", originalName: "", year: nil, overview: "", poster: nil, backdrop: nil, rating: nil, genreIDs: [])
                openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
            }
        }
    }
    #endif

    /// The followed series (#1186), the next to air first, with when and which episodes; its heading opens the coming
    /// weeks. Only once the viewer follows something.
    @ViewBuilder private var following: some View {
        let shows = store.followedShows.shows
        if !shows.isEmpty {
            let today = DiscoverFollowing.today
            let entries = AirSchedule.upcoming(shows, schedules: model.following, today: today)
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                sectionHeading(DiscoverSection.following.title)
                DiscoverTVNativeShelf(entries: entries.map(DiscoverFollowing.entry), identifier: "following") { index in
                    if let index {
                        let show = entries[index].show
                        openRoute?(Route { AnyView(DiscoverDetailView(item: show.catalogItem)) })
                    } else {
                        let schedules = model.following
                        openRoute?(Route { AnyView(DiscoverFollowingView(initial: schedules)) })
                    }
                }.frame(height: DiscoverLayout.posterWidth * 1.5 + DiscoverLayout.captionHeight + 48)
                #else
                moreHeading(DiscoverSection.following.title, identifier: "discover.more.following") {
                    DiscoverFollowingView(initial: model.following)
                }
                DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(entries) { entry in
                            DiscoverFollowingLink(show: entry.show) {
                                DiscoverFollowingTile(show: entry.show, caption: DiscoverFollowing.caption(entry, today: today),
                                                      highlight: entry.day?.date == today).frame(width: DiscoverLayout.posterWidth)
                            }
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
            // Followed series are kept without scores: the Worker has them (`LibraryRatings`).
            .task(id: shows.map(\.id)) { await LibraryRatings.shared.load(shows.map(\.ratingTitle)) }
        }
    }

    /// What is still to come (#9110), soonest first, each under its day; its heading opens the list by month.
    @ViewBuilder private var upcomingShelf: some View {
        let items = DiscoverUpcoming.current(model.upcoming)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                sectionHeading(DiscoverSection.upcoming.title)
                DiscoverTVNativeShelf(entries: items.prefix(20).map(DiscoverUpcoming.entry), identifier: "upcoming") { index in
                    if let index {
                        openRoute?(Route { AnyView(DiscoverDetailView(item: items[index])) })
                    } else {
                        openRoute?(Route { AnyView(DiscoverUpcomingView(items: items)) })
                    }
                }.frame(height: DiscoverLayout.posterWidth * 1.5 + DiscoverLayout.captionHeight + 48)
                #else
                moreHeading(DiscoverSection.upcoming.title, identifier: "discover.more.upcoming") { DiscoverUpcomingView(items: items) }
                DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(items.prefix(20), id: \.key) { DiscoverUpcomingCard(item: $0).frame(width: DiscoverLayout.posterWidth) }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
        }
    }

    /// One layout choice for both lists, each newest first (#2782, #8574).
    @ViewBuilder private var favorites: some View {
        if !held.contains(.favorites) { favoriteShelf(store.followedTitles.titles, L10n.text("Favorite Movies")) }
        favoriteShelf(store.followedTitles.series.shows, L10n.text("Favorite TV Shows"))
    }

    @ViewBuilder private func favoriteShelf<Title: DiscoverFavorite>(_ titles: [Title], _ heading: String) -> some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeading(heading)
                #if os(tvOS)
                DiscoverTVRow {
                    ForEach(titles) { title in
                        DiscoverFavoriteLink(title: title) {
                            DiscoverFavoriteTile(title: title, width: DiscoverLayout.posterWidth)
                        }
                    }
                }
                #else
                DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(titles) { title in
                            DiscoverFavoriteLink(title: title) {
                                DiscoverFavoriteTile(title: title, width: DiscoverLayout.posterWidth)
                            }
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
            .task(id: titles.map(\.id)) { await LibraryRatings.shared.load(titles.map(\.ratingTitle)) }
        }
    }

    /// What people watch on Yingxia, hottest first (yingxia-accounts GET /v1/popular), for someone who has watched
    /// something here: the shelf recommends from what the others play. Left out without a watch history.
    @ViewBuilder private var popularShelf: some View {
        let items = model.popular
        if !items.isEmpty, !store.visibleHistory.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeading(DiscoverSection.popular.title)
                #if os(tvOS)
                DiscoverTVNativeShelf(items: items, identifier: "popular", landscape: false) { item in
                    if let item {
                        openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
                    } else {
                        // See All (the nil item), as the other native shelves open their full page (#8301).
                        openRoute?(Route { AnyView(PopularListView(items: items)) })
                    }
                }.frame(height: 330 + DiscoverLayout.captionHeight + 48)
                #else
                DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(items, id: \.key) { item in
                            RouteLink { DiscoverDetailView(item: item) } label: {
                                DiscoverTile(item: item, landscape: false).frame(width: DiscoverLayout.posterWidth)
                            }
                            .tmdbCardButton()
                            .accessibilityIdentifier("discover.title.popular.\(item.key)")
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
        }
    }

    /// The titles people write about most on Yingxia lately, each card with one of its newest notes and who wrote it
    /// (yingxia-accounts GET /v1/commented, App/DiscoverCommented.swift). Like Popular on Yingxia, only for someone
    /// with a watch history; left out while nobody has written anything.
    @ViewBuilder private var commentedShelf: some View {
        let titles = model.commented
        if !titles.isEmpty, !store.visibleHistory.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeading(DiscoverSection.commented.title)
                #if os(tvOS)
                DiscoverTVRow {
                    ForEach(titles) { title in DiscoverCommentCard(title: title, onRemove: model.dropNote) }
                }
                #else
                DiscoverRail(arrowCenter: DiscoverCommentCard.height / 2) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(titles) { title in DiscoverCommentCard(title: title, onRemove: model.dropNote) }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
            .padding(.bottom, 8)
        }
    }

    /// Today's anime or series from the one before the next to air, as a shelf; its heading opens the week.
    @ViewBuilder private func airing(_ kind: TMDBCalendar.Kind) -> some View {
        let selectedWeek = kind == .tv ? seriesCalendars.week(seriesRegion) : model.calendar[kind]
        if let week = selectedWeek, let today = week.today(), !today.items.isEmpty {
            let next = DiscoverAiring.next(today.items)
            let source = week.source
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                // The native row, as the TMDB shelves: Left from the first title brings out See All (the week page).
                sectionHeading(kind.shelfTitle)
                let items = DiscoverAiring.fromNow(today.items)
                DiscoverTVNativeShelf(entries: items.map { DiscoverAiring.entry($0, next: $0.id == next, source: source) },
                                      identifier: "calendar.\(kind.rawValue)") { index in
                    if let index {
                        let item = items[index]
                        openRoute?(Route { AnyView(DiscoverAiring.destination(item)) })
                    } else {
                        openRoute?(Route { AnyView(DiscoverCalendarView(initial: model.calendar, kind: kind)) })
                    }
                }.frame(height: DiscoverLayout.posterWidth * 1.5 + DiscoverLayout.captionHeight + 48)
                #else
                moreHeading(kind.shelfTitle, identifier: "discover.more.calendar.\(kind.rawValue)") {
                    DiscoverCalendarView(initial: model.calendar, kind: kind)
                }
                DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(DiscoverAiring.fromNow(today.items)) { item in
                            DiscoverAiringLink(item: item) {
                                DiscoverAiringTile(item: item, next: item.id == next, source: source)
                                    .frame(width: DiscoverLayout.posterWidth)
                            }
                            .accessibilityIdentifier("discover.calendar.\(item.id)")
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
            #if DEBUG
            .task {
                // QA: -qaCalendarOpen anime|tv opens the week page (with -qaCalendar for a local Worker).
                if kind == .anime, let value = UserDefaults.standard.string(forKey: "qaCalendarOpen"), !DiscoverQA.calendarOpened {
                    DiscoverQA.calendarOpened = true
                    let kind = TMDBCalendar.Kind(rawValue: value) ?? .anime
                    openRoute?(Route { AnyView(DiscoverCalendarView(initial: model.calendar, kind: kind)) })
                }
            }
            #endif
        }
    }

    #if !os(tvOS)
    /// A shelf's heading that opens its full list, as the TMDB shelves' do.
    private func moreHeading<Destination: View>(_ title: String, identifier: String,
                                                @ViewBuilder destination: @escaping @MainActor () -> Destination) -> some View {
        RouteLink(destination: destination) {
            HStack {
                Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
            }.frame(height: DiscoverLayout.headingHeight, alignment: .top).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, DiscoverLayout.gutter)
        .accessibilityIdentifier(identifier)
    }
    #endif

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .padding(.horizontal, DiscoverLayout.gutter)
    }

    @ViewBuilder private var people: some View {
        if let people = model.collections?.people, !people.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeading(L10n.text("People"))
                #if os(tvOS)
                // Round photos that take the system's focus lift and glass rim themselves, as in Rex: a card plate
                // drew a rectangle around the circle.
                DiscoverTVRow {
                    ForEach(people) { person in
                        RouteLink {
                            DiscoverPersonView(id: person.id, name: person.name, profile: person.profile)
                        } label: {
                            VStack(spacing: 16) {
                                PosterImage(url: person.profile, symbol: "person.fill").frame(width: 200, height: 200)
                                Text(ContentText.display(person.name)).font(.system(size: 26, weight: .medium)).lineLimit(1).cardCaption()
                            }.frame(width: 200)
                        }
                        .cardButton(.circle)
                        .accessibilityIdentifier("discover.person.\(person.id)")
                    }
                }
                #else
                DiscoverRail(arrowCenter: DiscoverLayout.personMiddle) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(people) { person in
                            RouteLink {
                                DiscoverPersonView(id: person.id, name: person.name, profile: person.profile)
                            } label: {
                                VStack(spacing: 7) {
                                    PosterImage(url: person.profile, symbol: "person.fill").frame(width: DiscoverLayout.personWidth, height: DiscoverLayout.personWidth).clipShape(Circle())
                                    Text(ContentText.display(person.name)).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                                }.frame(width: DiscoverLayout.personWidth)
                            }.tmdbCardButton()
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
        }
    }

    @ViewBuilder private func brands(_ brands: [TMDBCatalog.Brand], title: String, width: CGFloat, studio: Bool = false) -> some View {
        if !brands.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionHeading(title)
                #if os(tvOS)
                DiscoverTVRow {
                    ForEach(brands) { brand in
                        RouteLink { DiscoverBrowseView(title: brand.name, filter: brand.feed.brandFilter, logo: brand.logo) } label: {
                            if studio {
                                DiscoverTVStudioCard(brand: brand, backdrop: model.items(brand.feed).lazy.compactMap(\.backdrop).first)
                            } else {
                                DiscoverTVNetworkCard(brand: brand, items: Array(model.items(brand.feed).filter { $0.poster != nil }.prefix(9)))
                            }
                        }.panelCardButton(cornerRadius: studio ? 20 : 24).accessibilityLabel(brand.name)
                    }
                }
                #else
                DiscoverRail {
                    LazyHStack(spacing: 13) {
                        ForEach(brands) { brand in
                            RouteLink { DiscoverBrowseView(title: brand.name, filter: brand.feed.brandFilter, logo: brand.logo) } label: {
                                DiscoverBrandCard(brand: brand, items: Array(model.items(brand.feed).prefix(4)), width: width)
                            }.tmdbCardButton().accessibilityLabel(brand.name)
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
        }
    }

    private var genreCards: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeading(L10n.text("Browse by Genre"))
            #if os(tvOS)
            DiscoverTVRow {
                ForEach(genres) { genre in
                    RouteLink { DiscoverBrowseView(title: genre.title, filter: genre.filter) } label: {
                        DiscoverTVGenreCard(title: genre.title, posters: genre.posters)
                    }.panelCardButton(cornerRadius: 20).accessibilityIdentifier("discover.genre.\(genre.id)")
                }
            }
            #else
            DiscoverRail {
                // Lazy, as the other rails: an eager stack laid out every card of the row each time it scrolled in.
                LazyHStack(spacing: 13) {
                    // The same genres the TV row shows (#8447): the phone row stopped at three.
                    ForEach(genres) { genre in
                        RouteLink { DiscoverBrowseView(title: genre.title, filter: genre.filter) } label: {
                            HStack(spacing: 15) {
                                ZStack {
                                    ForEach(Array(genre.posters.prefix(3).enumerated()).reversed(), id: \.offset) { index, url in
                                        PosterImage(url: url).frame(width: 49, height: 73).clipShape(RoundedRectangle(cornerRadius: 6))
                                            .rotationEffect(.degrees(Double(index) * 5)).offset(x: CGFloat(index) * 9)
                                    }
                                }.frame(width: 72, height: 80)
                                Text(genre.title).font(.system(size: 19, weight: .semibold)).lineLimit(2)
                            }
                            .frame(width: 197, height: 92).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 22))
                        }.tmdbCardButton().accessibilityIdentifier("discover.genre.\(genre.id)")
                    }
                }.padding(.horizontal, DiscoverLayout.gutter)
            }
            #endif
        }
    }

    /// Family, animation and kids from their own feeds, then the common genres with covers from every loaded row.
    private var genres: [DiscoverTVGenre] {
        let feeds: [(TMDBCatalog.Feed, Int, TMDBMatch.MediaType)] = [(.family, 10751, .movie), (.animation, 16, .tv), (.kids, 10762, .tv)]
        var genres = feeds.map { feed, id, type in DiscoverTVGenre(id: id, title: feed.title, filter: .genre(id, type: type), posters: model.items(feed).compactMap(\.poster)) }
        let loaded = model.pages.values.flatMap(\.items)
        for id in [878, 28, 35, 80, 18, 9648, 53, 27, 10749, 14, 12, 99] where !genres.contains(where: { $0.id == id }) {
            var seen = Set<URL>()
            let posters = loaded.filter { $0.genreIDs.contains(id) }.compactMap(\.poster).filter { seen.insert($0).inserted }
            guard posters.count >= 3, let name = DiscoverGenres.names[id] else { continue }
            genres.append(DiscoverTVGenre(id: id, title: L10n.text(name), filter: .genre(id, type: .movie), posters: posters))
        }
        return genres
    }

    private func rankings(width: CGFloat) -> some View {
        #if os(tvOS)
        DiscoverTVRow {
            ForEach([TMDBCatalog.Feed.topTelevision, .topMovies], id: \.self) { feed in
                RouteLink { DiscoverListView(feed: feed, initial: model.page(feed)) } label: {
                    DiscoverTVRankingCard(title: feed.title, items: Array(model.items(feed).filter { $0.poster != nil }.prefix(18)))
                }.panelCardButton(cornerRadius: 28).accessibilityIdentifier("discover.ranking.\(feed.rawValue)")
            }
        }
        #else
        DiscoverRail {
            LazyHStack(spacing: 13) {
                ForEach([TMDBCatalog.Feed.topTelevision, .topMovies], id: \.self) { feed in
                    RouteLink { DiscoverListView(feed: feed, initial: model.page(feed)) } label: {
                        DiscoverRankingCard(feed: feed, items: Array(model.items(feed).prefix(15)), width: min(width - 33, 520))
                    }.tmdbCardButton()
                }
            }.padding(.horizontal, DiscoverLayout.gutter)
        }
        #endif
    }

    /// Douban's hot lists, captioned with Douban's score. A title opens as the TMDB one it matches.
    private var doubanShelves: some View {
        VStack(alignment: .leading, spacing: 30) {
            ForEach(activeDoubanFeeds, id: \.self) { feed in
                let items = model.douban[feed] ?? []
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        #if os(tvOS)
                        // The native row, as the TMDB shelves: Left from the first title brings out See All.
                        sectionHeading(feed.title)
                        DiscoverTVNativeShelf(entries: items.map { .init(key: $0.id, title: $0.title, detail: $0.year.map(String.init) ?? "",
                                                                             image: $0.cover, ratings: $0.ratingValues, faces: .douban($0)) },
                                              identifier: "douban.\(feed.rawValue)") { index in
                            if let index {
                                let item = items[index]
                                openRoute?(Route { AnyView(DoubanTitleView(item: item)) })
                            } else {
                                openRoute?(Route { AnyView(DoubanListView(feed: feed, initial: items)) })
                            }
                        }.frame(height: DiscoverLayout.posterWidth * 1.5 + DiscoverLayout.captionHeight + 48)
                        #else
                        moreHeading(feed.title, identifier: "discover.more.douban.\(feed.rawValue)") {
                            DoubanListView(feed: feed, initial: items)
                        }
                        DiscoverRail(arrowCenter: DiscoverLayout.posterMiddle) {
                            LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                                ForEach(items) { item in
                                    RouteLink { DoubanTitleView(item: item) } label: {
                                        // A light page with Featured Titles off (#4291): the captions' white would vanish.
                                        DoubanTile(item: item, light: !visible(.hero) && systemScheme == .light).frame(width: DiscoverLayout.posterWidth)
                                    }
                                    .tmdbCardButton()
                                    .accessibilityIdentifier("discover.douban.\(feed.rawValue).\(item.id)")
                                }
                            }.padding(.horizontal, DiscoverLayout.gutter)
                        }
                        #endif
                    }
                }
            }
        }
    }

    @ViewBuilder private func shelf(_ feed: TMDBCatalog.Feed, landscape: Bool = false) -> some View {
        let items = model.items(feed)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                sectionHeading(feed.title)
                #else
                RouteLink { DiscoverListView(feed: feed, initial: model.page(feed)) } label: {
                    HStack {
                        Text(feed.title).font(.system(size: DiscoverLayout.heading, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
                    }.frame(height: DiscoverLayout.headingHeight, alignment: .top).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.horizontal, DiscoverLayout.gutter)
                .accessibilityIdentifier("discover.more.\(feed.rawValue)")
                #endif
                #if os(tvOS)
                DiscoverTVShelf(feed: feed, items: items, initial: model.page(feed), landscape: landscape)
                #else
                DiscoverRail(arrowCenter: landscape ? DiscoverLayout.landscapeMiddle : DiscoverLayout.posterMiddle) {
                    LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                        ForEach(items, id: \.key) { item in
                            RouteLink { DiscoverDetailView(item: item) } label: {
                                DiscoverTile(item: item, landscape: landscape)
                                    .frame(width: landscape ? DiscoverLayout.landscapeWidth : DiscoverLayout.posterWidth)
                            }
                            .tmdbCardButton()
                            .accessibilityIdentifier("discover.title.\(feed.rawValue).\(item.key)")
                        }
                    }.padding(.horizontal, DiscoverLayout.gutter)
                }
                #endif
            }
        }
    }

    @ViewBuilder private func collections(width: CGFloat) -> some View {
        let feeds: [TMDBCatalog.Feed] = [.variety, .chinese, .television]
        if feeds.contains(where: { !model.items($0).isEmpty }) {
            #if os(tvOS)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 50) {
                    ForEach(feeds.filter { !model.items($0).isEmpty }, id: \.self) { feed in
                        DiscoverTVCollection(feed: feed, items: Array(model.items(feed).prefix(10)))
                    }
                }.padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
            }.scrollClipDisabled().focusSection()
            #else
            DiscoverRail {
                // Lazy: each collection card holds a rail of its own, and an eager stack laid out every card and every
                // title in them whenever the row scrolled into view (35-45 ms on an M5 simulator, many dropped frames).
                LazyHStack(spacing: 13) {
                    ForEach(feeds, id: \.self) { feed in
                        if !model.items(feed).isEmpty {
                            DiscoverCollection(feed: feed, items: Array(model.items(feed).prefix(8)))
                                .frame(width: min(width - 33, 520))
                        }
                    }
                }.padding(.horizontal, DiscoverLayout.gutter)
            }
            #endif
        }
    }
}

/// Interaction state is read only by the hero and its background. A scroll offset or page
/// change must not re-evaluate all of the poster rails and their navigation destinations.
@MainActor @Observable private final class DiscoverHeroState {
    var id: String? {
        didSet {
            // A jump past the covers at hand (a page dot): the last title's stays until the new one is painted.
            guard id != oldValue, paints[id ?? firstKey ?? ""] == nil else { return }
            if let last = paints[oldValue ?? firstKey ?? ""] { standIn = last }
        }
    }
    var scrollY: CGFloat = 0
    var details: [String: TMDBMatch.Details] = [:]
    /// Hero trailer audio mute state (#6914): muted by default until the viewer unmutes.
    var trailerMuted = true
    var trailerPlaying = false
    /// The covers of the title on show and its neighbours (`near`); the others' files wait on disk.
    private(set) var paints: [String: DiscoverPaint] = [:]
    private var standIn: DiscoverPaint?
    var firstKey: String?
    /// What the covers at hand were loaded for: another list, a refresh or another shape loads them all again.
    @ObservationIgnored var loadedFor: AnyHashable?
    /// Titles whose details and file were asked for since.
    @ObservationIgnored var fetched: Set<String> = []
    /// Titles whose cover was painted since.
    @ObservationIgnored var painted: Set<String> = []

    /// How many titles to each side keep a painted cover. The Mac moves one at a time; a swipe or the remote can run
    /// through a few before the next covers are in.
    #if os(macOS)
    static let reach = 1
    #else
    static let reach = 2
    #endif
    /// The title on show, then its neighbours, nearest first; the ends meet, as the Mac's arrows do.
    static func near(_ index: Int, of count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var seen = Set<Int>()
        return ([0] + (1...reach).flatMap { [$0, -$0] }).map { ((index + $0) % count + count) % count }.filter { seen.insert($0).inserted }
    }

    func keep(_ paint: DiscoverPaint?, for key: String) {
        if let paint {
            paints[key] = paint
            if failed.contains(key) { failed.remove(key) }
            if key == id ?? firstKey, standIn != nil { standIn = nil }
        } else if paints[key] == nil { failed.insert(key) }
    }
    /// Lets go of every cover but these titles'.
    func trim(to keys: Set<String>) {
        let gone = paints.keys.filter { !keys.contains($0) }
        guard !gone.isEmpty else { return }
        var kept = paints
        for key in gone { kept[key] = nil }
        paints = kept
    }
    /// The hero is wider than tall, as its background last loaded the covers.
    @ObservationIgnored var wide = false
    var pageProgress: CGFloat = 0
    var dragging = false
    var paint: DiscoverPaint? { paints[id ?? firstKey ?? ""] ?? standIn ?? paints[firstKey ?? ""] }
    var trailer: TMDBMatch.Trailer? { details[id ?? firstKey ?? ""]?.trailer }
    /// Titles whose cover could not be loaded.
    var failed: Set<String> = []
    var coverFailed: Bool {
        let keys = [id, firstKey].compactMap { $0 }
        return paint == nil && !keys.isEmpty && keys.allSatisfy(failed.contains)
    }
}

private struct DiscoverHeroTheme: ViewModifier {
    let state: DiscoverHeroState
    /// Off: Featured Titles is hidden, so there is no dark poster behind the shelves.
    let hero: Bool
    let systemScheme: ColorScheme
    func body(content: Content) -> some View {
        #if os(tvOS)
        content.foregroundStyle(.white).environment(\.colorScheme, .dark)
        #else
        // With the hero off, follow the chosen appearance: a light-mode viewer otherwise got a black
        // Discover page while every other tab stayed light (#4291). With it on, keep the hero's own
        // light/dark choice so the white ink still reads over the poster.
        let light = hero ? (state.paint?.isDark == false) : (systemScheme == .light)
        content.foregroundStyle(light ? Color.black : Color.white)
            .environment(\.colorScheme, light ? .light : .dark)
        #endif
    }
}

private struct DiscoverHeroBackground: View {
    /// A refreshed list can keep its first title while replacing later titles or their artwork.
    private struct CoverRequest: Hashable {
        let items: [TMDBCatalog.Item]
        let refresh: Int
        /// The hero turned wide or upright (an iPad window resized, a phone turned): the other picture fits it.
        let wide: Bool
    }
    /// The covers wanted now: those around the title on show.
    private struct Window: Hashable { let covers: CoverRequest, id: String? }

    /// Whether the hero plays its trailer by itself (#6905).
    @StoredSetting("discover.autoplayTrailers") private var autoplaysTrailers = true
    let state: DiscoverHeroState
    let items: [TMDBCatalog.Item]
    let refresh: Int
    let width: CGFloat
    let height: CGFloat
    let leads: Bool
    let active: Bool
    let usesPosterTint: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if state.dragging, !items.isEmpty {
                let (first, next, mix) = HeroLoop.blend(at: Double(state.pageProgress), count: items.count)
                ZStack {
                    DiscoverBackdrop(paint: state.paints[items[first].key] ?? state.paint, width: width, heroHeight: height, scrollY: state.scrollY,
                                     trailer: nil, playsTrailer: false, usesPosterTint: usesPosterTint, fitsWidth: height > width, shadesLeading: leads)
                    // Faded as one picture: an opacity on the backdrop's layers one by one (its colour, the cover, the foot's
                    // fade) let the next colour through the cover's foot three times over and through the page under it once,
                    // a seam at the hero's foot while swiping (#6577).
                    DiscoverBackdrop(paint: state.paints[items[next].key] ?? state.paint, width: width, heroHeight: height, scrollY: state.scrollY,
                                     trailer: nil, playsTrailer: false, usesPosterTint: usesPosterTint, fitsWidth: height > width, shadesLeading: leads).compositingGroup().opacity(mix)
                }
            } else {
                DiscoverBackdrop(paint: state.paint, width: width, heroHeight: height, scrollY: state.scrollY,
                                 trailer: state.trailer, playsTrailer: autoplaysTrailers && active && state.scrollY < height * 0.35,
                                 usesPosterTint: usesPosterTint, heroCover: true, coverFailed: state.coverFailed,
                                 // The portrait hero (a phone held upright) shows the whole cover from its top, as Watch Now
                                 // and a title's page do, not zoomed in by a fifth, which cut off its top and sides.
                                 fitsWidth: height > width, shadesLeading: leads,
                                 trailerMuted: state.trailerMuted, trailerReadyChanged: { state.trailerPlaying = $0 })
                #if os(tvOS)
                    .id(state.id ?? items.first?.key)
                    .transition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.id)
                #endif
            }
        }
            .task(id: Window(covers: CoverRequest(items: items, refresh: refresh, wide: width > height), id: state.id)) {
                let wide = width > height
                state.wide = wide
                if state.firstKey != items.first?.key { state.firstKey = items.first?.key }
                let covers = AnyHashable(CoverRequest(items: items, refresh: refresh, wide: wide))
                if state.loadedFor != covers { state.loadedFor = covers; state.fetched = []; state.painted = [] }
                let near = DiscoverHeroState.near(items.firstIndex { $0.key == state.id } ?? 0, of: items.count).map { items[$0] }
                let nearKeys = Set(near.map(\.key))
                state.trim(to: nearKeys)
                state.painted.formIntersection(nearKeys)
                // A small bounded warm-up runs outside the main actor. Cache logos and processed covers before a swipe so
                // the drag itself performs no image decode or network work: the title on show and its neighbours are
                // painted, the rest only fetched, their pixels being a few MB each.
                let wanted = near.filter { !state.painted.contains($0.key) }.map { ($0, true) }
                    + items.filter { !nearKeys.contains($0.key) && !state.fetched.contains($0.key) }.map { ($0, false) }
                await withTaskGroup(of: (String, TMDBMatch.Details?, DiscoverPaint?, Bool).self) { group in
                    var remaining = wanted.makeIterator()
                    func enqueue(_ next: (TMDBCatalog.Item, Bool)) {
                        let (item, paints) = next
                        group.addTask {
                            let (details, paint) = await Self.warm(item, wide: wide, paints: paints)
                            return (item.key, details, paint, paints)
                        }
                    }
                    for _ in 0..<2 { if let item = remaining.next() { enqueue(item) } }
                    for await (key, details, paint, painted) in group {
                        guard !Task.isCancelled else { group.cancelAll(); break }
                        if let details, state.details[key] != details { state.details[key] = details }
                        state.fetched.insert(key)
                        if painted { state.painted.insert(key); state.keep(paint, for: key) }
                        if let item = remaining.next() { enqueue(item) }
                    }
                }
            }
    }
}

extension DiscoverHeroBackground {
    /// One title's details and painted cover, as the hero shows them: each platform's choice of picture.
    /// The details are kept on disk (a day before they are asked for again, three at most), so the next launch shows the
    /// title's logo and picture at once.
    /// Without `paints` the cover's file is only put on disk.
    nonisolated static func warm(_ item: TMDBCatalog.Item, wide: Bool, paints: Bool = true) async -> (TMDBMatch.Details?, DiscoverPaint?) {
        let key = AnswerCache.discoverKey("details.\(item.key)")
        let kept = AnswerCache.shared.kept(TMDBMatch.Details.self, for: key)
        var details = kept.flatMap { $0.age() < 86400 && $0.age() >= 0 ? $0.value : nil }
        if details == nil {
            if let fetched = try? await TMDBMatch.details(item.mediaType, id: item.id, season: nil) {
                details = fetched
                AnswerCache.shared.store(fetched, for: key, keep: 3 * 86400)
            } else {
                details = kept?.value
            }
        }
        #if os(tvOS)
        let candidates = [details?.backdrop, item.backdrop, item.poster]
        #elseif os(macOS)
        // The Mac hero is as wide as Apple TV's: prefer the landscape backdrop there too, so the
        // whole picture shows instead of a portrait poster cropped to its middle (#6795).
        let candidates = [details?.backdrop, item.backdrop, details?.heroPoster, item.poster]
        #else
        // A wide hero (an iPad's) takes the landscape backdrop as the Mac's does: the poster, zoomed to fill it, showed
        // only a strip of its middle, faces cut in half. An upright one shows the poster.
        let candidates = wide ? [details?.backdrop, item.backdrop, details?.heroPoster, item.poster] : [details?.heroPoster, item.poster]
        #endif
        // A missing or failed first choice must not leave the hero on a flat colour (#4564):
        // try each cover in order, skipping repeats so a failed URL isn't fetched twice.
        var seen = Set<URL>()
        var paint: DiscoverPaint?
        for url in candidates.compactMap({ $0 }) {
            guard seen.insert(url).inserted else { continue }
            guard paints else {
                if await DiscoverPainter.fetch(url) { break }
                continue
            }
            paint = await DiscoverPainter.shared.paint(url)
            if paint != nil { break }
        }
        return (details, paint)
    }
}

private struct DiscoverHeroCarousel: View {
    let items: [TMDBCatalog.Item]
    let state: DiscoverHeroState
    let width: CGFloat
    let height: CGFloat
    let leads: Bool
    #if !os(tvOS)
    var usesPosterTint = true
    @Environment(\.colorScheme) private var scheme
    #endif
    #if os(iOS)
    @State private var cover = CoverZoom()
    #elseif os(macOS)
    @State private var hovering = false
    @State private var drag = MacHeroDrag()
    @Environment(\.openRoute) private var openRoute
    #endif
    #if os(tvOS)
    var tvFocus: FocusState<DiscoverTVFocus?>.Binding
    #endif
    var body: some View {
        let selectedID = state.id ?? items.first?.key
        ZStack(alignment: .bottom) {
            #if os(tvOS)
            DiscoverTVHeroPager(items: items, details: state.details, selection: Binding(get: { selectedID }, set: { state.id = $0 }), focus: tvFocus)
                .frame(width: width, height: height)
            #elseif os(iOS)
            DiscoverNativeHeroPager(items: items, details: state.details, dark: usesPosterTint ? (state.paint?.isDark ?? true) : (scheme == .dark), leads: leads, selection: Binding(get: { selectedID }, set: { state.id = $0 }),
                                    progress: { state.pageProgress = $0 }, dragging: { state.dragging = $0 }, cover: cover)
                // The whole banner: its picture is the page's backdrop, so there is no cover of its own to mark.
                .zoomCover(cornerRadius: 0).environment(\.coverZoom, cover)
            #elseif os(macOS)
            // One title at a time: in the split view's detail a horizontal scroll view takes the sidebar's width as
            // a content inset, which shifted every page. The arrows, the dots and a drag (a finger's on a touch display)
            // move between titles.
            let index = items.firstIndex { $0.key == selectedID } ?? 0
            // A plain button pushes the title: a NavigationLink here also took the clicks on the arrows over it, so
            // an arrow moved to the next title and then opened it.
            ZStack {
                MacHeroPager(ids: items.map(\.key), index: index, width: width, height: height, drag: drag,
                             progress: { state.pageProgress = $0 }, dragging: { state.dragging = $0 }, select: { state.id = items[$0].key }) { at in
                    let item = items[at]
                    Button {
                        guard !drag.moved else { return }
                        openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
                    } label: {
                        DiscoverHero(item: item, details: state.details[item.key], leads: leads)
                            .frame(width: width, height: height)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("discover.hero.\(item.key)")
                }
                HStack {
                    heroArrow("chevron.left", label: L10n.text("Previous"), to: index - 1)
                    Spacer()
                    heroArrow("chevron.right", label: L10n.text("Next"), to: index + 1)
                }.padding(.horizontal, 20).padding(.bottom, leads ? HeroLeadingLogo.clearance : 0).frame(maxHeight: .infinity, alignment: leads ? .bottom : .center).opacity(hovering ? 1 : 0).animation(.easeOut(duration: 0.2), value: hovering)
            }
            .onHover { hovering = $0 }
            #else
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(items, id: \.key) { item in
                        RouteLink { DiscoverDetailView(item: item) } label: {
                            DiscoverHero(item: item, details: state.details[item.key], leads: leads)
                                .frame(width: width, height: height)
                        }
                        .buttonStyle(.plain).id(item.key)
                        .accessibilityIdentifier("discover.hero.\(item.key)")
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: Binding(get: { state.id ?? items.first?.key }, set: { state.id = $0 }))
            .scrollIndicators(.hidden)
            #endif
            #if os(iOS)
            DiscoverPageControl(count: items.count, selection: Binding(get: {
                items.firstIndex { $0.key == (state.id ?? items.first?.key) } ?? 0
            }, set: { index in
                guard items.indices.contains(index) else { return }
                state.dragging = true
                withAnimation(.easeInOut(duration: 0.35)) { state.id = items[index].key }
            })).frame(height: 24).padding(.bottom, 0)
            #elseif os(tvOS)
            // The tvOS pager supplies a focusable group of page dots.
            #else
            HStack(spacing: 8) {
                ForEach(items, id: \.key) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.35)) { state.id = item.key }
                    } label: {
                        Circle().fill(Color.primary.opacity(item.key == (state.id ?? items.first?.key) ? 1 : 0.3))
                            .frame(width: 7, height: 7).frame(width: 18, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.name)
                    .accessibilityIdentifier("discover.pageDot.\(item.key)")
                    .accessibilityAddTraits(item.key == (state.id ?? items.first?.key) ? [.isSelected] : [])
                }
            }.padding(.bottom, 0)
            #endif
            #if !os(tvOS)
            if state.trailerPlaying {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        state.trailerMuted.toggle()
                    } label: {
                        Image(systemName: state.trailerMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .glassSurface(.regular.interactive(), in: Circle())
                    .accessibilityLabel(L10n.text(state.trailerMuted ? "Unmute" : "Mute"))
                    .accessibilityIdentifier("discover.hero.mute")
                    .transition(.opacity)
                }
                .padding(.horizontal, DiscoverLayout.gutter)
                .padding(.bottom, 10)
            }
            #endif
        }
        .animation(.easeOut(duration: 0.3), value: state.trailerPlaying)
        .frame(height: height)
        // On tvOS who watched the title on show follows its scores (DiscoverTVHeroPager); elsewhere the faces are a
        // toolbar item (DiscoverView.heroAudience).
    }

    #if os(macOS)
    private func heroArrow(_ symbol: String, label: String, to index: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.35)) { state.id = items[(index + items.count) % items.count].key }
        } label: {
            // A plain button takes clicks only on what it draws: without the shape a click between the chevron's
            // strokes fell through to the title under it and opened that.
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44).glassSurface(.regular, in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
    #endif
}

#if os(iOS)
/// Native paging keeps touch tracking and deceleration in UIKit. Cells and destinations stay
/// stable while the finger moves; SwiftUI receives only the final selection and backdrop progress.
private struct DiscoverNativeHeroPager: UIViewRepresentable {
    @Environment(\.openRoute) private var openRoute
    let items: [TMDBCatalog.Item]
    let details: [String: TMDBMatch.Details]
    let dark: Bool
    let leads: Bool
    @Binding var selection: String?
    let progress: (CGFloat) -> Void
    let dragging: (Bool) -> Void
    let cover: CoverZoom

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0; layout.minimumInteritemSpacing = 0
        let view = HeroPagerCollectionView(frame: .zero, collectionViewLayout: layout)
        view.page = { [weak coordinator = context.coordinator] in coordinator?.selectedPage ?? 0 }
        view.settle = { [weak coordinator = context.coordinator] in coordinator?.settle($0) }
        view.backgroundColor = .clear; view.isPagingEnabled = true
        view.isDirectionalLockEnabled = true; view.decelerationRate = .fast
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.dataSource = context.coordinator; view.delegate = context.coordinator
        view.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "hero")
        return view
    }
    func updateUIView(_ view: UICollectionView, context: Context) {
        let previous = context.coordinator.parent
        context.coordinator.parent = self
        if previous.items != items || previous.details != details || previous.dark != dark || previous.leads != leads { context.coordinator.needsReload = true }
        guard !view.isDragging, !view.isDecelerating else { return }
        if context.coordinator.needsReload { context.coordinator.needsReload = false; view.reloadData() }
        if let selection, let index = items.firstIndex(where: { $0.key == selection }), view.bounds.width > 0 {
            let page = index + HeroLoop.lead(items.count)
            let target = CGFloat(page) * view.bounds.width
            if abs(view.contentOffset.x - target) > 1 {
                context.coordinator.heading = page
                context.coordinator.moving = true
                dragging(true)
                view.setContentOffset(CGPoint(x: target, y: 0), animated: context.transaction.animation != nil)
                if context.transaction.animation == nil { context.coordinator.finish(view) }
            }
        }
    }
    @MainActor final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: DiscoverNativeHeroPager
        var needsReload = false
        /// A swipe or a page dot is moving the pager and `finish` has not run yet.
        var moving = false
        /// The page that move is heading for: where a released swipe will come to rest, or the dot's page.
        var heading: Int?
        init(_ parent: DiscoverNativeHeroPager) { self.parent = parent }
        var selectedIndex: Int { parent.selection.flatMap { key in parent.items.firstIndex { $0.key == key } } ?? 0 }
        /// The pager's page for it, past the copy of the last title (`HeroLoop`).
        var selectedPage: Int { selectedIndex + HeroLoop.lead(parent.items.count) }
        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { HeroLoop.pages(parent.items.count) }
        func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize { collectionView.bounds.size }
        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "hero", for: indexPath)
            let count = parent.items.count
            let item = parent.items[HeroLoop.title(at: indexPath.item - HeroLoop.lead(count), count: count)]
            let details = parent.details[item.key]
            let open = parent.openRoute
            let dark = parent.dark, leads = parent.leads, cover = parent.cover
            cell.backgroundColor = .clear
            cell.contentConfiguration = UIHostingConfiguration {
                Button { open?(Route(cover: cover) { AnyView(DiscoverDetailView(item: item)) }) } label: {
                    DiscoverHero(item: item, details: details, leads: leads).frame(maxWidth: .infinity, maxHeight: .infinity)
                }.buttonStyle(.plain).foregroundStyle(dark ? Color.white : Color.black)
                    .accessibilityIdentifier("discover.hero.\(item.key)")
            }.margins(.all, 0)
            return cell
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            moving = true; heading = nil
            // Caught before it came to rest on a copy: on from the page itself.
            leaveCopy(scrollView)
            parent.dragging(true)
        }
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.bounds.width > 0 else { return }
            heading = Int((targetContentOffset.pointee.x / scrollView.bounds.width).rounded())
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.bounds.width > 0 else { return }
            parent.progress(scrollView.contentOffset.x / scrollView.bounds.width - CGFloat(HeroLoop.lead(parent.items.count)))
        }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finish(scrollView) }
        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { finish(scrollView) }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { finish(scrollView) } }
        /// From the copy of a title at an end to the same title's page, as far along as it was.
        private func leaveCopy(_ scrollView: UIScrollView) {
            let count = parent.items.count, width = scrollView.bounds.width
            guard count > 1, width > 0 else { return }
            let place = Int((scrollView.contentOffset.x / width).rounded()) - HeroLoop.lead(count)
            let title = HeroLoop.title(at: place, count: count)
            guard title != place else { return }
            scrollView.contentOffset.x += CGFloat(title - place) * width
            scrollView.layoutIfNeeded()
        }
        func finish(_ scrollView: UIScrollView) {
            guard scrollView.bounds.width > 0, !parent.items.isEmpty else { parent.dragging(false); return }
            leaveCopy(scrollView)
            let page = Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())
            let index = min(max(page - HeroLoop.lead(parent.items.count), 0), parent.items.count - 1)
            moving = false; heading = nil
            parent.selection = parent.items[index].key
            parent.dragging(false)
            if needsReload, let view = scrollView as? UICollectionView { needsReload = false; view.reloadData() }
        }
        /// Ends a move the pager can no longer end by itself. When the pager leaves the window partway through a swipe
        /// or a page dot's animation (another tab chosen, a title opened), UIKit stops the motion where it is and sends
        /// none of the callbacks that call `finish`: the pager stayed between two titles, with both backdrops mixed
        /// behind it, until the next swipe. Called when the pager leaves the window and when it comes back.
        func settle(_ view: UICollectionView) {
            guard view.bounds.width > 0, !parent.items.isEmpty, !view.isTracking else { return }
            let page = view.contentOffset.x / view.bounds.width
            guard moving || view.isDecelerating || abs(page - page.rounded()) > 0.001 else { return }
            let index = min(max(heading ?? Int(page.rounded()), 0), HeroLoop.pages(parent.items.count) - 1)
            let x = CGFloat(index) * view.bounds.width
            // Setting the offset without animation also stops a deceleration that is still running.
            view.setContentOffset(CGPoint(x: x, y: 0), animated: false)
            finish(view)
        }
    }
}

/// Each page is as wide as the pager. When the pager changes size (an iPhone turned sideways, an iPad window resized),
/// the flow layout kept the old page size and the old offset, so the titles slid out of line (#516). A new size lays
/// the pages out again and goes back to the selected one.
private final class HeroPagerCollectionView: UICollectionView {
    var page: () -> Int = { 0 }
    var settle: (UICollectionView) -> Void = { _ in }
    private var pageSize: CGSize = .zero
    override func didMoveToWindow() {
        super.didMoveToWindow()
        settle(self)
    }
    override func layoutSubviews() {
        guard bounds.size != pageSize, bounds.width > 0 else { return super.layoutSubviews() }
        pageSize = bounds.size
        collectionViewLayout.invalidateLayout()
        super.layoutSubviews()
        guard !isDragging, !isDecelerating else { return }
        let x = min(CGFloat(page()) * bounds.width, max(0, contentSize.width - bounds.width))
        if abs(contentOffset.x - x) > 0.5 { contentOffset = CGPoint(x: x, y: 0) }
    }
}

private struct DiscoverPageControl: UIViewRepresentable {
    let count: Int
    @Binding var selection: Int
    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }
    func makeUIView(context: Context) -> UIPageControl {
        let view = UIPageControl()
        view.numberOfPages = count
        view.pageIndicatorTintColor = UIColor.label.withAlphaComponent(0.3)
        view.currentPageIndicatorTintColor = .label
        view.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        view.accessibilityIdentifier = "discover.pageControl"
        return view
    }
    func updateUIView(_ view: UIPageControl, context: Context) {
        context.coordinator.selection = $selection
        view.numberOfPages = count
        view.currentPage = selection
    }
    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Int>
        init(selection: Binding<Int>) { self.selection = selection }
        @objc func changed(_ sender: UIPageControl) { selection.wrappedValue = sender.currentPage }
    }
}
#endif

struct DiscoverCanvas: View {
    let poster: URL?
    @State private var paint: DiscoverTint?
    var body: some View {
        (paint?.color ?? Color(white: 0.06))
            .overlay(.black.opacity(0.4)).discoverFullBleed()
            .task(id: poster) {
                guard let poster else { return }
                let value = await DiscoverPainter.shared.tint(poster)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.4)) { paint = value }
            }
    }
}

/// A horizontal rail. On the Mac, where a mouse wheel scrolls only up and down, it is a `ScrollStrip`: it can be
/// dragged like a swipe, and arrows float over its ends, centred `arrowCenter` from the top (the middle of the
/// artwork rather than of artwork and caption).
struct DiscoverRail<Content: View>: View {
    var arrowCenter: CGFloat? = nil
    @ViewBuilder let content: Content
    var body: some View {
        #if os(macOS)
        ScrollStrip(leftLabel: "Previous", rightLabel: "Next", overlayArrows: true, arrowCenter: arrowCenter) { content }
        #else
        ScrollView(.horizontal) { content }.scrollIndicators(.hidden)
        #endif
    }
}

/// A button in a rail. On the Mac the card under the pointer gets the mouse-up that ends a drag, which must not
/// press it.
struct DiscoverButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.stripDrag) private var drag
    var body: some View { Button { if drag?.active != true { action() } } label: { label } }
}

struct DiscoverScrollKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

#if DEBUG
/// `-qaDiscoverOffset 700`: Discover scrolls that many points down once its shelves are in, for screenshots of them.
/// `-qaDiscoverScroll 9000`: then that many points further down and back up, 40 points every 50 ms, for measuring
/// memory while the page scrolls (`footprint`).
private struct DiscoverQAAnchor: ViewModifier {
    func body(content: Content) -> some View {
        let scroll = UserDefaults.standard.double(forKey: "qaDiscoverScroll")
        if let y = UserDefaults.standard.string(forKey: "qaDiscoverOffset").flatMap(Double.init) ?? (scroll > 0 ? 0 : nil) {
            if #available(iOS 18, macOS 15, tvOS 18, *) { content.modifier(Offset(y: y)) } else { content }
        } else { content }
    }

    @available(iOS 18, macOS 15, tvOS 18, *)
    private struct Offset: ViewModifier {
        let y: Double
        @State private var position = ScrollPosition()

        func body(content: Content) -> some View {
            content.scrollPosition($position).task {
                try? await Task.sleep(for: .seconds(6))
                position.scrollTo(y: y)
                let distance = UserDefaults.standard.double(forKey: "qaDiscoverScroll")
                guard distance > 0 else { return }
                try? await Task.sleep(for: .seconds(4))
                for step in Array(stride(from: 40.0, through: distance, by: 40)) + Array(stride(from: distance - 40, through: 0, by: -40)) {
                    try? await Task.sleep(for: .milliseconds(50))
                    position.scrollTo(y: y + step)
                }
            }
        }
    }
}
#endif

/// The scroll offset as a preference, for `DiscoverScrollObserver` on iOS 17 and tvOS 17, which have no
/// `onScrollGeometryChange`. Later systems leave it out: it changed on every frame of a scroll and went up through the
/// whole page for nothing (#3412).
struct DiscoverScrollReader: ViewModifier {
    let space: String
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            content
        } else {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(key: DiscoverScrollKey.self, value: -geometry.frame(in: .named(space)).minY)
                }
            }
        }
    }
}

/// Hands the scroll offset to `action` on every change. An action, not a `Binding`: SwiftUI reads a binding's value
/// whenever it updates the view holding it, so a getter reading the page's scroll state made the page depend on the
/// offset, and every frame of a scroll evaluated it again.
struct DiscoverScrollObserver: ViewModifier {
    let action: (CGFloat) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, value in action(value) }
        } else {
            content.onPreferenceChange(DiscoverScrollKey.self) { action($0) }
        }
    }
}

/// The hero's title: TMDB often returns a logo URL whose image is missing or cannot load. Keep the
/// text title as the fallback so the top of the hero is never blank (#4564). Recreated when the
/// logo URL changes, so a failed load on one title doesn't hide the next title's logo.
private struct DiscoverHeroLogo: View {
    let item: TMDBCatalog.Item
    let logo: URL?
    var leads = false
    @State private var failed = false
    @State private var aspect: CGFloat?
    var body: some View {
        Group {
            if leads {
                HeroLeadingLogo(name: item.displayName, logo: logo)
            } else if let logo, !failed {
                TMDBArtwork(url: logo, maxPixels: 1000, fill: false, aspect: $aspect, onFailure: { failed = true })
                    .accessibilityLabel(item.name)
                    .overlay(alignment: .bottom) {
                        if aspect == nil, TMDBArtwork.cached(logo) == nil {
                            HeroTitleWait(name: item.displayName, weight: .semibold, centred: true)
                        }
                    }
            } else {
                Text(item.displayName).font(.system(size: 40, weight: .semibold))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
            }
        }
    }
}

/// The title in words while its logo is on its way (#10127): on a slow connection the poster had no name for many seconds.
/// Most logos arrive at once, so the words wait a moment rather than flash by; the logo then fades in as they fade out.
private struct HeroTitleWait: View {
    let name: String
    let weight: Font.Weight
    let centred: Bool
    @State private var shown = false
    var body: some View {
        Text(name).font(.system(size: 40, weight: weight))
            .multilineTextAlignment(centred ? .center : .leading).lineLimit(2).minimumScaleFactor(0.6)
            .opacity(shown ? 1 : 0)
            .transition(.opacity)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { shown = true } }
            }
    }
}

/// A hero's title at its leading edge: the logo as large as fits the box, against its leading and bottom edges, or the name.
struct HeroLeadingLogo: View {
    let name: String
    let logo: URL?
    var box = CGSize(width: 340, height: 110)
    /// Where the Mac's arrows stand at the picture's sides: just above the tallest logo and the words under it.
    static let clearance: CGFloat = 276
    @State private var aspect: CGFloat?
    @State private var failed = false
    var body: some View {
        if let logo, !failed {
            // Known at once for a logo already decoded, so a page that comes back doesn't blink.
            let known = aspect ?? TMDBArtwork.cached(logo).map { CGFloat($0.width) / CGFloat(max($0.height, 1)) }
            let shape = max(known ?? 3, 0.4), width = min(box.width, box.height * shape)
            TMDBArtwork(url: logo, maxPixels: 1000, fill: false, aspect: $aspect, onFailure: { failed = true })
                .frame(width: width, height: width / shape)
                .opacity(known == nil ? 0 : 1)
                .overlay(alignment: .bottomLeading) {
                    if known == nil { HeroTitleWait(name: name, weight: .bold, centred: false).frame(width: box.width, alignment: .leading) }
                }
                .accessibilityLabel(name)
        } else {
            Text(name).font(.system(size: 40, weight: .bold)).multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.6)
        }
    }
}

private struct DiscoverHero: View {
    let item: TMDBCatalog.Item
    let details: TMDBMatch.Details?
    let leads: Bool
    private var facts: String {
        [details?.genres.prefix(2).joined(separator: " / ") ?? item.genreNames,
         details?.date ?? item.year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var body: some View {
        if leads { leading } else { centred }
    }

    /// On the Mac and an iPad in landscape: a column at the lower leading corner, in line with the rows under it.
    private var leading: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            DiscoverHeroLogo(item: item, logo: details?.logo, leads: true)
                .id("\(item.key)-\(details?.logo?.absoluteString ?? "text")")
                .padding(.bottom, 14)
            Text(facts).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text("「\(item.displayName)」" + item.displayOverview).font(.system(size: 14)).lineSpacing(2).lineLimit(2).multilineTextAlignment(.leading)
                .opacity(0.9).padding(.top, 6)
            CatalogRatings(item: item.addingRatings(details?.ratings), size: 15, onPicture: true).frame(height: 24).padding(.top, 8)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .padding(.horizontal, DiscoverLayout.gutter).padding(.bottom, 42)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var centred: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                DiscoverHeroLogo(item: item, logo: details?.logo)
                    .id("\(item.key)-\(details?.logo?.absoluteString ?? "text")")
                .frame(width: proxy.size.width * 0.8, height: 145, alignment: .bottom)
                .padding(.bottom, 15)
                Text(facts)
                    .font(.system(size: 14)).lineLimit(1).frame(height: 17)
                Text("「\(item.displayName)」" + item.displayOverview)
                    .font(.system(size: 12)).lineLimit(2).multilineTextAlignment(.center)
                    .frame(height: 34, alignment: .top).padding(.top, 5)
                CatalogRatings(item: item.addingRatings(details?.ratings), size: 14, onPicture: true).frame(height: 24).padding(.top, 6)
            }
            .padding(.horizontal, 30).padding(.bottom, 42)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
    }
}

struct DiscoverTile: View {
    let item: TMDBCatalog.Item
    var landscape = false
    /// On a page painted dark whatever the appearance (a See All list): the year and the scores' numbers must
    /// stay white, as Douban's captions do (#3235). `Color.primary` resolves to black when the light scheme
    /// leaks into the pushed page, leaving the whole line unreadable on the dark canvas (#7392).
    var onDark = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(landscape ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: landscape ? item.backdrop ?? item.poster : item.poster) }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                // The latest three people who watched it (App/AudienceViews.swift).
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: landscape ? 18 : 20).padding(6) }
                .zoomCover(cornerRadius: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                // The year, then the scores' badges, on the one line every row's cards share (#467): "2026 · [TMDB] 7.2". A
                // wide card (Trending) shows its genres only without scores, so its row reads the same card to card.
                CatalogRatings(item: item, size: DiscoverLayout.secondary, compact: true,
                               facts: [item.year.map(String.init) ?? "", landscape ? item.genreNames : ""],
                               firstFactOnly: true,
                               factsColor: onDark ? .white.opacity(0.56) : .primary.opacity(0.56),
                               badgeColor: onDark ? .white.opacity(0.8) : .primary.opacity(0.8))
                    .frame(height: DiscoverLayout.secondary + 4, alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading)
                // Center the caption in its fixed-height box, as DoubanTile does, so the title keeps the same
                // breathing room under the poster. A topLeading alignment glued TMDB titles to the artwork (#4436).
                .frame(height: DiscoverLayout.captionHeight)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Scale the 450-point editorial composition as a unit to preserve its proportions across phones.
private struct DiscoverCollection: View {
    let feed: TMDBCatalog.Feed
    let items: [TMDBCatalog.Item]
    @State private var paint: DiscoverTint?
    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / 450
            VStack(alignment: .leading, spacing: 0) {
                RouteLink { DiscoverListView(feed: feed, initial: nil) } label: {
                    ZStack(alignment: .bottom) {
                        PosterImage(url: items.first?.backdrop ?? items.first?.poster)
                        LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                        HStack(spacing: 12) {
                            Image(systemName: "laurel.leading").font(.system(size: 38))
                            VStack(spacing: 4) {
                                Text(feed.collectionTitle).font(.system(size: 34, weight: .semibold))
                                Text(items.first?.name ?? "").font(.system(size: 14)).opacity(0.8)
                            }
                            Image(systemName: "laurel.trailing").font(.system(size: 38))
                        }.padding(.horizontal, 16).padding(.bottom, 24)
                    }.frame(width: 450, height: 270).clipped()
                }.buttonStyle(.plain)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 27.5) {
                        ForEach(items, id: \.key) { item in
                            RouteLink { DiscoverDetailView(item: item) } label: {
                                DiscoverTile(item: item, landscape: true).frame(width: 160)
                            }.tmdbCardButton()
                        }
                    }.padding(.horizontal, 20).padding(.top, 20)
                }.scrollIndicators(.hidden).frame(height: 180, alignment: .top)
            }
            .frame(width: 450, height: 450)
            .background(paint?.color ?? Color(white: 0.12))
            .foregroundStyle(.white)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.width, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
        }.aspectRatio(1, contentMode: .fit)
        .task(id: items.first?.poster) {
            if let url = items.first?.poster { paint = await DiscoverPainter.shared.tint(url) }
        }
    }
}

struct DiscoverTVGenre: Identifiable {
    let id: Int
    let title: String
    let filter: TMDBCatalog.Filter
    let posters: [URL]
}

#if os(tvOS)
/// A collection on the TV, measured from Rex's running app (BoardListFeatureCell): an 855×676 card on the banner's
/// colour; the banner is not a button, a More pill on it opens the list, and the titles on the rail below lift one
/// at a time with their captions.
private struct DiscoverTVCollection: View {
    let feed: TMDBCatalog.Feed
    let items: [TMDBCatalog.Item]
    @State private var paint: DiscoverTint?
    private var tint: Color { paint?.color ?? Color(white: 0.14) }
    private var cover: URL? { items.first?.backdrop ?? items.first?.poster }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 35) {
                    ForEach(items, id: \.key) { item in
                        RouteLink { DiscoverDetailView(item: item) } label: { tile(item) }
                            .cardButton()
                            .accessibilityIdentifier("discover.collection.\(feed.rawValue).\(item.key)")
                    }
                }.padding(28)
            }
            .scrollClipDisabled()
            .frame(width: 855, height: 276)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12).opacity(0.38))
        }
        .frame(width: 855, height: 676, alignment: .top)
        .background(tint)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1) }
        .focusSection()
        .task(id: cover) {
            if let cover { paint = await DiscoverPainter.shared.tint(cover) }
        }
    }

    private var banner: some View {
        ZStack(alignment: .bottom) {
            PosterImage(url: cover).frame(width: 855, height: 400)
            LinearGradient(colors: [.clear, tint], startPoint: .center, endPoint: .bottom)
            HStack(spacing: 15) {
                Image(systemName: "laurel.leading").font(.system(size: 52)).frame(width: 64, height: 64)
                VStack(spacing: 2) {
                    Text(feed.collectionTitle).font(.system(size: 64, weight: .semibold))
                    Text(items.first?.name ?? "").font(.system(size: 29, weight: .medium)).opacity(0.75)
                }.lineLimit(1).minimumScaleFactor(0.7)
                Image(systemName: "laurel.trailing").font(.system(size: 52)).frame(width: 64, height: 64)
                Spacer(minLength: 20)
                RouteLink { DiscoverListView(feed: feed, initial: nil) } label: {
                    HStack(spacing: 10) {
                        Text(L10n.text("More"))
                        Image(systemName: "chevron.right.circle.fill")
                    }
                }
                .buttonStyle(DiscoverTVMoreStyle())
                .accessibilityIdentifier("discover.collection.\(feed.rawValue)")
            }
            .padding(.horizontal, 28).padding(.bottom, 28)
        }.frame(width: 855, height: 400)
    }

    private func tile(_ item: TMDBCatalog.Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PosterImage(url: item.backdrop ?? item.poster).frame(width: 263, height: 148)
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 26).padding(8) }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName).font(.system(size: 29))
                HStack(spacing: 6) {
                    if let year = item.year { Text(String(year)) }
                    if item.year != nil, item.genre != nil { Circle().fill(.white.opacity(0.5)).frame(width: 3, height: 3) }
                    if let genre = item.genre { Text(genre) }
                }.font(.system(size: 23, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }.lineLimit(1).cardCaption()
        }.frame(width: 263, alignment: .leading)
    }
}

private extension TMDBCatalog.Item {
    /// The first of the genres, for a short caption.
    var genre: String? {
        genreNames.split(separator: "/").first.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The More pill on a collection's banner: words and a chevron that gain a light glass capsule under focus, as in Rex.
private struct DiscoverTVMoreStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { More(configuration: configuration) }
    private struct More: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .medium))
                .padding(.horizontal, 24).frame(height: 64)
                .glassSurface(focused ? .regular.tint(.white.opacity(0.3)).interactive() : .identity, in: Capsule())
                .scaleEffect(configuration.isPressed ? 0.96 : focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

/// A list of titles on the TV, as Rex's View All: the name centred at the top, optional filter chips, then six
/// 224×336 covers a row, centred, each over centred captions that move down as the cover lifts.
struct DiscoverTVGrid<Chips: View, Footer: View>: View {
    let title: String
    let items: [TMDBCatalog.Item]
    let identifier: String
    /// Shows the score under the title, as the lists' pages do (#467).
    var showsRating = false
    /// The line under a title, when it isn't the date or year (Coming Soon's day and kind).
    var caption: ((TMDBCatalog.Item) -> String)?
    let reachedEnd: () async -> Void
    @ViewBuilder let chips: () -> Chips
    @ViewBuilder let footer: () -> Footer
    private static var width: CGFloat { 6 * 224 + 5 * 51 }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text(title).font(.system(size: 52, weight: .semibold)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                    .frame(maxWidth: .infinity).padding(.top, 60)
                HStack(spacing: 20) { chips() }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 56).focusSection()
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(224), spacing: 51, alignment: .top), count: 6), spacing: 66) {
                    ForEach(items, id: \.key) { item in
                        RouteLink { DiscoverDetailView(item: item) } label: { tile(item) }
                            .cardButton()
                            .accessibilityIdentifier("\(identifier).\(item.key)")
                            .task { if item.key == items.last?.key { await reachedEnd() } }
                    }
                }.padding(.top, 54)
                footer().padding(40)
            }
            .frame(width: Self.width).frame(maxWidth: .infinity)
            .padding(.bottom, 80)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func tile(_ item: TMDBCatalog.Item) -> some View {
        let line = caption?(item) ?? item.date ?? item.year.map(String.init) ?? " "
        return VStack(spacing: 5) {
            PosterImage(url: item.poster).frame(width: 224, height: 336)
                .overlay(alignment: .bottomLeading) { AudienceCoverBadge(work: item.key, size: 34).padding(10) }
            VStack(spacing: 0) {
                Text(item.displayName).font(.system(size: 29))
                Text(line).font(.system(size: 23, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                if showsRating {
                    CatalogRatings(item: item, size: 21, compact: true).frame(height: 28)
                }
            }.lineLimit(1).cardCaption()
        }.frame(width: 224)
    }
}

/// A row of cards with room for the focus lift, as the collections row has.
private struct DiscoverTVRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: DiscoverLayout.spacing) { content() }
                .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
        }.scrollClipDisabled().focusSection()
    }
}

/// A network's or studio's logo in white, or its name until the logo loads. Warner's shield keeps
/// its own colours: it is a filled gold-and-blue badge, so template rendering (alpha only) fills
/// it solid white and the WB letters vanish (#8056). The other logos are single-colour marks whose
/// detail is in their alpha, and several are black or dark blue, so they still need the template.
private struct DiscoverTVLogo: View {
    let brand: TMDBCatalog.Brand
    var body: some View {
        LogoImage(url: MetadataProxy.route(brand.logo), pixels: 512, template: brand.feed != .warner) {
            Text(brand.name).font(.system(size: 32, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}

/// A network: its logo on the left, a tilted wall of its shows on the right.
private struct DiscoverTVNetworkCard: View {
    let brand: TMDBCatalog.Brand
    let items: [TMDBCatalog.Item]
    var body: some View {
        ZStack(alignment: .leading) {
            Color(white: 0.09)
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<3) { column in
                    VStack(spacing: 12) {
                        ForEach(Array(items.enumerated()).filter { $0.offset % 3 == column }, id: \.element.key) { _, item in
                            PosterImage(url: item.poster).frame(width: 96, height: 144)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }.offset(y: column == 1 ? -70 : -10)
                }
            }
            .rotationEffect(.degrees(12))
            .frame(maxWidth: .infinity, alignment: .trailing).offset(x: 24)
            LinearGradient(stops: [.init(color: Color(white: 0.09), location: 0.38), .init(color: Color(white: 0.09).opacity(0), location: 0.62)],
                           startPoint: .leading, endPoint: .trailing)
            DiscoverTVLogo(brand: brand).frame(width: 200, height: 84).padding(.leading, 34)
        }
        .frame(width: 520, height: 236).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)).foregroundStyle(.white)
    }
}

/// A studio: a still from one of its films behind its logo.
private struct DiscoverTVStudioCard: View {
    let brand: TMDBCatalog.Brand
    let backdrop: URL?
    var body: some View {
        ZStack {
            Color(white: 0.12)
            if let backdrop { TMDBArtwork(url: backdrop, maxPixels: 800) }
            Color.black.opacity(0.42)
            DiscoverTVLogo(brand: brand).frame(width: 220, height: 76).shadow(color: .black.opacity(0.5), radius: 8)
        }
        .frame(width: 316, height: 136).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)).foregroundStyle(.white)
    }
}

/// A genre: a small fan of its covers beside its name.
private struct DiscoverTVGenreCard: View {
    let title: String
    let posters: [URL]
    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .leading) {
                ForEach(Array(posters.prefix(3).enumerated()).reversed(), id: \.offset) { index, url in
                    PosterImage(url: url).frame(width: 62, height: 93)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 5, x: 3)
                        .rotationEffect(.degrees(Double(index) * 7), anchor: .bottom)
                        .offset(x: CGFloat(index) * 15)
                }
            }.frame(width: 110, alignment: .leading)
            Text(title).font(.system(size: 30, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
        }
        .padding(.leading, 24).padding(.trailing, 12)
        .frame(width: 316, height: 136)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 20, style: .continuous)).foregroundStyle(.white)
    }
}

/// Top rated: three staggered rows of covers over the title.
private struct DiscoverTVRankingCard: View {
    let title: String
    let items: [TMDBCatalog.Item]
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(0..<3) { row in
                    HStack(spacing: 22) {
                        ForEach(Array(items.enumerated()).filter { $0.offset % 3 == row }, id: \.element.key) { _, item in
                            PosterImage(url: item.poster).frame(width: 120, height: 178)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }.offset(x: [-30, -96, -8][row])
                }
            }
            .padding(.top, 22)
            .frame(width: 720, height: 610, alignment: .topLeading).clipped()
            Text(title).font(.system(size: 40, weight: .bold)).frame(maxHeight: .infinity)
        }
        .frame(width: 720, height: 700)
        .background(Color(white: 0.1)).clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous)).foregroundStyle(.white)
    }
}

/// Popular on Yingxia's See All page (#8301): the shelf's titles in the grid the other See All pages use.
private struct PopularListView: View {
    let items: [TMDBCatalog.Item]
    var body: some View {
        DiscoverTVGrid(title: DiscoverSection.popular.title, items: items, identifier: "discover.popular.title",
                       showsRating: true, reachedEnd: {}) { EmptyView() } footer: { EmptyView() }
            .background { DiscoverCanvas(poster: items.first?.poster) }
            .foregroundStyle(.white).preferredColorScheme(.dark)
    }
}
#endif

private struct DiscoverBrandCard: View {
    let brand: TMDBCatalog.Brand
    let items: [TMDBCatalog.Item]
    let width: CGFloat
    var body: some View {
        ZStack(alignment: .trailing) {
            Color(white: 0.06)
            if let url = items.first?.backdrop {
                TMDBArtwork(url: url, maxPixels: 100).blur(radius: 28).opacity(0.3)
            }
            HStack(spacing: 8) {
                ForEach(items, id: \.key) { item in
                    PosterImage(url: item.poster).frame(width: width * 0.21, height: width * 0.44)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.15), lineWidth: 0.5) }
                }
            }.rotationEffect(.degrees(16)).offset(x: width * 0.38, y: 6)
            LinearGradient(colors: [.black.opacity(0.65), .clear], startPoint: .leading, endPoint: .trailing)
            HStack {
                LogoImage(url: MetadataProxy.route(brand.logo), pixels: 384, template: brand.feed != .warner) {
                    Text(brand.name).font(.system(size: 24, weight: .semibold))
                }.frame(width: width * 0.44, height: 64)
                Spacer(minLength: 0)
            }.padding(.leading, 20)
        }
        .frame(width: width, height: width == 302 ? 144.667 : 92)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
    }
}

private struct DiscoverRankingCard: View {
    let feed: TMDBCatalog.Feed
    let items: [TMDBCatalog.Item]
    let width: CGFloat
    var body: some View {
        ZStack(alignment: .bottom) {
            Color(white: 0.1)
            HStack(alignment: .top, spacing: width * 0.025) {
                ForEach(0..<5) { column in
                    VStack(spacing: width * 0.025) {
                        ForEach(Array(items.enumerated()).filter { $0.offset % 5 == column }, id: \.element.key) { _, item in
                            PosterImage(url: item.poster).frame(width: width * 0.215, height: width * 0.3225)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }.offset(y: column.isMultiple(of: 2) ? -width * 0.1 : -width * 0.22)
                }
            }.frame(width: width, height: width, alignment: .top)
            LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.85), location: 0.88)], startPoint: .top, endPoint: .bottom)
            Text(feed.title).font(.system(size: 31, weight: .semibold)).padding(.bottom, 28)
        }
        .frame(width: width, height: width).foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
    }
}

private struct DiscoverListView: View {
    let feed: TMDBCatalog.Feed
    let initial: TMDBCatalog.Page?
    @Environment(\.dismiss) private var dismiss
    #if !os(tvOS)
    @StoredSetting(DiscoverGridSize.key) private var gridSize = DiscoverGridSize.large
    #endif
    @State private var items: [TMDBCatalog.Item] = []
    @State private var page = 0
    @State private var totalPages = 1
    @State private var loading = false
    @State private var failed = false
    init(feed: TMDBCatalog.Feed, initial: TMDBCatalog.Page?) {
        self.feed = feed; self.initial = initial
        _items = State(initialValue: initial?.items ?? [])
        _page = State(initialValue: initial?.page ?? 0)
        _totalPages = State(initialValue: initial?.totalPages ?? 1)
    }
    var body: some View {
        #if os(tvOS)
        DiscoverTVGrid(title: feed.title, items: items, identifier: "discover.list.title", showsRating: true, reachedEnd: loadMore) {
            EmptyView()
        } footer: {
            if failed { Button(L10n.text("Try Again")) { Task { await loadMore() } } }
            else if loading {
                // Nothing else here can take focus while the first page loads (no chips, no cards yet):
                // without this the Back press leaves the app instead of the page (#6511).
                if items.isEmpty { ProgressView().loadingFocus(takeFocus: true) { dismiss() } }
                else { ProgressView() }
            }
        }
        .background { DiscoverCanvas(poster: items.first?.poster) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .task {
            if items.isEmpty { await loadMore() }
        }
        #else
        ScrollView {
            LazyVGrid(columns: gridSize.columns, alignment: .leading, spacing: gridSize.rowSpacing) {
                ForEach(items, id: \.key) { item in
                    RouteLink { DiscoverDetailView(item: item) } label: { DiscoverTile(item: item, onDark: true) }.tmdbCardButton()
                        .accessibilityIdentifier("discover.list.title.\(item.key)")
                        .task {
                            if item.key == items.last?.key { await loadMore() }
                        }
                }
            }.padding(DiscoverLayout.gutter)
            if failed {
                Button(L10n.text("Try Again")) { Task { await loadMore() } }.padding()
            } else if loading {
                ProgressView().padding()
            } else if page < totalPages {
                Button(L10n.text("More")) { Task { await loadMore() } }.padding()
                    .accessibilityIdentifier("discover.loadMore")
            }
        }
        .background { DiscoverCanvas(poster: items.first?.poster) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        #if os(macOS)
        // `preferredColorScheme` doesn't reach the page in a light window, as the Calendar page found (#9904):
        // without this the toolbar title stayed black on the dark canvas after darkToolbarTitle() (#10230).
        .environment(\.colorScheme, .dark)
        #endif
        .navigationTitle(feed.title)
        #if os(macOS)
        .darkToolbarTitle()
        #endif
        #if os(iOS)
        // This page is painted dark whatever the system setting. Without a dark toolbar scheme the title and
        // back button use the system's light-mode ink, invisible against the dark canvas (#7392), as on the
        // Douban list page.
        .barsColorScheme(.dark)
        #endif
        .toolbar { ToolbarItem(placement: .primaryAction) { DiscoverGridSizeMenu(size: $gridSize) } }
        .task {
            if items.isEmpty { await loadMore() }
        }
        #endif
    }
    private func loadMore() async {
        guard !loading, page < totalPages else { return }
        loading = true; failed = false
        defer { loading = false }
        do {
            let result = try await TMDBCatalog.page(feed, page: page + 1)
            guard !Task.isCancelled else { return }
            var seen = Set(items.map(\.key))
            items += result.items.filter { seen.insert($0.key).inserted }
            page = result.page; totalPages = result.totalPages
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private extension TMDBCatalog.Feed {
    var title: String {
        switch self {
        case .featured: DiscoverSection.hero.title
        case .trending: L10n.text("Trending This Week")
        case .nowPlaying: L10n.text("In Theaters")
        case .onTheAir: L10n.text("On the Air")
        case .animation: L10n.text("Popular Animation")
        case .movies: L10n.text("Popular Movies")
        case .television: L10n.text("Popular TV Shows")
        case .topMovies: L10n.text("Top Rated Movies")
        case .topTelevision: L10n.text("Top Rated TV Shows")
        case .upcoming: L10n.text("Coming Soon")
        case .chinese: L10n.text("Chinese TV Shows")
        case .korean: L10n.text("Korean TV Shows")
        case .variety: L10n.text("Variety Shows")
        case .family: L10n.text("Family")
        case .kids: L10n.text("Kids")
        case .netflix: "Netflix"
        case .disney: "Disney+"
        case .appleTV: "Apple TV+"
        case .hbo: "HBO"
        case .primeVideo: "Prime Video"
        case .paramountPlus: "Paramount+"
        case .warner: "Warner Bros."
        case .universal: "Universal"
        case .paramount: "Paramount"
        case .sony: "Sony Pictures"
        case .waltDisney: "Disney"
        }
    }
    var collectionTitle: String {
        switch self {
        case .variety: L10n.text("Popular Variety Shows")
        case .chinese: L10n.text("Popular Chinese Dramas")
        case .television: L10n.text("Popular TV Shows")
        default: title
        }
    }
}

#if DEBUG
@MainActor private enum DiscoverQA { static var calendarOpened = false, followSeeded = false, pageOpened = false, layoutOpened = false }
#endif

enum DiscoverSection: String, CaseIterable, Identifiable {
    case hero, following, favorites, popular, commented, airingAnime, airingSeries, douban, nowPlaying, onTheAir, upcoming, trending, collections, animation, people, networks, genres, rankings, companies
    var id: String { rawValue }
    /// The shelves in the saved order (comma-separated), Featured Titles first: it is the top of the page (#3663).
    static func ordered(_ saved: String) -> [DiscoverSection] {
        let shelves = allCases.filter { $0 != .hero }.map(\.rawValue)
        return [.hero] + RowOrder.arrange(saved.split(separator: ",").map(String.init), defaults: shelves).compactMap(DiscoverSection.init)
    }
    var title: String {
        switch self {
        case .hero: L10n.text("Featured Titles")
        case .following: L10n.text("Following Calendar")
        case .favorites: L10n.text("Favorite Movies and TV Shows")
        case .popular: L10n.text("Popular on Yingxia")
        case .commented: L10n.text("Most Commented on Yingxia")
        case .airingAnime: TMDBCalendar.Kind.anime.shelfTitle
        case .airingSeries: TMDBCalendar.Kind.tv.shelfTitle
        case .douban: L10n.text("Douban Hot Lists")
        case .nowPlaying: L10n.text("In Theaters")
        case .onTheAir: L10n.text("On the Air")
        case .upcoming: L10n.text("Coming Soon")
        case .trending: L10n.text("Trending This Week")
        case .collections: L10n.text("Featured Collections")
        case .animation: L10n.text("Popular Animation")
        case .people: L10n.text("People")
        case .networks: L10n.text("Networks")
        case .genres: L10n.text("Browse by Genre")
        case .rankings: L10n.text("Top Rated Collections")
        case .companies: L10n.text("Film Studios")
        }
    }
}

extension TMDBCatalog.Item {
    var genreNames: String { genreIDs.prefix(2).compactMap { DiscoverGenres.names[$0] }.map { L10n.text($0) }.joined(separator: " / ") }
}

enum DiscoverGenres {
    static func ids(for kind: TMDBCatalog.SearchKind) -> [Int] {
        kind == .tv ? [10759,16,35,80,99,18,10751,10762,9648,10763,10764,10765,10766,10767,10768,37]
            : [28,12,16,35,80,99,18,10751,14,36,27,10402,9648,10749,878,10770,53,10752,37]
    }

    static let names = [28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary",
                        18: "Drama", 10751: "Family", 14: "Fantasy", 36: "Historical", 27: "Horror", 10402: "Music",
                        9648: "Mystery", 10749: "Romance", 878: "Science Fiction", 53: "Thriller", 10752: "War", 37: "Western",
                        10759: "Action & Adventure", 10762: "Kids", 10763: "News", 10764: "Reality", 10765: "Sci-Fi & Fantasy", 10767: "Talk", 10770: "TV Movie", 10766: "Soap", 10768: "War & Politics"]
}

extension TMDBMatch.SearchResult {
    var catalogItem: TMDBCatalog.Item {
        // Both server responses share the same title identity and artwork fields.
        TMDBCatalog.Item(id: id, mediaType: mediaType, name: name, originalName: originalName ?? "", year: year,
                         overview: overview ?? "", poster: poster, backdrop: backdrop, rating: nil, genreIDs: [])
    }
}

extension TMDBMatch.Candidate {
    var catalogItem: TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: mediaType, name: name, originalName: originalName ?? "", year: year,
                         overview: overview ?? "", poster: poster, backdrop: nil, rating: nil, genreIDs: [])
    }
}

private extension TMDBCatalog.Feed {
    var brandFilter: TMDBCatalog.Filter {
        let mapping: [Self: (Int, TMDBMatch.MediaType)] = [.netflix: (213, .tv), .disney: (2739, .tv), .appleTV: (2552, .tv), .hbo: (49, .tv), .primeVideo: (1024, .tv), .paramountPlus: (4330, .tv), .warner: (174, .movie), .universal: (33, .movie), .paramount: (4, .movie), .sony: (34, .movie), .waltDisney: (2, .movie)]
        let value = mapping[self]!
        return .studio(value.0, type: value.1)
    }
}

#if os(tvOS)
private struct DiscoverTVShelf: View {
    let feed: TMDBCatalog.Feed
    let items: [TMDBCatalog.Item]
    let initial: TMDBCatalog.Page?
    let landscape: Bool
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        DiscoverTVNativeShelf(items: items, identifier: feed.rawValue, landscape: landscape) { item in
            if let item {
                openRoute?(Route { AnyView(DiscoverDetailView(item: item)) })
            } else {
                openRoute?(Route { AnyView(DiscoverListView(feed: feed, initial: initial)) })
            }
        }.frame(height: (landscape ? DiscoverLayout.landscapeWidth * 9 / 16 : 330) + DiscoverLayout.captionHeight + 48)
    }
}
#endif

#if !os(tvOS)
/// How big a See All page draws its posters (#3915): Large is two to a row on every iPhone, Medium three and Small
/// four, so each choice looks different (#5863). Every See All page of Discover shares the choice.
enum DiscoverGridSize: String, CaseIterable, Identifiable {
    case large, medium, small
    static let key = "discover.gridSize"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .large: L10n.text("Large")
        case .medium: L10n.text("Medium")
        case .small: L10n.text("Small")
        }
    }
    var symbol: String {
        switch self {
        case .large: "square.grid.2x2"
        case .medium: "square.grid.3x3"
        case .small: "square.grid.4x3.fill"
        }
    }
    /// The narrowest a poster may be: the grid fits as many of this width as the page allows. Large was the rail's own
    /// poster width, which fitted a third column on the widest phones, so Large and Medium drew the same grid there
    /// (#5863); a little wider, Large keeps two across while Medium fits three and Small four.
    private var posterWidth: CGFloat {
        switch self {
        case .large: DiscoverLayout.posterWidth + 14
        case .medium: 96
        case .small: 72
        }
    }
    var columns: [GridItem] { [GridItem(.adaptive(minimum: posterWidth), spacing: self == .small ? 10 : DiscoverLayout.spacing, alignment: .top)] }
    var rowSpacing: CGFloat { self == .large ? 22 : 16 }
}

/// The See All pages' poster size menu, in the navigation bar.
struct DiscoverGridSizeMenu: View {
    @Binding var size: DiscoverGridSize
    var body: some View {
        let title = L10n.text("Poster Size")
        Menu {
            Picker(title, selection: $size) {
                ForEach(DiscoverGridSize.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(title, systemImage: size.symbol)
        }
        .accessibilityIdentifier("discover.gridSize")
        .help(title)
    }
}
#endif

// MARK: Douban

extension DoubanCatalog.Feed {
    static func visible(master: Bool, movies: Bool, series: Bool, variety: Bool) -> [DoubanCatalog.Feed] {
        guard master else { return [] }
        return allCases.filter { feed in
            switch feed {
            case .movies: movies
            case .television: series
            case .variety: variety
            }
        }
    }

    var title: String {
        switch self {
        case .movies: L10n.text("Douban Hot Movies")
        case .television: L10n.text("Douban Hot Series")
        case .variety: L10n.text("Douban Hot Variety Shows")
        }
    }
}

private extension DoubanCatalog.Item {
    var caption: String {
        [year.map(String.init), rating.map { L10n.text("Douban") + " " + $0.formatted(.number.precision(.fractionLength(1))) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

extension DoubanCatalog.Item {
    /// Douban's score as a badge.
    var ratingValues: [RatingValue] {
        guard let rating, rating > 0 else { return [] }
        return [RatingValue(site: .douban, score: rating.formatted(.number.precision(.fractionLength(1))), name: L10n.text("Douban"))]
    }
}

/// The year, then Douban's score as its badge, on one line under a Douban cover.
private struct DoubanCaption: View {
    let item: DoubanCatalog.Item
    var size = DiscoverLayout.secondary
    // These captions sit on the dark Discover backdrop (and its See All pages), so the year and the score must stay
    // white whatever the surrounding color scheme: `Color.primary` resolves to black when a light scheme leaks in,
    // leaving both unreadable on the dark cover (#3235).
    var factsColor = Color.white.opacity(0.56)
    var badgeColor = Color.white.opacity(0.8)
    var body: some View {
        CardFactsLine(facts: [item.year.map(String.init) ?? ""], values: item.ratingValues, size: size,
                      factsColor: factsColor, badgeColor: badgeColor)
    }
}

/// A Douban title as Discover draws its covers, with the year and Douban's score under it.
private struct DoubanTile: View {
    let item: DoubanCatalog.Item
    /// On Discover's own light page (Featured Titles off, light appearance), not on a dark cover.
    var light = false
    var body: some View {
        #if os(tvOS)
        VStack(spacing: 5) {
            PosterImage(url: item.cover).frame(width: DiscoverLayout.posterWidth, height: DiscoverLayout.posterWidth * 1.5)
                .overlay(alignment: .bottomLeading) { DoubanAudienceBadge(item: item, size: 34).padding(10) }
            VStack(spacing: 0) {
                Text(ContentText.display(item.title)).font(.system(size: DiscoverLayout.caption))
                DoubanCaption(item: item, factsColor: .white.opacity(0.5))
            }.lineLimit(1).cardCaption()
        }.frame(width: DiscoverLayout.posterWidth)
        #else
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { PosterImage(url: item.cover) }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .overlay(alignment: .bottomLeading) { DoubanAudienceBadge(item: item, size: 20).padding(6) }
                .zoomCover(cornerRadius: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(ContentText.display(item.title)).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
                Group {
                    if light { DoubanCaption(item: item, factsColor: .black.opacity(0.5), badgeColor: .black.opacity(0.7)) }
                    else { DoubanCaption(item: item) }
                }.frame(height: DiscoverLayout.secondary + 4, alignment: .leading)
            }.frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
        }
        .accessibilityElement(children: .combine)
        #endif
    }
}

/// A Douban cover's line-up, as TMDB covers have (`AudienceCoverBadge`), once the TMDB Worker gives its TMDB title.
struct DoubanAudienceBadge: View {
    let item: DoubanCatalog.Item
    let size: CGFloat
    @State private var entry: DoubanMatchStore.Entry

    init(item: DoubanCatalog.Item, size: CGFloat) {
        self.item = item
        self.size = size
        _entry = State(initialValue: DoubanMatchStore.shared.entry(item.id))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if audienceLineupsVisible, let work = entry.match?.key { AudienceCoverBadge(work: work, size: size) }
        }
        .onAppear { if audienceLineupsVisible { DoubanMatchStore.shared.want(item) } }
        .onChange(of: audienceLineupsVisible) { _, visible in if visible { DoubanMatchStore.shared.want(item) } }
        .allowsHitTesting(false)
    }
}

/// A whole Douban list, as Discover's See All pages: Douban's lists run to a few hundred titles, 30 at a time.
private struct DoubanListView: View {
    let feed: DoubanCatalog.Feed
    @State private var items: [DoubanCatalog.Item]
    #if !os(tvOS)
    @StoredSetting(DiscoverGridSize.key) private var gridSize = DiscoverGridSize.large
    #endif
    @State private var loading = false
    @State private var failed = false
    @State private var ended = false
    // Each list starts in Douban's original order. The sorted view never changes the server's paging cursor.
    @State private var sortsByRating = false
    @State private var changedSort = false
    private var displayedItems: [DoubanCatalog.Item] {
        sortsByRating ? DoubanCatalog.ratingOrdered(items) : items
    }
    init(feed: DoubanCatalog.Feed, initial: [DoubanCatalog.Item]) {
        self.feed = feed
        // The shelf's titles can come from a kept list, which never went through the parser's
        // de-duplication: one title twice is one identity twice in the grid below (#11639).
        var seen = Set<String>()
        _items = State(initialValue: initial.filter { seen.insert($0.id).inserted })
    }
    var body: some View {
        ScrollView {
            #if os(tvOS)
            Text(feed.title).font(.system(size: 52, weight: .semibold)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                .frame(maxWidth: .infinity).padding(.top, 60)
            HStack(spacing: 20) {
                sortMenu
                if sortsByRating { sortedCount }
            }
            .padding(.top, 30).focusSection()
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(DiscoverLayout.posterWidth), spacing: 55, alignment: .top), count: 6), spacing: 66) {
                cells
            }.padding(.top, 54)
            #else
            if sortsByRating {
                HStack {
                    Text(L10n.text("Rating ↓"))
                    Spacer()
                    sortedCount
                }
                .font(.subheadline)
                .padding(.horizontal, DiscoverLayout.gutter).padding(.top, 6)
            }
            LazyVGrid(columns: gridSize.columns, alignment: .leading, spacing: gridSize.rowSpacing) {
                cells
            }.padding(DiscoverLayout.gutter)
            #endif
            if failed {
                Button(L10n.text("Try Again")) { Task { await loadMore() } }.padding()
            } else if loading {
                ProgressView().padding()
            } else if !ended && (sortsByRating || changedSort) {
                // A sorted page can move its last title when another page lands. Load more explicitly, rather
                // than walking the entire feed while the same last card stays on screen.
                Button(L10n.text("More")) { Task { await loadMore() } }.padding()
                    .accessibilityIdentifier("discover.douban.loadMore")
            }
        }
        #if os(tvOS)
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle(feed.title)
        #if os(macOS)
        .darkToolbarTitle()
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                sortMenu
                DiscoverGridSizeMenu(size: $gridSize)
            }
        }
        #if os(iOS)
        // This page is painted dark whatever the system setting. Without a dark toolbar scheme the title and
        // back button use the system's light-mode ink, invisible against the dark scroll-edge background until
        // a scroll gives the bar an opaque one; dark mode happened to work because its ink was already light.
        .barsColorScheme(.dark)
        #endif
        #endif
        .background { DiscoverCanvas(poster: items.first?.cover) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .task { if items.isEmpty { await loadMore() } }
        // Opening this list quits the app for one Mac viewer (#11639), with no log saying how far it
        // got: this line, then a page line, then a title line, or none of them, separates the grid,
        // the next page and a title's own page.
        .onAppear { Diagnostics.shared.record(.info, "douban", "list=\(feed.rawValue) opened titles=\(items.count)") }
    }
    private var sortMenu: some View {
        Menu {
            Button {
                setRatingSort(false)
            } label: {
                Label(L10n.text("Default"), menuIcon: sortsByRating ? "list.bullet" : "checkmark")
            }
            Button {
                setRatingSort(true)
            } label: {
                Label(L10n.text("Rating ↓"), menuIcon: sortsByRating ? "checkmark" : "arrow.down")
            }
        } label: {
            Label(L10n.text(sortsByRating ? "Rating ↓" : "Sort By"), toolbarIcon: "arrow.up.arrow.down")
                #if !os(tvOS)
                .labelStyle(.iconOnly)
                #endif
        }
        #if os(tvOS)
        .menuStyle(.button).buttonStyle(DiscoverTVChipStyle(active: sortsByRating))
        #endif
        .accessibilityIdentifier("discover.douban.sort")
        .accessibilityLabel(L10n.text(sortsByRating ? "Rating ↓" : "Sort By"))
    }

    private var sortedCount: some View {
        // The feed isn't server-sorted: make the size of this (loaded) selection visible.
        Text(L10n.text("%lld titles", items.count)).foregroundStyle(.secondary)
    }

    private func setRatingSort(_ on: Bool) {
        if sortsByRating != on {
            changedSort = true
            sortsByRating = on
        }
    }

    private var cells: some View {
        ForEach(displayedItems) { item in
            RouteLink { DoubanTitleView(item: item) } label: {
                #if os(tvOS)
                DoubanTile(item: item)
                #else
                DoubanTile(item: item).frame(maxWidth: .infinity)
                #endif
            }
            #if os(tvOS)
            .cardButton()
            #else
            .tmdbCardButton()
            #endif
            .accessibilityIdentifier("discover.douban.list.\(item.id)")
            .task(id: sortsByRating) {
                if !sortsByRating, item.id == items.last?.id { await loadMore() }
            }
        }
    }
    private func loadMore() async {
        guard !loading, !ended else { return }
        loading = true; failed = false
        defer { loading = false }
        do {
            let page = try await DoubanCatalog.items(feed, start: items.count)
            guard !Task.isCancelled else { return }
            var seen = Set(items.map(\.id))
            let fresh = page.filter { seen.insert($0.id).inserted }
            items += fresh
            ended = fresh.isEmpty
            Diagnostics.shared.record(.info, "douban", "list=\(feed.rawValue) page titles=\(items.count) fresh=\(fresh.count)")
        } catch {
            if !Task.isCancelled {
                failed = true
                Diagnostics.shared.record(.warning, "douban", "list=\(feed.rawValue) page failed=\(String(reflecting: error))")
            }
        }
    }
}

/// A Douban title opens as the TMDB title of the same kind, name and year, with its seasons, cast and Search
/// Sources. Without one it keeps Douban's card, and Search Sources looks for it by its Douban name.
struct DoubanTitleView: View {
    @Environment(Store.self) private var store
    let item: DoubanCatalog.Item
    @State private var match: TMDBCatalog.Item?
    @State private var looked = false
    var body: some View {
        Group {
            // Douban's name goes with it: a source lists the title by the name it was released under (#2744).
            if let match { DiscoverDetailView(item: match, doubanItem: item) }
            else if looked { card }
            else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: item.id) {
            guard !looked else { return }
            // The row already asked the TMDB Worker (DoubanMatchStore): its title opens at once.
            if let known = DoubanMatchStore.shared.entry(item.id).match {
                match = known.catalogItem
                Diagnostics.shared.record(.info, "douban", "title=\(item.id) matched=true kept=true")
                looked = true
                return
            }
            let results = (try? await TMDBMatch.search(DoubanCatalog.searchTitle(item))) ?? []
            guard !Task.isCancelled else { return }
            match = DoubanCatalog.match(item, in: results)?.catalogItem
            Diagnostics.shared.record(.info, "douban", "title=\(item.id) matched=\(match != nil)")
            looked = true
        }
    }

    private var card: some View {
        ScrollView {
            VStack(spacing: 16) {
                PosterImage(url: item.cover).frame(width: 220, height: 330).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(ContentText.display(item.title)).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                if !item.caption.isEmpty { DoubanCaption(item: item, size: 16).font(.headline).opacity(0.7) }
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.subheadline).opacity(0.6).multilineTextAlignment(.center) }
                DiscoverFindSourcesButton(title: item.title).padding(.top, 8).accessibilityIdentifier("discover.douban.findSources")
            }.padding(40).frame(maxWidth: .infinity)
        }
        .background { DiscoverCanvas(poster: item.cover) }
        .foregroundStyle(.white).preferredColorScheme(.dark)
    }
}

/// Edit Layout on Discover: Featured Titles' switch, then every shelf with its switch, in order. A shelf moves by dragging
/// (iPhone, iPad, Mac) or from its menu (everywhere; press and hold on Apple TV) (#3663).
private struct DiscoverLayoutEditor: View {
    @Binding var order: String
    let shown: (DiscoverSection) -> Binding<Bool>
    let doubanFeedShown: (DoubanCatalog.Feed) -> Binding<Bool>
    /// Whether the hero and a title's page play their trailer by themselves (#6905).
    @StoredSetting("discover.autoplayTrailers") private var autoplaysTrailers = true
    /// Whether a title's page searches the viewer's sources by itself when it opens (#6742).
    @StoredSetting("discover.autoSearchSources") private var autoSearchesSources = true
    /// Whether the movies starred here also show on the Favorites page (#6854); off by default.
    @StoredSetting("favorites.discoverMovies") private var moviesInFavorites = false
    #if !os(tvOS)
    @State private var addsSource = false
    #endif
    var body: some View {
        let shelves = DiscoverSection.ordered(order).filter { $0 != .hero }
        let save: ([String]) -> Void = { order = $0.joined(separator: ",") }
        List {
            Section { toggle(.hero) }
            Section {
                Toggle(L10n.text("Autoplay Trailers"), isOn: $autoplaysTrailers)
                    #if !os(tvOS)
                    .settingsSwitch()
                    #endif
                    .accessibilityIdentifier("discover.layout.autoplayTrailers")
            }
            Section {
                Toggle(L10n.text("Auto Search Sources"), isOn: $autoSearchesSources)
                    #if !os(tvOS)
                    .settingsSwitch()
                    #endif
                    .accessibilityIdentifier("discover.layout.autoSearchSources")
            } footer: {
                Text(L10n.text("When off, a title's page waits for Search Sources before searching your sources."))
            }
            Section {
                DiscoverSeriesRegionPicker()
            } header: {
                Text(TMDBCalendar.Kind.tv.shelfTitle)
            }
            Section {
                Toggle(L10n.text("Show Starred Titles in Favorites"), isOn: $moviesInFavorites)
                    #if !os(tvOS)
                    .settingsSwitch()
                    #endif
                    .accessibilityIdentifier("discover.layout.moviesInFavorites")
            } footer: {
                Text(L10n.text("Movies and TV shows starred on Discover also appear on the Favorites page."))
            }
            #if !os(tvOS)
            DiscoverSourceRowsEditor(adding: $addsSource)
            #endif
            Section {
                ForEach(shelves) { section in
                    toggle(section).contextMenu {
                        let ids = shelves.map(\.rawValue), index = shelves.firstIndex(of: section) ?? 0
                        Button { save(RowOrder.step(ids, section.rawValue, by: -1)) } label: { Label(L10n.text("Move Up"), menuIcon: "arrow.up") }
                            .disabled(index == 0)
                        Button { save(RowOrder.step(ids, section.rawValue, by: 1)) } label: { Label(L10n.text("Move Down"), menuIcon: "arrow.down") }
                            .disabled(index == shelves.count - 1)
                    }
                }
                #if !os(tvOS)
                .onMove { save(RowOrder.move(shelves.map(\.rawValue), fromOffsets: $0, toOffset: $1)) }
                #endif
            } footer: {
                #if os(tvOS)
                Text(L10n.text("Press and hold a shelf to move it."))
                #else
                Text(L10n.text("Drag a shelf to move it."))
                #endif
            }
            Section {
                ForEach(DoubanCatalog.Feed.allCases, id: \.self) { feed in
                    Toggle(feed.title, isOn: doubanFeedShown(feed))
                        #if !os(tvOS)
                        .settingsSwitch()
                        #endif
                        .accessibilityIdentifier("discover.layout.douban." + feed.rawValue)
                }
                .disabled(!shown(.douban).wrappedValue)
            } header: {
                Text(DiscoverSection.douban.title)
            }
        }
        #if os(iOS)
        // The drag handles from the start: this page is only for arranging.
        .environment(\.editMode, .constant(.active))
        #endif
        #if !os(tvOS)
        .sheet(isPresented: $addsSource) { DiscoverSourceRowPicker() }
        #endif
    }

    private func toggle(_ section: DiscoverSection) -> some View {
        Toggle(section.title, isOn: shown(section))
            #if !os(tvOS)
            .settingsSwitch()
            #endif
            .accessibilityIdentifier("discover.layout." + section.rawValue)
    }
}

/// Discover's sections under the hero. On iPhone and iPad an eager stack: the page's rails are built once and kept, not
/// built again every time one scrolls back into view (a rail of covers coming in cost about 20 ms, one late frame in
/// three while scrolling). Each rail stays a lazy row, so only its first covers are built. tvOS and the Mac keep the lazy
/// stack.
/// Reads the model for one section by itself, so a list landing draws that section again and not the page.
private struct DiscoverScope<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

private struct DiscoverRows<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 30) { content }
        #else
        LazyVStack(alignment: .leading, spacing: 30) { content }
        #endif
    }
}

/// TMDB lookups the Discover shelves and the assistant's Yingxia lists share.
enum DiscoverTitles {
    /// TMDB's details for each title, looked up together (they are kept on the device), in the order asked; nil for
    /// one TMDB doesn't answer or that has no poster.
    static func items(_ titles: some Collection<(type: TMDBMatch.MediaType, id: Int)>) async -> [TMDBCatalog.Item?] {
        let found = await withTaskGroup(of: (Int, TMDBCatalog.Item?).self) { group in
            for (position, title) in titles.enumerated() {
                group.addTask {
                    guard let value = try? await TMDBMatch.details(title.type, id: title.id, season: nil) else { return (position, nil) }
                    return (position, TMDBCatalog.Item(id: title.id, mediaType: title.type, name: value.name, originalName: value.originalName,
                                                       year: value.year, overview: value.overview, poster: value.poster,
                                                       backdrop: value.backdrop, rating: value.rating, genreIDs: [], date: value.date))
                }
            }
            var out = [TMDBCatalog.Item?](repeating: nil, count: titles.count)
            for await (position, item) in group where item?.poster != nil { out[position] = item }
            return out
        }
        return found
    }
}

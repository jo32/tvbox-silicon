import SwiftUI
import TVCore

#if os(tvOS)
/// Watch Now on Apple TV, laid out as Discover is: what you were watching last fills the top of the screen over its own
/// artwork, which tints the page, and every section below is a row of covers that lift under focus, with captions that
/// move down with them.
struct WatchNowTVPage: View {
    @Environment(Store.self) private var store
    @StoredSetting(HomeHeroPosterPreference.key) private var showsHomeHeroPoster = HomeHeroPosterPreference.standard
    let config: Subscription
    let sections: Set<HomeSection>
    @State private var hero = WatchNowHeroState()

    /// The newest titles Continue Watching lists, for the hero (#7932).
    private var upNext: [PlaybackHistoryEntry] {
        guard sections.contains(.upNext) else { return [] }
        return WatchNowQueue.upNext(store.visibleHistory)
    }

    var body: some View {
        GeometryReader { proxy in
            let heroHeight = DiscoverLayout.heroHeight(proxy.size.width)
            let entries = upNext
            let showHero = showsHomeHeroPoster && !entries.isEmpty
            ZStack(alignment: .top) {
                if showHero {
                    WatchNowTVBackdrop(state: hero, width: proxy.size.width, height: heroHeight)
                } else {
                    DiscoverBackdrop(paint: nil, width: proxy.size.width, heroHeight: heroHeight, scrollY: 0, trailer: nil, playsTrailer: false)
                }
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 30) {
                            if showHero {
                                WatchNowTVHero(entries: entries, state: hero).frame(width: proxy.size.width, height: heroHeight)
                            }
                            // A holiday's greeting and picks lead the rows while it lasts.
                            FestivalShelf()
                            rows
                        }
                        // Without the hero (nothing watched yet) the first row would sit under the sidebar's Watch Now
                        // pill, as on Discover.
                        .padding(.top, showHero ? 0 : 150)
                        .padding(.bottom, 60)
                        // As Discover (#3412): the geometry reader only on tvOS 17, where there is no onScrollGeometryChange.
                        .modifier(DiscoverScrollReader(space: "watchNowScroll"))
                    }
                    .coordinateSpace(name: "watchNowScroll")
                    // Stops at the hero's foot, where the backdrop has faded out, as on Discover.
                    .modifier(DiscoverScrollObserver { value in
                        let y = min(value, heroHeight)
                        if hero.scrollY != y { hero.scrollY = y }
                    })
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    #if DEBUG
                    // `-qaScroll <row>` (continue, recommendations, favorites, live) scrolls there, for screenshots.
                    .task { if let target = QALaunch.scrollTarget { try? await Task.sleep(for: .seconds(8)); reader.scrollTo(target, anchor: .top) } }
                    #endif
                }
            }
            .task(id: showHero ? entries.map(\.id) : []) {
                if showHero { await hero.load(entries, history: store.visibleHistory) }
            }
        }
        .festivalCelebration()
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }

    @ViewBuilder private var rows: some View {
        // The Following Calendar (#11418): the phone keeps it in Watch Now's toolbar, which the TV page has
        // none of, so it leads the rows instead. Only once the viewer follows something, as Discover's shelf.
        if !store.followedShows.shows.isEmpty {
            RouteLink { DiscoverFollowingView() } label: {
                Label(L10n.text("Following Calendar"), systemImage: "calendar")
            }
            .controlButton()
            .padding(.horizontal, DiscoverLayout.gutter)
            .focusSection()
            .accessibilityIdentifier("home.followingCalendar")
        }
        // In the viewer's order, with the sources they added (#3808).
        ForEach(store.watchNowRows(config, shown: sections)) { row in
            switch row {
            case .section(let section): sectionRow(section)
            case .source(let site): WatchNowTVSourceRail(site: site, config: config)
            case .custom(let site, let custom): WatchNowCustomRow(site: site, custom: custom, config: config)
            }
        }
        WatchNowEditButton().focusSection()
    }

    @ViewBuilder private func sectionRow(_ section: HomeSection) -> some View {
        switch section {
        case .upNext: EmptyView()
        case .continueWatching:
            // The hero already shows the newest unfinished titles, but the rail keeps them too: on the phone
            // leaving them out hid the whole rail when five or fewer were unfinished, and viewers kept
            // reporting it missing (#7477, as on the phone before).
            let history = store.continueWatching
            if !history.isEmpty {
                WatchNowTVRail(title: L10n.text("Continue Watching"), seeAll: WatchNowTVSeeAll(height: HistoryMetrics.landscapeCard / HistoryMetrics.landscapeShape) { store.section = .history }) {
                    ForEach(history.prefix(12)) {
                        HistoryCard(entry: $0, posterAspectRatio: HistoryMetrics.landscapeShape, cardWidth: HistoryMetrics.landscapeCard)
                    }
                }
                .id("continue")
            }
        case .pinnedSources:
            let pinned = store.orderedSites(config).filter { store.pinnedSources.contains($0, origin: config.origin) }
            if !pinned.isEmpty {
                PinnedSourcesCards(pinned: pinned, config: config) { WatchNowTVHeading(title: L10n.text("Pinned Sources")) }
            }
        case .recommendations: RecommendationsView(config: config, rails: true).id("recommendations")
        case .favorites:
            if !store.homeFavoriteCards.isEmpty {
                WatchNowTVRail(title: store.homeFavoritesTitle, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = store.homeFavoritesSection }) {
                    ForEach(Array(store.homeFavoriteCards.prefix(20))) { one in
                        switch one {
                        case .saved(let item): WatchNowTVFavorite(item: item)
                        case .movie(let title): DiscoverFavoriteLink(title: title) { WatchNowTVCover(title: ContentText.display(title.name), detail: title.year.map(String.init) ?? "", poster: title.poster) }
                        case .series(let show): DiscoverFavoriteLink(title: show) { WatchNowTVCover(title: ContentText.display(show.name), detail: show.year.map(String.init) ?? "", poster: show.poster) }
                        }
                    }
                }
                .id("favorites")
            }
        case .mangaRecent:
            let comics = MangaStore.shared.history
            if !comics.isEmpty {
                WatchNowTVRail(title: HomeSection.mangaRecent.title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = .manga }) {
                    ForEach(Array(comics.prefix(20))) { progress in
                        RouteLink { MangaDetailView(comic: progress.comic, continuesReading: true) } label: {
                            WatchNowTVCover(title: progress.comic.title, detail: MangaProgressText.short(progress), poster: nil, comic: progress.comic)
                        }
                        .cardButton()
                    }
                }
                .id("mangaRecent")
            }
        case .novelRecent:
            let novels = NovelLibrary.recentlyRead(NovelStore.shared.shelf)
            if !novels.isEmpty {
                WatchNowTVRail(title: HomeSection.novelRecent.title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = .novels }) {
                    ForEach(Array(novels.prefix(20))) { entry in
                        RouteLink { NovelDetailView(book: entry.book, continuesReading: true) } label: {
                            WatchNowTVCover(title: entry.book.name, detail: NovelProgressText.short(entry), poster: nil, book: entry.book)
                        }
                        .cardButton()
                    }
                }
                .id("novelRecent")
            }
        case .mangaFavorites:
            let comics = MangaStore.shared.favorites
            if !comics.isEmpty {
                WatchNowTVRail(title: HomeSection.mangaFavorites.title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = .manga }) {
                    ForEach(Array(comics.prefix(20))) { favorite in
                        RouteLink { MangaDetailView(comic: favorite.comic, continuesReading: true) } label: {
                            WatchNowTVCover(title: favorite.comic.title, detail: favorite.comic.subtitle, poster: nil, comic: favorite.comic)
                        }
                        .cardButton()
                    }
                }
                .id("mangaFavorites")
            }
        case .novelFavorites:
            let novels = NovelLibrary.shown(NovelStore.shared.shelf)
            if !novels.isEmpty {
                WatchNowTVRail(title: HomeSection.novelFavorites.title, seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height) { store.section = .novels }) {
                    ForEach(Array(novels.prefix(20))) { entry in
                        RouteLink { NovelDetailView(book: entry.book, continuesReading: true) } label: {
                            WatchNowTVCover(title: entry.book.name, detail: entry.book.author, poster: nil, book: entry.book)
                        }
                        .cardButton()
                    }
                }
                .id("novelFavorites")
            }
        case .liveTV:
            if !store.liveSources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowTVHeading(title: L10n.text("Live TV"))
                    // Every platform, then one row of playlists.
                    LiveSourceGrid(sources: store.liveSources.filter(\.isBuiltIn) + store.liveSources.filter { !$0.isBuiltIn }.prefix(3), titled: false)
                        .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
                        .focusSection()
                }
                .id("live")
            }
        }
    }
}

/// The shown title's artwork behind the whole page, fading as the page scrolls, as on Discover.
private struct WatchNowTVBackdrop: View {
    let state: WatchNowHeroState
    let width: CGFloat
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        DiscoverBackdrop(paint: state.paint, width: width, heroHeight: height, scrollY: state.scrollY, trailer: nil, playsTrailer: false,
                         heroCover: true, coverFailed: state.coverFailed)
            .id(state.selected)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: state.selected)
    }
}

/// Up Next: the title's logo or name, where you are in it, Resume and its page; the dots move between the newest
/// titles not finished yet, and Select on one resumes it.
private struct WatchNowTVHero: View {
    @Environment(Store.self) private var store
    @Environment(\.openHistoryDetails) private var openDetails
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entries: [PlaybackHistoryEntry]
    let state: WatchNowHeroState
    @FocusState private var focus: Focus?
    @AppStorage(HistoryFileDetails.key) private var showsFileDetails = false
    private enum Focus: Hashable { case resume, details, page(Int) }

    private var entry: PlaybackHistoryEntry { entries.first { $0.id == state.selected } ?? entries[0] }

    var body: some View {
        let entry = entry
        let details = state.details[entry.id]
        VStack(alignment: .leading, spacing: 12) {
            Spacer(minLength: 0)
            Text(L10n.text("Up Next")).font(.system(size: 24, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Group {
                if let logo = details?.logo {
                    WatchNowTVLogo(url: logo).id(logo)
                } else {
                    Text(entry.context.displayVideoName).font(.system(size: 64, weight: .bold)).lineLimit(2)
                        .frame(maxWidth: 900, alignment: .leading)
                }
            }
            .accessibilityAddTraits(.isHeader)
            Text([EpisodeLabels.historyLabel(entry.context.episodeName, showsDetails: showsFileDetails), SourceLabel(entry.context.sourceName).text, HistoryFormat.status(entry)]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 24)).monospacedDigit().lineLimit(1)
            if let overview = details?.overview, !overview.isEmpty {
                Text(overview).font(.system(size: 24)).lineSpacing(4).lineLimit(2)
                    .frame(width: 760, alignment: .leading).foregroundStyle(.white.opacity(0.85))
            }
            if entry.duration > 0, !entry.completed {
                Capsule().fill(.white.opacity(0.25)).frame(width: 420, height: 6)
                    .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 420 * entry.progress) }
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 20) {
                GlassGroup(spacing: 20) {
                    HStack(spacing: 20) {
                        Button { store.resume(entry) } label: {
                            // Preparing can take seconds and nothing opens until it is done (#11715): a spinner
                            // where the play icon was, as on the Continue Watching cards, not a still hourglass.
                            if store.resumingHistoryID == entry.id {
                                HStack(spacing: 12) { ProgressView(); Text(L10n.text("Resume")) }
                            } else {
                                Label(L10n.text("Resume"), systemImage: "play.fill")
                            }
                        }
                        .focused($focus, equals: .resume)
                        .accessibilityIdentifier("home.upNext.resume")
                        if let route = detailsRoute(entry) {
                            Button { openDetails?(route) } label: { Label(L10n.text("Show Details"), systemImage: "info.circle") }
                                .focused($focus, equals: .details)
                                .accessibilityIdentifier("home.upNext.details")
                        }
                    }
                    .controlButton()
                }
                if entries.count > 1 { dots }
            }
            .padding(.top, 18)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, DiscoverLayout.gutter).padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            // No TMDB backdrop: the page is tinted by the title's own cover, blurred, so show that cover itself too.
            if state.paints[entry.id] != nil, details?.backdrop == nil, let cover = Optional(state.covers[entry.id] ?? entry.context), let poster = cover.poster {
                WatchNowTVHeroArt(url: poster, headers: cover.posterHeaders ?? [:])
                    .id(entry.id).transition(.opacity)
            }
        }
        .focusSection()
        .defaultFocus($focus, .resume)
        .onChange(of: focus) { _, value in
            guard case .page(let index) = value, entries.indices.contains(index) else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { state.selected = entries[index].id }
        }
    }

    /// One dot a title; focus shows it, Select resumes it.
    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(entries.indices, id: \.self) { index in
                let shown = entries[index].id == entry.id
                Button { store.resume(entries[index]) } label: {
                    Circle().fill(.white.opacity(shown ? 1 : 0.35))
                        .frame(width: focus == .page(index) ? 13 : 8, height: focus == .page(index) ? 13 : 8)
                        .frame(width: 28, height: 48).contentShape(Rectangle())
                }
                .buttonStyle(WatchNowTVDotStyle())
                .focused($focus, equals: .page(index))
                .accessibilityLabel(entries[index].context.displayVideoName)
                .accessibilityAddTraits(shown ? [.isSelected] : [])
                .accessibilityIdentifier("home.upNext.page.\(index)")
            }
        }
        .padding(.horizontal, 16)
        .background { Capsule().fill(.white.opacity(isPage ? 0.16 : 0)) }
        .overlay { Capsule().strokeBorder(.white.opacity(isPage ? 0.6 : 0), lineWidth: 2).allowsHitTesting(false) }
        .padding(.leading, 12)
    }

    private var isPage: Bool { if case .page = focus { true } else { false } }

    private func detailsRoute(_ entry: PlaybackHistoryEntry) -> Route? {
        guard openDetails != nil, let client = store.historyClient(entry) else { return nil }
        let video = entry.listVideo
        return Route { AnyView(VideoDetailView(video: video, client: client)) }
    }
}

/// A title's own cover in the hero when TMDB has no backdrop. A landscape one (Bilibili's, a drive's still) fills the
/// hero as a backdrop does, dark toward the text and fading into the page; a portrait one stands whole on the right,
/// where filling the hero would crop most of it away.
private struct WatchNowTVHeroArt: View {
    let url: URL
    let headers: [String: String]
    @State private var image: CGImage?
    var body: some View {
        // A clear base, so the loading task runs before there is anything to show.
        ZStack {
            Color.clear
            if let image, image.width * 10 >= image.height * 13 {
                // From the top: covers put their titles there, and the foot fades into the page anyway.
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).clipped()
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.75), location: 0), .init(color: .black.opacity(0.3), location: 0.45),
                                               .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing)
                    }
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                                         startPoint: .top, endPoint: .bottom))
            } else if image != nil {
                WatchNowTVHeroCover(url: url, headers: headers).padding(.trailing, DiscoverLayout.gutter)
            }
        }
        .animation(.easeOut(duration: 0.3), value: image == nil)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: url) { image = await TMDBArtwork.load(url, maxPixels: 2400, headers: headers) }
    }
}

/// A title's own cover, whole and sharp, on the right of the hero: a portrait one keeps its shape.
private struct WatchNowTVHeroCover: View {
    let url: URL
    let headers: [String: String]
    @State private var aspect: CGFloat?
    var body: some View {
        GeometryReader { proxy in
            let box = CGSize(width: proxy.size.width * 0.4, height: proxy.size.height * 0.62)
            let shape = aspect ?? 2.0 / 3.0
            let size = shape > box.width / max(box.height, 1)
                ? CGSize(width: box.width, height: box.width / shape) : CGSize(width: box.height * shape, height: box.height)
            PosterImage(url: url, headers: headers, aspect: $aspect)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                .shadow(color: .black.opacity(0.5), radius: 34, y: 18)
                .opacity(aspect == nil ? 0 : 1)
                .animation(.easeOut(duration: 0.25), value: aspect == nil)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
                .offset(y: 36)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct WatchNowTVDotStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.85 : 1) }
}

private struct WatchNowTVLogo: View {
    let url: URL
    @State private var aspect: CGFloat?
    var body: some View {
        TMDBArtwork(url: url, maxPixels: 1200, fill: false, aspect: $aspect)
            .frame(width: min(580, 160 * (aspect ?? 3.2)), height: 160, alignment: .leading)
    }
}

/// A section's name, as Discover's: plain, large, and not a button.
struct WatchNowTVHeading: View {
    let title: String
    /// The page's margin: Discover's by default; Manga's pages keep their own.
    var gutter = DiscoverLayout.gutter
    var body: some View {
        Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
            .frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .padding(.horizontal, gutter)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A section as a row of covers under its name.
struct WatchNowTVRail<Content: View>: View {
    let title: String
    var seeAll: WatchNowTVSeeAll? = nil
    var gutter = DiscoverLayout.gutter
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchNowTVHeading(title: title, gutter: gutter)
            WatchNowTVRow(seeAll: seeAll, gutter: gutter, content: content)
        }
    }
}

/// A row of covers with room for the focus lift. See All waits at the start of the row, as on Discover: a sliver in the
/// margin, invisible, that Left from the first cover lands on and opens; it closes again when focus leaves it.
struct WatchNowTVRow<Content: View>: View {
    var seeAll: WatchNowTVSeeAll? = nil
    var gutter = DiscoverLayout.gutter
    @ViewBuilder let content: () -> Content
    @FocusState private var seeAllFocused: Bool
    @State private var revealed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) {
                if let seeAll { seeAll.revealing(revealed).focused($seeAllFocused) }
                content()
            }
            .padding(.leading, seeAll != nil && !revealed ? gutter - DiscoverLayout.spacing - 1 : gutter)
            .padding(.trailing, gutter).padding(.vertical, 24)
        }
        .scrollClipDisabled().scrollIndicators(.hidden)
        .focusSection()
        .onChange(of: seeAllFocused) { _, focused in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { revealed = focused }
        }
    }
}

/// A title as Discover shows one on the TV: the cover, lifted by the system under focus, over centred captions.
/// Landscape for videos whose covers are 16:9 (Bilibili's), at Discover's landscape width.
struct WatchNowTVCover: View {
    static let width = DiscoverLayout.posterWidth
    static let height = DiscoverLayout.posterWidth * 1.5
    static let landscapeWidth = DiscoverLayout.landscapeWidth
    static let landscapeHeight = DiscoverLayout.landscapeWidth * 9 / 16
    let title: String
    let detail: String
    let poster: URL?
    var headers: [String: String] = [:]
    var landscape = false
    /// A word on the cover's corner (LIVE), painted into it so it lifts with the picture.
    var badge: (text: String, color: Color)? = nil
    /// Square, at the poster's width: an album's or a playlist's cover.
    var square = false
    /// Shown until the cover loads, and when there is none.
    var symbol = "film"
    /// Who played it lately (the Music page's Popular on Yingxia rows), in the cover's corner as on Discover.
    var faces: Audience.Summary? = nil
    /// A comic's or a book's own cover, which its source may need asking for, in place of `poster`.
    var comic: MangaComic?
    var book: NovelBook?
    private var width: CGFloat { landscape ? Self.landscapeWidth : Self.width }
    private var height: CGFloat { landscape ? Self.landscapeHeight : square ? Self.width : Self.height }
    @ViewBuilder private var picture: some View {
        if let comic {
            MangaCover(source: comic.sourceKey, url: comic.cover, title: comic.title, author: comic.subtitle)
        } else if let book {
            NovelCover(book: book)
        } else {
            PosterImage(url: poster, headers: headers, symbol: symbol)
        }
    }
    var body: some View {
        VStack(spacing: 5) {
            picture.frame(width: width, height: height)
                .coverOverlay(alignment: .topLeading) {
                    if let badge {
                        Text(badge.text).font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(badge.color, in: Capsule()).padding(12)
                    }
                }
                // Animated: the stack turns through its people, so it lifts with the cover instead of being painted in.
                .coverOverlay(alignment: .bottomLeading, animated: true) {
                    if let faces { MusicListenerFaces(summary: faces, size: 34).padding(12) }
                }
            VStack(spacing: 0) {
                Text(title).font(.system(size: 26))
                Text(detail.isEmpty ? " " : detail).font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1).cardCaption(drop: square ? 0.09 : 0.06)
        }
        .frame(width: width)
    }
}

/// The end of a row: a dim plate as tall as the covers that turns light under focus, as Discover's See All.
struct WatchNowTVSeeAll: View {
    let height: CGFloat
    var destination: Route? = nil
    var action: () -> Void = {}
    /// Hidden to a one-point sliver until the row opens it (`WatchNowTVRow`).
    private var isRevealed = true
    init(height: CGFloat, action: @escaping () -> Void) { self.height = height; self.action = action }
    init(height: CGFloat, route: Route) { self.height = height; self.destination = route }
    func revealing(_ revealed: Bool) -> Self { var copy = self; copy.isRevealed = revealed; return copy }
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        Button { if let destination { openRoute?(destination) } else { action() } } label: {
            VStack(spacing: 12) {
                Text(L10n.text("See All")).font(.system(size: 26, weight: .medium)).multilineTextAlignment(.center)
                Image(systemName: "chevron.right.circle.fill").font(.system(size: 26, weight: .medium))
            }
            .fixedSize()
            .frame(width: isRevealed ? 120 : 1, height: height)
            .clipped()
        }
        .buttonStyle(WatchNowTVPlateStyle())
        // Not 0: the focus engine passes over a fully transparent view, and Left from the first cover then opened the
        // sidebar instead of See All. A one-point sliver this faint is still invisible.
        .opacity(isRevealed ? 1 : 0.02)
        // As tall as a cover with its captions: it opens the row, and a lazy row takes its height from its first item.
        .frame(height: height + DiscoverLayout.captionHeight, alignment: .top)
        .accessibilityHidden(!isRevealed)
        .accessibilityLabel(L10n.text("See All"))
        .accessibilityIdentifier("watchnow.more")
    }
}

/// A card that draws its own plate: dim at rest, light with dark text and lifted under focus.
struct WatchNowTVPlateStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration) }
    private struct Plate: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background(Color(white: focused ? 0.88 : 1, opacity: focused ? 1 : 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .scaleEffect(configuration.isPressed ? 1.04 : focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focused)
        }
    }
}

/// A favorite in the Favorites row: videos and episodes by their cover; channels, songs and drive files on a plate
/// with their logo, artwork or symbol, the same size. Press and hold removes it.
private struct WatchNowTVFavorite: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem

    var body: some View {
        switch item {
        case .video(let video):
            let cover = WatchNowTVCover(title: video.videoName, detail: SourceLabel(video.sourceName).text, poster: video.poster, headers: video.posterHeaders)
            if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
                RouteLink { VideoDetailView(video: listing, client: client) } label: { cover }
                    .cardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            } else {
                Button { store.searchMissingFavoriteSource(video.videoName) } label: { cover }
                    .cardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            }
        case .episode(let episode):
            Button { store.play(episode) } label: {
                WatchNowTVCover(title: episode.video.videoName, detail: episode.episodeName, poster: episode.video.poster, headers: episode.video.posterHeaders)
            }
            .cardButton().contextMenu { FavoriteMenuButton(item: item, name: episode.video.videoName) }
        case .live(let channel):
            plate(title: channel.name, detail: channel.displayGroup, action: { store.watchFavorite(channel) }) {
                ChannelLogo(channel: channel).frame(width: 140, height: 140)
            }
        case .music(let saved):
            let track = store.favorites.liked(saved)
            plate(title: track.displayTitle, detail: track.displayArtistLine, action: { store.music.play(track) }) {
                MusicArtwork(url: track.artwork, size: 170)
            }
        case .cloud(let file):
            let cloud = file.cloudFile
            FavoriteCloudOpener(file: file) {
                plateLabel(title: file.fileName, detail: CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey) {
                    Image(systemName: cloud.symbol).font(.system(size: 72, weight: .medium)).foregroundStyle(cloud.tint)
                }
            }
            .buttonStyle(WatchNowTVPlateStyle())
            .contextMenu { FavoriteMenuButton(item: item, name: name) }
        }
    }

    private var name: String {
        switch item {
        case .live(let channel): channel.name
        case .music(let track): track.title
        case .cloud(let file): file.fileName
        case .video(let video): video.videoName
        case .episode(let episode): episode.video.videoName
        }
    }

    private func plate<Art: View>(title: String, detail: String, action: @escaping () -> Void, @ViewBuilder art: () -> Art) -> some View {
        Button(action: action) { plateLabel(title: title, detail: detail, art: art) }
            .buttonStyle(WatchNowTVPlateStyle())
            .contextMenu { FavoriteMenuButton(item: item, name: name) }
    }

    private func plateLabel<Art: View>(title: String, detail: String, @ViewBuilder art: () -> Art) -> some View {
        VStack(spacing: 14) {
            art().frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 2) {
                Text(title).font(.system(size: 24, weight: .semibold))
                Text(detail.isEmpty ? " " : detail).font(.system(size: 20)).opacity(0.6)
            }
            .lineLimit(1).padding(.horizontal, 12)
        }
        .padding(.vertical, 22)
        .frame(width: WatchNowTVCover.width, height: WatchNowTVCover.height)
    }
}

/// A row of a source's category on Watch Now: its first page. Rows come and go as the page scrolls (it is lazy), so
/// what they loaded is kept in `WatchNowRows`: scrolling back shows it at once instead of loading it again.
struct WatchNowTVCategoryRail: View {
    @Environment(Store.self) private var store
    let title: String
    let category: TVCore.Category
    let client: CatalogClient
    let seeAll: Route
    /// Said under the title when the category is empty; without it the row goes.
    var emptyMessage: String? = nil
    private var isIndex: Bool { (client.site.raw["indexs"]?.int ?? 0) == 1 }
    private var key: String { WatchNowRows.key(category: category, client: client, profile: store.profile.id) }

    var body: some View {
        let row = store.watchNowLayout.categoryRows.rows[key]
        Group {
            if let row, row.videos.isEmpty, let emptyMessage {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowTVHeading(title: title)
                    Text(emptyMessage).font(.system(size: 24)).foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, DiscoverLayout.gutter)
                }
            } else if let row, row.videos.isEmpty {
                // An empty or failing category leaves no row behind.
                Color.clear.frame(height: 0)
            } else {
                let landscape = client.site.watchNowLandscapeCovers(firstVideoID: row?.videos.first?.id)
                WatchNowTVRail(title: title, seeAll: row == nil ? nil : WatchNowTVSeeAll(height: landscape ? WatchNowTVCover.landscapeHeight : WatchNowTVCover.height, route: seeAll)) {
                    if let row {
                        ForEach(row.videos.prefix(20)) { video in
                            let cover = WatchNowTVCover(title: video.displayName, detail: video.displayRemarks, poster: video.poster, headers: video.posterHeaders, landscape: landscape)
                            if isIndex && video.namesTitle {
                                Button { store.searchVideos(video.name) } label: { cover }.cardButton()
                            } else {
                                RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.cardButton()
                            }
                        }
                    } else {
                        // As tall as the covers and captions that replace them, so nothing below moves when they come.
                        ForEach(0..<6, id: \.self) { _ in
                            SkeletonBlock(cornerRadius: 12).frame(width: WatchNowTVCover.width, height: WatchNowTVCover.height)
                                .frame(height: WatchNowTVCover.height + DiscoverLayout.captionHeight, alignment: .top)
                        }
                    }
                }
            }
        }
        .task(id: store.profile.id + key) { store.watchNowLayout.categoryRows.load(category: category, client: client) }
    }
}

#endif

/// The hero's selection and artwork, read only by the hero and the backdrop: scrolling and paging must not evaluate the
/// rows again.
@MainActor @Observable final class WatchNowHeroState {
    var selected: String?
    var scrollY: CGFloat = 0
    /// The phone hero's fractional page while a swipe moves it, and whether one is moving it: the backdrop mixes
    /// the two covers by this, as Discover's does, instead of flipping with the selection (#7840).
    var pageProgress: CGFloat = 0
    var dragging = false
    var paints: [String: DiscoverPaint] = [:]
    /// Whether each title's picture was chosen for a wide hero.
    @ObservationIgnored private var shapes: [String: Bool] = [:]
    var details: [String: TMDBMatch.Details] = [:]
    /// Cloud Files titles with the cover found for them (`illustrated`).
    var covers: [String: PlaybackHistoryContext] = [:]
    var paint: DiscoverPaint? { selected.flatMap { paints[$0] } }
    /// Titles whose cover could not be loaded.
    var failed: Set<String> = []
    var coverFailed: Bool { paint == nil && selected.map(failed.contains) == true }

    /// Artwork for each title, two at a time, the shown one first: on Apple TV and the Mac the TMDB backdrop, else its own
    /// poster; on iPhone the TMDB cover, else its own. TMDB's details come from the title's page, else from a lookup of
    /// the hero's own (`heroDetails`). `wide`: the hero is wider than tall, as an iPad's is; it takes the backdrop too.
    /// `history`: where a drive's title finds the same show's cover from another source.
    func load(_ entries: [PlaybackHistoryEntry], wide: Bool = true, history: [PlaybackHistoryEntry] = []) async {
        if selected == nil || !entries.contains(where: { $0.id == selected }) { selected = entries.first?.id }
        // Turned wide or upright: each title's other picture replaces the one shown, which stays until then.
        let missing = entries.filter { paints[$0.id] == nil || shapes[$0.id] != wide }
        await withTaskGroup(of: (String, TMDBMatch.Details?, PlaybackHistoryContext, DiscoverPaint?).self) { group in
            var remaining = missing.makeIterator()
            func enqueue(_ entry: PlaybackHistoryEntry) {
                let coverLine = PlaybackHistory.coverLine(for: entry.context, in: history)
                group.addTask {
                    let details = await Self.heroDetails(entry.context)
                    let context = details == nil ? await Self.illustrated(entry.context, coverLine: coverLine) : entry.context
                    #if os(tvOS)
                    let paint: DiscoverPaint? = if let backdrop = details?.backdrop {
                        await DiscoverPainter.shared.paint(backdrop)
                    } else if let poster = context.poster {
                        await DiscoverPainter.shared.paint(poster, headers: context.posterHeaders ?? [:], soft: true)
                    } else { nil }
                    #elseif os(macOS)
                    // The Mac's Watch Now hero is wide like Apple TV's: TMDB's landscape backdrop when there is one, so
                    // the carousel shows the whole picture (#6795); else the title's own cover (`wideCover`).
                    let paint: DiscoverPaint? = if let backdrop = details?.backdrop {
                        await DiscoverPainter.shared.paint(backdrop)
                    } else {
                        await Self.wideCover(details: details, context: context)
                    }
                    #else
                    // The phone's hero is portrait: a cover fills it, sharp at the top, as Discover's. A source's own
                    // landscape thumbnail is far shorter there than a poster: only its lowest third blurs and fades.
                    // An iPad's hero is wide, as the Mac's.
                    let paint: DiscoverPaint? = if wide, let backdrop = details?.backdrop {
                        await DiscoverPainter.shared.paint(backdrop)
                    } else if wide {
                        await Self.wideCover(details: details, context: context)
                    } else if let poster = details?.heroPoster ?? details?.poster {
                        await DiscoverPainter.shared.paint(poster)
                    } else if let poster = context.poster {
                        await DiscoverPainter.shared.paint(poster, headers: context.posterHeaders ?? [:], shortFootWhenWide: Self.portraitHero)
                    } else { nil }
                    #endif
                    return (entry.id, details, context, paint)
                }
            }
            for _ in 0..<2 { if let entry = remaining.next() { enqueue(entry) } }
            for await (id, details, context, paint) in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let details { self.details[id] = details }
                if details == nil, context.sourceKey == CloudFiles.sourceKey, context.poster != nil { covers[id] = context }
                if let paint { paints[id] = paint; shapes[id] = wide } else { failed.insert(id) }
                if let entry = remaining.next() { enqueue(entry) }
            }
        }
    }

    #if !os(tvOS)
    /// The Mac's or an iPad's wide hero without a TMDB backdrop: the title's own cover when it is landscape (a Bilibili video's, a source's
    /// thumbnail, what Continue Watching shows), else TMDB's poster, else the own cover whatever its shape, all sharp
    /// as before #6799. The soft poster that change used blurred a landscape cover into a bare gradient.
    private nonisolated static func wideCover(details: TMDBMatch.Details?, context: PlaybackHistoryContext) async -> DiscoverPaint? {
        let own: DiscoverPaint? = if let poster = context.poster {
            await DiscoverPainter.shared.paint(poster, headers: context.posterHeaders ?? [:])
        } else { nil }
        if let own, own.image.width > own.image.height { return own }
        if let poster = details?.heroPoster ?? details?.poster, let paint = await DiscoverPainter.shared.paint(poster) { return paint }
        return own
    }
    #endif

    #if os(iOS)
    private nonisolated static let portraitHero = true
    #else
    private nonisolated static let portraitHero = false
    #endif

    /// A Cloud Files title with a cover, which its folder has none of: the work its name finds, as its card shows, else
    /// the same show's from another source (#11908).
    private nonisolated static func illustrated(_ context: PlaybackHistoryContext, coverLine: PlaybackHistoryContext?) async -> PlaybackHistoryContext {
        guard context.sourceKey == CloudFiles.sourceKey, context.poster == nil else { return context }
        var context = context
        let name = MediaName(context.videoName, isFile: false)
        if name.isTitle, let poster = await CloudPosters.shared.work(for: name)?.poster {
            context.poster = poster
        } else if let coverLine {
            context.poster = coverLine.poster; context.posterHeaders = coverLine.posterHeaders
        }
        return context
    }

    /// The hero's details: what the title's page found, else a lookup of its own, as Downloads does, so a title whose page
    /// was never opened gets TMDB's art as Discover shows it, not its source's small cover blown up. At most the hero's
    /// five titles; the answer is kept apart from the page's (which wins once there is one), and one that found nothing
    /// isn't asked again until it expires.
    nonisolated static func heroDetails(_ context: PlaybackHistoryContext) async -> TMDBMatch.Details? {
        if let known = await knownDetails(context) { return known }
        guard TMDBMatch.enabled, !TMDBMatch.skipsSource(key: context.sourceKey, api: "") else { return nil }
        let store = TMDBMatchStore.shared
        let key = TMDBMatchStore.key(source: context.sourceKey, video: context.videoID)
        // The viewer said it isn't on TMDB, or the page asked lately and TMDB has no single match: neither would this.
        if await store.choice(for: key) != nil { return nil }
        if await store.answer(for: key) != nil { return nil }
        let own = TMDBMatchStore.watchNowKey(for: key)
        if let kept = await store.kept(for: own), kept.status == .matched { return kept.details }
        if await store.answer(for: own) != nil { return nil }
        var request = TMDBMatch.Request(video: Video(id: context.videoID, name: context.videoName),
                                        source: TMDBMatch.SourceRef(key: context.sourceKey, name: context.sourceName))
        request.year = context.year
        guard !TMDBMatch.labeledNotOnTMDB(request) else { return nil }
        do {
            let answer = try await TMDBMatch.lookup(request) { _ in }
            await store.save(answer, for: own)
            return answer.status == .matched ? answer.details : nil
        } catch {
            if !Task.isCancelled { Diagnostics.shared.record(.warning, "tmdb", "watch now lookup failed: \(error.localizedDescription)") }
            return nil
        }
    }

    /// The work the viewer chose, or a kept match from the title page, then the hero's own match (#8995).
    /// Display only, so matched details remain usable however old they are (#5456); a history card may reuse
    /// the hero's backdrop but must not trigger a new matching request itself.
    nonisolated static func knownDetails(_ context: PlaybackHistoryContext) async -> TMDBMatch.Details? {
        guard TMDBMatch.enabled else { return nil }
        let key = TMDBMatchStore.key(source: context.sourceKey, video: context.videoID)
        let known = await TMDBMatchStore.shared.watchNowMatch(
            for: key, allowsHeroFallback: !TMDBMatch.skipsSource(key: context.sourceKey, api: ""))
        switch known.choice {
        case .some(.none): return nil
        case .some(.work(let type, let id, let season)): return try? await TMDBMatch.details(type, id: id, season: season)
        case nil: return known.details
        }
    }
}

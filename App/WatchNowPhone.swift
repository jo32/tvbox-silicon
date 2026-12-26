import SwiftUI
import TVCore

#if !os(tvOS)
/// Watch Now on iPhone and the Mac, laid out as Discover is there: what you were watching last fills the top of the screen over its
/// own cover, which tints the page, and every section below is a row of covers under a heading that opens all of it.
struct WatchNowPhonePage: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var systemScheme
    @StoredSetting(HeroTintPreference.key) private var usesPosterTint = HeroTintPreference.standard
    @Environment(\.openRoute) private var openRoute
    private var openSection = SectionOpener()
    let config: Subscription
    let sections: Set<HomeSection>
    @State private var hero = WatchNowHeroState()
    /// Scrolled past the hero: the bar is over the app's own background again.
    @State private var pastHero = false
    /// The bar's Clear history asking, as on the history page itself (#3520).
    @State private var confirmsDelete = false

    /// The newest titles Continue Watching lists, for the hero (#7932).
    private var upNext: [PlaybackHistoryEntry] {
        guard sections.contains(.upNext) else { return [] }
        return WatchNowQueue.upNext(store.visibleHistory)
    }

    /// What restarts the hero's covers: its titles, or the hero turning wide or upright.
    private struct HeroCovers: Equatable {
        let ids: [PlaybackHistoryEntry.ID]
        let wide: Bool
    }

    var body: some View {
        let entries = upNext
        GeometryReader { proxy in
            let heroHeight = DiscoverLayout.heroHeight(proxy.size.width)
            let words = DiscoverLayout.heroWords(proxy.size), leads = DiscoverLayout.heroLeads(proxy.size)
            ZStack(alignment: .top) {
                WatchNowPhoneBackdrop(state: hero, entries: entries, width: proxy.size.width, height: heroHeight, leads: leads, usesPosterTint: usesPosterTint)
                ScrollViewReader { scroller in
                ScrollView {
                    // As Discover: the hero stays out of the lazy stack, or its pager was built again each time it
                    // scrolled back into view.
                    VStack(alignment: .leading, spacing: 30) {
                        if !entries.isEmpty {
                            WatchNowPhoneHero(entries: entries, state: hero, width: proxy.size.width, height: words, leads: leads, usesPosterTint: usesPosterTint)
                        }
                        LazyVStack(alignment: .leading, spacing: 30) {
                            // The song left paused when the mini player was closed (#8488): a small strip
                            // here, so it can be found and resumed without hunting through Music.
                            if store.music.track == nil, let point = store.music.library.resumePoint,
                               let track = point.queue.current {
                                HStack(spacing: 12) {
                                    MusicArtwork(url: track.artwork, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.text("Continue Playing")).font(.caption.weight(.semibold)).foregroundStyle(Brand.accent)
                                        Text(track.displayTitle).font(.headline).lineLimit(1)
                                        Text(track.displayArtistLine).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Button { store.music.resume() } label: {
                                        Image(systemName: "play.fill").font(.title3)
                                            .frame(width: 44, height: 44).glassSurface(.regular, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L10n.text("Continue Playing"))
                                    .accessibilityIdentifier("home.continuePlaying.play")
                                }
                                .padding(12)
                                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .padding(.horizontal, DiscoverLayout.gutter)
                                .contentShape(Rectangle())
                                .onTapGesture { store.section = .music }
                                .accessibilityIdentifier("home.continuePlaying")
                            }
                            // A holiday's greeting and picks lead the rows while it lasts.
                            FestivalShelf()
                            rows { id in withAnimation(.smooth) { scroller.scrollTo(id, anchor: .top) } }
                        }
                    }
                    .padding(.top, entries.isEmpty ? 8 : 0)
                    .padding(.bottom, 28)
                    // As Discover: the whole page is on the cover colour, so its rows take the light or dark ink too.
                    .modifier(WatchNowPhoneTheme(state: hero, on: !entries.isEmpty && usesPosterTint))
                    // As Discover (#3412): the geometry reader only on iOS 17 and macOS 14. On later systems it changed on
                    // every frame of a scroll and evaluated the whole page again each time.
                    .modifier(DiscoverScrollReader(space: "watchNowScroll"))
                }
                }
                .coordinateSpace(name: "watchNowScroll")
                .modifier(DiscoverScrollObserver { value in
                    // Past the hero's foot the backdrop has faded out: the offset stops there, as on Discover, so
                    // scrolling the rows no longer draws the backdrop again on every frame.
                    let y = min(value, heroHeight)
                    if hero.scrollY != y { hero.scrollY = y }
                    // Only crossing the hero's foot changes the bar, so scrolling doesn't evaluate the page again.
                    let past = value > words - 140
                    if pastHero != past { pastHero = past }
                })
                .scrollIndicators(.hidden)
            }
            #if os(macOS)
            // As Discover: the hero from the window's top edge, not from below the toolbar.
            .ignoresSafeArea(edges: entries.isEmpty ? [] : .top)
            #endif
            .task(id: HeroCovers(ids: entries.map(\.id), wide: proxy.size.width > heroHeight)) { await hero.load(entries, wide: proxy.size.width > heroHeight) }
        }
        .festivalCelebration()
        #if os(macOS)
        // As Discover: no title, and no toolbar band without a hero either.
        .navigationTitle("")
        #else
        // Over the hero the page has no title, as Discover; without one it keeps its name.
        .navigationTitle(entries.isEmpty ? L10n.text("Watch Now") : "")
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(entries.isEmpty ? .automatic : .hidden, for: .navigationBar)
        .opaqueTabBar()
        .barsColorScheme(entries.isEmpty || !usesPosterTint ? nil : hero.paint?.isDark == false ? .light : .dark)
        #endif
        .toolbar {
            // Quick search from Watch Now (#2830): the capsule's magnifier opens Global Search, whose
            // results already stream in source by source with progress while the rest keep searching.
            ToolbarItem(placement: .primaryAction) {
                Button { store.openSearch(from: .home) } label: { MenuIcon.toolbarImage("magnifyingglass").foregroundStyle(.primary) }
                    .help(L10n.text("Search"))
                    .accessibilityLabel(L10n.text("Search"))
                    .accessibilityIdentifier("home.search")
            }
            ToolbarItem(placement: .primaryAction) {
                WatchNowFollowingLink()
            }
            // One More button for the page's own actions. Edit Watch Now also lives at the foot of the page; up here it
            // is found without scrolling to the end (#3663, #7378, #7877). Under it, once there is history, the history
            // page's Clear history, where the titles actually are: the same ask (#3520).
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    // Through `openRoute`: a link inside a toolbar's menu has no stack to push onto.
                    Button(L10n.text("Edit Watch Now"), menuIcon: "slider.horizontal.3") {
                        openRoute?(Route(page: WatchNowEditor.self) { AnyView(WatchNowEditor()) })
                    }
                    .accessibilityIdentifier("home.editToolbar")
                    if !store.visibleHistory.isEmpty {
                        Divider()
                        Button(L10n.text("Clear history"), menuIcon: "trash", role: .destructive) { confirmsDelete = true }
                            .accessibilityIdentifier("home.clearHistory")
                    }
                } label: {
                    Label(L10n.text("More"), systemImage: "ellipsis")
                }
                .historyDeleteConfirmation(isPresented: $confirmsDelete, perform: clearHistory)
                .accessibilityIdentifier("home.more")
            }
        }
        .ignoresSafeArea(edges: entries.isEmpty ? [] : .top)
        #if os(macOS)
        .heroUnderToolbar(!entries.isEmpty && !pastHero, scheme: usesPosterTint ? hero.paint.map { $0.isDark ? .dark : .light } : systemScheme)
        #endif
    }

    /// The same removal as the history page's Clear history: every title the viewer can see, with its cached content.
    private func clearHistory() {
        store.removeHistory(Set(store.visibleHistory.map(\.id)))
    }

    @ViewBuilder private func rows(jump: @escaping (String) -> Void) -> some View {
        // In the viewer's order, with the sources they added (#3808).
        ForEach(store.watchNowRows(config, shown: sections)) { row in
            switch row {
            case .section(let section): sectionRow(section, jump: jump)
            case .source(let site): WatchNowPhoneSourceRail(site: site, config: config)
            case .custom(let site, let custom): WatchNowCustomRow(site: site, custom: custom, config: config)
            }
        }
        WatchNowEditButton().padding(.top, 24)
    }

    /// A row's long press: the other lists of the page, in their order (#2967).
    @ViewBuilder private func jumpMenu(in section: HomeSection, jump: @escaping (String) -> Void) -> some View {
        let others = store.watchNowRows(config, shown: sections).compactMap { row -> HomeSection? in
            if case .section(let s) = row, s != section, s != .upNext { return s }
            return nil
        }
        if !others.isEmpty {
            Divider()
            Text(L10n.text("Jump to"))
            ForEach(others) { target in
                Button(target.title) { jump(target.id) }
            }
        }
    }

    @ViewBuilder private func sectionRow(_ section: HomeSection, jump: @escaping (String) -> Void) -> some View {
        switch section {
        case .upNext: EmptyView()
        case .continueWatching:
            // No hero exclusion here (#3439, #3417, #3401, #3332, #3300): the compromise from #3186
            // excluded only the hero's first entry, so hero pages 2-5 repeated in the shelf while page 1
            // was hidden — users kept reporting the shelf as missing one entry / unordered. This reverses
            // part of the #2618 dedup intent (merged #2926); the dedup hides exactly one entry and users
            // keep reporting it as a bug, so let jo32 decide whether the trade-off is worth it.
            let history = store.continueWatching
            if !history.isEmpty {
                WatchNowPhoneShelf(title: L10n.text("Continue Watching"), action: { openSection(.history) }) {
                    ForEach(history.prefix(12)) {
                        HistoryCard(entry: $0, posterAspectRatio: HistoryMetrics.landscapeShape, cardWidth: HistoryMetrics.landscapeCard)
                    }
                }
                .accessibilityIdentifier("home.continueWatching")
                .contextMenu { jumpMenu(in: section, jump: jump) }
            }
        case .pinnedSources:
            let pinned = store.orderedSites(config).filter { store.pinnedSources.contains($0, origin: config.origin) }
            if !pinned.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowPhoneHeading(title: L10n.text("Pinned Sources"), action: { openSection(.sites) })
                        // The cards below have their own pin menu (#5899); put the section jump on the
                        // heading instead, so a long press on a card shows only that card's menu.
                        .contextMenu { jumpMenu(in: section, jump: jump) }
                    LazyVGrid(columns: Layout.cardColumns, spacing: Layout.cardSpacing) {
                        ForEach(pinned) { site in
                            RouteLink { SiteView(site: site, origin: config.origin, jarURL: config.spiderURL) } label: { SiteCard(site: site, marksPinned: false) }
                                .tileButton().contextMenu { PinSourceButton(site: site, origin: config.origin) }
                                .accessibilityIdentifier("home.pinned." + site.key)
                        }
                    }
                    .padding(.horizontal, DiscoverLayout.gutter)
                }
                .accessibilityIdentifier("home.pinnedSources")
            }
        case .recommendations: RecommendationsView(config: config, rails: true)
            .contextMenu { jumpMenu(in: section, jump: jump) }
        case .favorites:
            if !store.homeFavorites.isEmpty {
                WatchNowPhoneShelf(title: store.homeFavoritesTitle, action: { openSection(.favorites) }) {
                    ForEach(Array(store.homeFavorites.prefix(20))) { WatchNowPhoneFavorite(item: $0) }
                }
                .contextMenu { jumpMenu(in: section, jump: jump) }
            }
        case .mangaFavorites:
            let comics = MangaStore.shared.favorites
            if !comics.isEmpty {
                WatchNowPhoneShelf(title: HomeSection.mangaFavorites.title, action: { openSection(.manga) }) {
                    ForEach(Array(comics.prefix(20))) { favorite in
                        RouteLink { MangaDetailView(comic: favorite.comic) } label: {
                            WatchNowPhoneCover(title: favorite.comic.title, detail: favorite.comic.subtitle, poster: nil, comic: favorite.comic)
                        }
                        .tmdbCardButton()
                    }
                }
                .contextMenu { jumpMenu(in: section, jump: jump) }
            }
        case .novelFavorites:
            let novels = NovelLibrary.shown(NovelStore.shared.shelf)
            if !novels.isEmpty {
                WatchNowPhoneShelf(title: HomeSection.novelFavorites.title, action: { openSection(.novels) }) {
                    ForEach(Array(novels.prefix(20))) { entry in
                        RouteLink { NovelDetailView(book: entry.book) } label: {
                            WatchNowPhoneCover(title: entry.book.name, detail: entry.book.author, poster: nil, book: entry.book)
                        }
                        .tmdbCardButton()
                    }
                }
                .contextMenu { jumpMenu(in: section, jump: jump) }
            }
        case .liveTV:
            if !store.liveSources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowPhoneHeading(title: L10n.text("Live TV"), action: { openSection(.live) })
                    // Every platform, then one row of playlists. Grouped (#3089): a playlist-only subscription's card
                    // shows the subscription's own name, as the Live tab does, instead of the playlist's generic one.
                    LiveSourceGrid(sources: store.liveSources.filter(\.isBuiltIn) + store.liveSources.filter { !$0.isBuiltIn }.prefix(3), titled: false, grouped: true)
                        .padding(.horizontal, DiscoverLayout.gutter)
                }
                .id("live")
                .contextMenu { jumpMenu(in: section, jump: jump) }
            }
        }
    }
}

/// Dark text over a light cover and light text over a dark one, across the page, which is all on the cover's colour.
/// Off without a hero: the page is on the app's own background then.
private struct WatchNowPhoneTheme: ViewModifier {
    let state: WatchNowHeroState
    var on = true
    @ViewBuilder func body(content: Content) -> some View {
        if on {
            content.foregroundStyle(state.paint?.isDark == false ? Color.black : Color.white)
                .environment(\.colorScheme, state.paint?.isDark == false ? .light : .dark)
        } else {
            content
        }
    }
}

/// Discover's backdrop (`DiscoverBackdrop`): the shown title's cover behind the hero, and its colour across the whole page,
/// the rows under it too, changing with the title. It moves up with the page and stretches when pulled down.
private struct WatchNowPhoneBackdrop: View {
    let state: WatchNowHeroState
    let entries: [PlaybackHistoryEntry]
    let width: CGFloat
    let height: CGFloat
    let leads: Bool
    let usesPosterTint: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            if state.selected == nil {
                Backdrop()
            } else if state.dragging, entries.count > 1 {
                // Mid-swipe the two covers mix by the finger's progress, as Discover's hero does (#6577): flipping
                // with the selection ran a timed crossfade over the page background while the page was still
                // half-swiped, the colour out of step with the cover and white showing through (#7840).
                let position = min(max(state.pageProgress, 0), CGFloat(entries.count - 1))
                let first = Int(position.rounded(.down))
                let next = min(first + 1, entries.count - 1)
                let mix = position - CGFloat(first)
                ZStack(alignment: .top) {
                    DiscoverBackdrop(paint: state.paints[entries[first].id] ?? state.paint, width: width, heroHeight: height,
                                     scrollY: state.scrollY, trailer: nil, playsTrailer: false, usesPosterTint: usesPosterTint, fitsWidth: height > width, shadesLeading: leads)
                    // Faded as one picture, as on Discover: layer-by-layer opacity let the next colour through
                    // the cover's foot and the page under it, a seam while swiping.
                    DiscoverBackdrop(paint: state.paints[entries[next].id] ?? state.paint, width: width, heroHeight: height,
                                     scrollY: state.scrollY, trailer: nil, playsTrailer: false, usesPosterTint: usesPosterTint, fitsWidth: height > width, shadesLeading: leads)
                        .compositingGroup().opacity(mix)
                }
            } else {
                // Extends under the bars itself (`discoverFullBleed`), as on Discover.
                DiscoverBackdrop(paint: state.paint, width: width, heroHeight: height, scrollY: state.scrollY,
                                 trailer: nil, playsTrailer: false, usesPosterTint: usesPosterTint, heroCover: true, coverFailed: state.coverFailed,
                                 // The portrait hero (a phone held upright) shows the whole cover; the wide one (sideways, the Mac) as before.
                                 fitsWidth: height > width, shadesLeading: leads)
                    // Faded as one picture here too: a tap on a dot let the colour through the cover's foot, a hard edge
                    // across the page until the fade ended (#8771).
                    .compositingGroup()
                    .id(state.selected).transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: state.selected)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: state.paint == nil)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Feeds the hero pager's fractional page and whether a swipe is moving it to the backdrop's blend (#7840), on
/// systems with scroll geometry and phase. Before them the backdrop keeps its selection crossfade. There too, a pull on
/// past the last page goes on to the first (`HeroLoop`), once the pages are back in place.
private struct WatchNowHeroScrollFeed: ViewModifier {
    let width: CGFloat
    let state: WatchNowHeroState
    let goRound: () -> Void
    @State private var dragStart = 0.0
    @State private var goesRound = false
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    width > 0 ? (geometry.contentOffset.x + geometry.contentInsets.leading) / width : 0
                } action: { _, value in state.pageProgress = value }
                .onScrollPhaseChange { old, phase, context in
                    state.dragging = phase == .interacting || phase == .decelerating
                    let offset = Double(context.geometry.contentOffset.x + context.geometry.contentInsets.leading)
                    if phase == .interacting {
                        dragStart = offset; goesRound = false
                    } else if old == .interacting {
                        goesRound = HeroLoop.goesRound(from: dragStart, released: offset,
                                                       end: Double(context.geometry.contentSize.width - width))
                    }
                    if phase == .idle, goesRound { goesRound = false; goRound() }
                }
        } else {
            content
        }
    }
}

/// Up Next: a page for each of the newest titles not finished yet, with its logo or name, where you are in it and
/// Resume. A swipe moves between them, as Discover's hero.
private struct WatchNowPhoneHero: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @Environment(\.openHistoryDetails) private var openDetails
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var cover = CoverZoom()
    /// The loop back to the first page is landing: the pager's own reports are not a swipe (#9995).
    @State private var wrapping = false
    #else
    @State private var hovering = false
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(HistoryFileDetails.key) private var showsFileDetails = false
    @StoredSetting(WatchNowHeroTitle.key) private var titleStyle = WatchNowHeroTitle.logo
    let entries: [PlaybackHistoryEntry]
    let state: WatchNowHeroState
    let width: CGFloat
    let height: CGFloat
    /// The words at the lower leading corner, as Discover's hero (`DiscoverLayout.heroLeads`).
    let leads: Bool
    let usesPosterTint: Bool

    private var selectedID: String? { state.selected ?? entries.first?.id }

    var body: some View {
        ZStack(alignment: .bottom) {
            #if os(macOS)
            // One title at a time, as Discover on the Mac: in the split view's detail a horizontal scroll view takes
            // the sidebar's width as a content inset. The arrows and the dots move between titles.
            let index = entries.firstIndex { $0.id == selectedID } ?? 0
            page(entries[index]).frame(width: width, height: height)
                .id(entries[index].id).transition(.opacity)
                .overlay {
                    if entries.count > 1 {
                        HStack {
                            arrow("chevron.left", label: L10n.text("Previous"), to: index - 1)
                            Spacer()
                            arrow("chevron.right", label: L10n.text("Next"), to: index + 1)
                        }
                        .padding(.horizontal, 20).padding(.bottom, leads ? HeroLeadingLogo.clearance : 0)
                        .frame(maxHeight: .infinity, alignment: leads ? .bottom : .center)
                        .opacity(hovering ? 1 : 0).animation(.easeOut(duration: 0.2), value: hovering)
                    }
                }
                .onHover { hovering = $0 }
            #else
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(entries) { entry in
                        page(entry).frame(width: width, height: height).id(entry.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: Binding(get: { selectedID }, set: { id in
                // While the loop back to the first page lands, the pager reporting a page on the way
                // must not flip the selection back and fight the jump (#9995).
                if wrapping {
                    if id == state.selected { wrapping = false }
                    return
                }
                guard let id, id != state.selected else { return }
                // Mid-swipe the backdrop follows the finger (`pageProgress`), so the selection flipping needs no
                // timed crossfade of its own (#7840).
                if state.dragging { state.selected = id }
                else { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { state.selected = id } }
            }))
            .scrollIndicators(.hidden)
            .modifier(WatchNowHeroScrollFeed(width: width, state: state) {
                guard let first = entries.first, state.selected != first.id else { return }
                // No timed animation on the selection here: with one, the pager scrolls back through
                // every page to reach the first, the backdrop and title out of step on the way, and
                // the next swipe judders (#9995). Without it the pages jump straight there, and the
                // backdrop still crossfades on its own `.animation(value: state.selected)`.
                wrapping = true
                state.selected = first.id
            })
            // The pager may never report the first page back (it is already the selection), so the
            // guard in the setter cannot be the only way out: the next swipe ends the landing.
            .onChange(of: state.dragging) { _, dragging in if dragging { wrapping = false } }
            // The whole banner, as Discover's: its picture is the page's backdrop.
            .zoomCover(cornerRadius: 0).environment(\.coverZoom, cover)
            #endif
            if entries.count > 1 { dots.padding(.bottom, 8) }
        }
        .frame(height: height)
        .accessibilityIdentifier("home.upNext")
    }

    private func page(_ entry: PlaybackHistoryEntry) -> some View {
        let details = state.details[entry.id]
        let dark = usesPosterTint ? (state.paints[entry.id]?.isDark ?? true) : (scheme == .dark)
        return VStack(alignment: leads ? .leading : .center, spacing: 0) {
            Spacer(minLength: 0)
            Group {
                let logo = titleStyle.preferredLogo(details?.logo)
                if leads {
                    HeroLeadingLogo(name: entry.context.displayVideoName, logo: logo).id(logo)
                } else if let logo {
                    TMDBArtwork(url: logo, maxPixels: 1000, fill: false).accessibilityLabel(entry.context.displayVideoName)
                } else {
                    Text(entry.context.displayVideoName).font(.system(size: 34, weight: .bold))
                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                }
            }
            .frame(width: leads ? nil : width * 0.8, height: leads ? nil : 120, alignment: .bottom)
            .accessibilityAddTraits(.isHeader)
            Text([EpisodeLabels.historyLabel(entry.context.episodeName, showsDetails: showsFileDetails), SourceLabel(entry.context.sourceName).text].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 14)).lineLimit(1).padding(.top, 14)
            // The detail page's Continue button, in Liquid Glass as it sits on the cover: tinted white over a dark cover,
            // black over a light one (a flat plate before OS 26).
            Button { resume(entry) } label: {
                // How far in, as a ring where the play glyph stood: the bar and the time that stood over the button had a
                // row of their own. The button is white over a dark cover and black over a light one, so the ring is the
                // reverse.
                HStack(spacing: 8) {
                    if store.resumingHistoryID == entry.id {
                        Image(systemName: "hourglass")
                    } else if entry.duration > 0 {
                        let ink = dark ? Color.black : Color.white
                        Circle().stroke(ink.opacity(0.25), lineWidth: 3)
                            .overlay {
                                Circle().trim(from: 0, to: min(1, max(0.03, entry.progress)))
                                    .stroke(ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(L10n.text("Resume"))
                }
                .font(.headline).lineLimit(1).fixedSize().padding(.horizontal, 8)
            }
            .controlButton(prominent: true).tint(Brand.accent).appControlSize(.large)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.glassControls, true)
            .padding(.top, 18)
            .accessibilityValue(entry.duration > 0 ? HistoryFormat.status(entry) : "")
            .accessibilityIdentifier("home.upNext.resume")
        }
        .frame(maxWidth: leads ? 420 : nil, alignment: .leading)
        .padding(.horizontal, leads ? DiscoverLayout.gutter : 24)
        .padding(.bottom, entries.count > 1 ? 44 : 30)
        .frame(width: width, height: height, alignment: leads ? .bottomLeading : .center)
        .contentShape(Rectangle())
        // The cover itself opens the title too, as Discover's hero does.
        .onTapGesture { resume(entry) }
        // As a Continue Watching card's menu, long-press can show the page without resuming or remove the title.
        .contextMenu {
            if let openDetails, let route = store.historyDetailsRoute(entry) {
                Button(L10n.text("Show Details"), menuIcon: "info.circle") { openDetails(route) }
            }
            Button(L10n.text("Remove from history"), menuIcon: "trash", role: .destructive) {
                store.removeHistory([entry.id])
            }
        }
    }

    /// On an iPhone the title's watch page opens and resumes it at the top, as a Continue Watching card does.
    private func resume(_ entry: PlaybackHistoryEntry) {
        #if os(macOS)
        store.resume(entry)
        #else
        if WatchPage.applies(horizontalSizeClass, verticalSizeClass), let openRoute, let client = store.historyClient(entry),
           !store.resumesInMusicPlayer(entry, client: client) {
            let video = entry.listVideo
            openRoute(Route(cover: cover) { AnyView(VideoDetailView(video: video, client: client, resume: entry)) })
        } else {
            store.resume(entry)
        }
        #endif
    }

    #if os(macOS)
    private func arrow(_ symbol: String, label: String, to index: Int) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { state.selected = entries[(index + entries.count) % entries.count].id }
        } label: {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44).glassSurface(.regular, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
    #endif

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(entries) { entry in
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { state.selected = entry.id }
                } label: {
                    Circle().fill(.primary.opacity(entry.id == selectedID ? 1 : 0.3))
                        .frame(width: 7, height: 7).frame(width: 18, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.context.videoName)
                .accessibilityAddTraits(entry.id == selectedID ? [.isSelected] : [])
            }
        }
    }
}

/// A section's name, as Discover's on iPhone: the whole line opens all of it.
struct WatchNowPhoneHeading: View {
    @Environment(\.openRoute) private var openRoute
    let title: String
    var route: Route? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        Button {
            if let route { openRoute?(route) } else { action?() }
        } label: {
            HStack {
                Text(title).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                Spacer()
                if route != nil || action != nil {
                    Image(systemName: "chevron.forward").font(.system(size: 14, weight: .semibold))
                }
            }
            .frame(height: DiscoverLayout.headingHeight, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(route == nil && action == nil)
        .padding(.horizontal, DiscoverLayout.gutter)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A section as a row of covers under its name.
struct WatchNowPhoneShelf<Content: View>: View {
    let title: String
    var route: Route? = nil
    var action: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WatchNowPhoneHeading(title: title, route: route, action: action)
            WatchNowPhoneRow(content: content)
        }
    }
}

struct WatchNowPhoneRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        DiscoverRail {
            LazyHStack(alignment: .top, spacing: DiscoverLayout.spacing) { content() }
                .padding(.horizontal, DiscoverLayout.gutter)
        }
    }
}

/// A title as Discover shows one on iPhone: the cover over two lines of caption.
struct WatchNowPhoneCover: View {
    static let width = DiscoverLayout.posterWidth
    let title: String
    let detail: String
    let poster: URL?
    var headers: [String: String] = [:]
    /// A source whose covers are wider than tall (`Site.landscapeCovers`): Discover's 16:9 card.
    var landscape = false
    /// A comic's or a book's own cover, which its source may need asking for, in place of `poster`.
    var comic: MangaComic?
    var book: NovelBook?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.aspectRatio(landscape ? 16.0 / 9 : 2.0 / 3, contentMode: .fit)
                .overlay {
                    if let comic {
                        MangaCover(source: comic.sourceKey, url: comic.cover)
                    } else if let book {
                        NovelCover(book: book)
                    } else {
                        PosterImage(url: poster, headers: headers)
                    }
                }
                .posterClip(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .zoomCover(cornerRadius: 12)
            WatchNowPhoneCaption(title: title, detail: detail)
        }
        .frame(width: landscape ? DiscoverLayout.landscapeWidth : Self.width)
        .accessibilityElement(children: .combine)
    }
}

private struct WatchNowPhoneCaption: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: DiscoverLayout.caption)).lineLimit(1)
            Text(detail.isEmpty ? " " : detail).font(.system(size: DiscoverLayout.secondary, design: .rounded))
                .foregroundStyle(.primary.opacity(0.56)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: DiscoverLayout.captionHeight)
    }
}

/// Placeholders for a row still loading, as tall as the covers and captions that replace them.
struct WatchNowPhoneSkeletonRow: View {
    var body: some View {
        HStack(alignment: .top, spacing: DiscoverLayout.spacing) {
            ForEach(0..<4, id: \.self) { _ in
                SkeletonBlock(cornerRadius: 12)
                    .frame(width: WatchNowPhoneCover.width, height: WatchNowPhoneCover.width * 1.5)
                    .frame(height: WatchNowPhoneCover.width * 1.5 + DiscoverLayout.captionHeight, alignment: .top)
            }
        }
        .padding(.horizontal, DiscoverLayout.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Loading…"))
    }
}

/// A favorite in the Favorites row: videos, episodes, and songs fill the cover plate; channels and drive files use a
/// plate the same size, with their logo or symbol. Press and hold removes it.
private struct WatchNowPhoneFavorite: View {
    @Environment(Store.self) private var store
    let item: FavoriteItem

    var body: some View {
        switch item {
        case .video(let video):
            let cover = WatchNowPhoneCover(title: video.videoName, detail: SourceLabel(video.sourceName).text, poster: video.poster, headers: video.posterHeaders)
            if let listing = video.listingVideo(), let client = store.catalogClient(for: video) {
                RouteLink { VideoDetailView(video: listing, client: client) } label: { cover }
                    .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            } else {
                Button { store.searchMissingFavoriteSource(video.videoName) } label: { cover }
                    .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: video.videoName) }
            }
        case .episode(let episode):
            Button { store.play(episode) } label: {
                WatchNowPhoneCover(title: episode.video.videoName, detail: episode.episodeName, poster: episode.video.poster, headers: episode.video.posterHeaders)
            }
            .tmdbCardButton().contextMenu { FavoriteMenuButton(item: item, name: episode.video.videoName) }
        case .live(let channel):
            plate(title: channel.name, detail: channel.displayGroup, action: { store.watchFavorite(channel) }) {
                ChannelLogo(channel: channel, size: 64)
            }
        case .music(let saved):
            let track = store.favorites.liked(saved)
            plate(title: track.displayTitle, detail: track.displayArtistLine, action: { store.music.play(track) }) {
                PosterImage(url: track.artwork, symbol: "music.note")
            }
        case .cloud(let file):
            let cloud = file.cloudFile
            FavoriteCloudOpener(file: file) {
                plateLabel(title: file.fileName, detail: CloudFiles.drive(key: file.driveKey)?.name ?? file.driveKey) {
                    Image(systemName: cloud.symbol).font(.system(size: 40, weight: .medium)).foregroundStyle(cloud.tint)
                }
            }
            .tmdbCardButton()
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
            .tmdbCardButton()
            .contextMenu { FavoriteMenuButton(item: item, name: name) }
    }

    private func plateLabel<Art: View>(title: String, detail: String, @ViewBuilder art: () -> Art) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.08))
                .aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { art() }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            WatchNowPhoneCaption(title: title, detail: detail)
        }
        .frame(width: WatchNowPhoneCover.width)
        .accessibilityElement(children: .combine)
    }
}

/// A row of a source's category on Watch Now: its first page, kept in `WatchNowRows` as on Apple TV.
struct WatchNowPhoneCategoryRail: View {
    @Environment(Store.self) private var store
    let title: String
    let category: TVCore.Category
    let client: CatalogClient
    let seeAll: Route
    private var isIndex: Bool { (client.site.raw["indexs"]?.int ?? 0) == 1 }
    private var key: String { WatchNowRows.key(category: category, client: client, profile: store.profile.id) }

    var body: some View {
        let row = store.watchNowLayout.categoryRows.rows[key]
        Group {
            if let row, row.videos.isEmpty {
                // An empty or failing category leaves no row behind.
                Color.clear.frame(height: 0)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    WatchNowPhoneHeading(title: title, route: seeAll)
                    if let row {
                        WatchNowPhoneRow {
                            ForEach(row.videos.prefix(20)) { video in
                                let cover = WatchNowPhoneCover(title: video.displayName, detail: video.displayRemarks, poster: video.poster, headers: video.posterHeaders,
                                                              landscape: client.site.landscapeCovers)
                                if isIndex && video.namesTitle {
                                    Button { store.searchVideos(video.name) } label: { cover }.tmdbCardButton()
                                } else {
                                    RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.tmdbCardButton()
                                }
                            }
                        }
                    } else {
                        WatchNowPhoneSkeletonRow()
                    }
                }
            }
        }
        .task(id: store.profile.id + key) { store.watchNowLayout.categoryRows.load(category: category, client: client) }
    }
}

/// An action on a title's page as a round glass plate with a word or count under it, as the Apple TV page's plates:
/// one quiet row instead of buttons of every size. `on` fills the symbol in `tint` (liked, favorited, saved).
struct WatchPlateLabel: View {
    let symbol: String
    let caption: String
    var on = false
    var tint: Color = Brand.rose
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: on ? symbol + ".fill" : symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(on ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
                .frame(width: 48, height: 48)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
            Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: 62)
        .contentShape(Rectangle())
    }
}
#endif

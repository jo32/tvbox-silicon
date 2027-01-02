import SwiftUI
import TVCore

private struct SearchSourceItem: Identifiable {
    let id: String
    let name: String
    var count: Int? = nil
    /// A source that is slow or failing lately; see `SourceHealth`.
    var dot: Color? = nil
    /// Nil for All Sources.
    var site: Site? = nil
    /// The subscription it came from, when the viewer's sources come from more than one (#7895).
    var subscription: String? = nil
}

/// `SubscriptionOwners` for the open profile's subscriptions, kept until they change (not observed: filling it while
/// drawing must not draw again). The search page reads it every time sources answer, and building it goes through
/// every subscription (#7868). Switching profiles loads other subscriptions, which merge again and bump the revision.
@MainActor final class SubscriptionOwnersCache {
    private var key: (revision: Int, entries: [SubscriptionEntry])?
    private var value = SubscriptionOwners()

    func owners(_ store: Store) -> SubscriptionOwners {
        if let key, key.revision == store.subscriptionRevision, key.entries == store.subscriptions { return value }
        value = SubscriptionOwners(entries: store.subscriptions, documents: store.documents)
        key = (store.subscriptionRevision, store.subscriptions)
        return value
    }
}

/// The sources a search may ask, kept until the subscription or the hidden sources change (not observed, as
/// `SubscriptionOwnersCache`). The search page reads them several times each time it is drawn, and it is drawn each time a
/// source answers: with 2,900 sources every reading went through all of them and the page stopped answering (#10470).
@MainActor final class SearchableSitesCache {
    private struct Key: Equatable {
        let origin: URL, importedAt: Date, spider: URL?, count: Int, merged: Int, hidden: Int
        let store: ObjectIdentifier
    }
    private var key: Key?
    private var value: [Site] = []

    func sites(_ config: Subscription, store: Store) -> [Site] {
        // Reading the revision here also has the page drawn again when a source is hidden or shown.
        let now = Key(origin: config.origin, importedAt: config.importedAt, spider: config.spiderURL, count: config.sites.count,
                      merged: store.subscriptionRevision, hidden: store.hiddenSources.revision, store: ObjectIdentifier(store.hiddenSources))
        if key == now { return value }
        value = SearchModel.eligible(config.sites, jarURL: config.spiderURL) { store.hiddenSources.contains($0, origin: config.origin) }
        key = now
        return value
    }
}

/// The search page's source chips (`GlobalSearchView.sourceItems`), kept until what they are worked out from
/// changes (not observed, as `SearchableSitesCache`). Building them walks every searchable source — a health
/// lookup, a search-scope key and an owner for each, then two sorts — and the page is drawn again each time a
/// source answers, several readings per drawing: with a few thousand sources that was the page's main cost
/// while a search ran. The key is the revisions of everything the chips read, so a hit is the same list a
/// rebuild would make; `validUntil` is when the earliest paused source's cooldown ends, after which its chip
/// comes back even though no revision moved.
@MainActor final class SearchSourceItemsCache {
    struct Key: Equatable {
        /// The merged subscription, as `SearchableSitesCache` keys it, plus the entries the owners come from.
        let origin: URL?, importedAt: Date?, spider: URL?, count: Int, merged: Int
        let entries: [SubscriptionEntry]
        let hidden: Int, hiddenStore: ObjectIdentifier
        let scope: Int, scopeStore: ObjectIdentifier
        let order: Int, orderStore: ObjectIdentifier, orderOn: Bool
        /// `SearchModel.revision`: the answers, their counts and their order.
        let model: Int, modelStore: ObjectIdentifier
        /// `SourceHealth.revision`: warning dots and paused sources.
        let health: Int
        let locale: String
    }
    private var key: Key?
    private var validUntil: Date?
    private var value: [SearchSourceItem] = []

    fileprivate func items(key: Key, now: Date, build: () -> (items: [SearchSourceItem], validUntil: Date?)) -> [SearchSourceItem] {
        if self.key == key, validUntil.map({ now < $0 }) ?? true { return value }
        let built = build()
        self.key = key; validUntil = built.validUntil; value = built.items
        return value
    }
}

/// The funnel's menu of the sources a search asks (#3307, #3400). An open SwiftUI menu was rebuilt each time a source
/// answered and jumped back to its top, so a source lower down could not be picked while a search ran (#3759, #3570).
/// On iPhone and iPad it is UIKit's menu, built as it opens and left alone while it is open.
private struct SearchScopeMenu: View, Equatable {
    struct Source: Equatable {
        let id: String
        let name: String
        let subscription: String?

        /// The same attribution as the source chip, without guessing at the owner of a built-in source.
        var attribution: String? { subscription.map { "(\($0))" } }

        /// The SwiftUI menus on Mac and Apple TV have one label; UIKit can place the owner below the name.
        var menuTitle: String {
            guard let attribution else { return name }
            return "\(name) \(attribution)"
        }
    }
    let sources: [Source]
    /// The one source asked, or nil while every source is.
    let chosen: String?
    let pick: (String?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.sources == rhs.sources && lhs.chosen == rhs.chosen }

    var body: some View {
        let title = L10n.text(chosen != nil ? "Search every source" : "Search the chosen source only")
        #if os(iOS)
        // The pill as drawn; the UIKit button over it takes the taps.
        Button {} label: { icon }
            .searchAction()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay { SourceMenuButton(sources: sources, chosen: chosen, pick: pick, title: title) }
        #else
        Menu {
            Button { pick(nil) } label: {
                Label {
                    Text(L10n.text("All Sources"))
                } icon: {
                    if chosen == nil { MenuIcon.image("checkmark") }
                }
            }
            ForEach(sources, id: \.id) { source in
                Button { pick(source.id) } label: {
                    Label {
                        Text(source.menuTitle)
                    } icon: {
                        if chosen == source.id { MenuIcon.image("checkmark") }
                    }
                }
            }
        } label: { icon }
        .searchAction()
        .accessibilityLabel(title).help(title)
        .accessibilityIdentifier("search.restrict")
        #endif
    }

    private var icon: some View {
        Image(systemName: chosen != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .font(.footnote.weight(.semibold))
            .frame(minWidth: 16)
    }
}

#if os(iOS)
/// `SearchScopeMenu`'s button: its menu's items are made each time it opens, from the latest sources, and updates to
/// the page never touch an open menu.
private struct SourceMenuButton: UIViewRepresentable {
    let sources: [SearchScopeMenu.Source]
    let chosen: String?
    let pick: (String?) -> Void
    let title: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak coordinator] done in
            MainActor.assumeIsolated { done(coordinator?.items() ?? []) }
        }])
        button.accessibilityIdentifier = "search.restrict"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.sources = sources
        context.coordinator.chosen = chosen
        context.coordinator.pick = pick
        button.accessibilityLabel = title
    }

    @MainActor final class Coordinator {
        var sources: [SearchScopeMenu.Source] = []
        var chosen: String?
        var pick: (String?) -> Void = { _ in }

        func items() -> [UIMenuElement] {
            let pick = pick
            let all = UIAction(title: L10n.text("All Sources"), state: chosen == nil ? .on : .off) { _ in pick(nil) }
            return [all] + sources.map { source in
                UIAction(title: source.name, subtitle: source.attribution, state: chosen == source.id ? .on : .off) { _ in
                    pick(source.id)
                }
            }
        }
    }
}
#endif

#if !os(tvOS)
/// View Options menu for Global Search. Isolated as an equatable view so streaming search results don't rebuild an open
/// menu and reset its scroll position back to the top (#10944).
private struct SearchViewOptionsMenu: View, Equatable {
    let showsList: Bool
    let bySource: Bool
    let canShowSourceSidebar: Bool
    let sourcesOnLeft: Bool
    let exactTitles: Bool
    let sortsByQuality: Bool
    let merged: Bool
    let bestCopyOnly: Bool
    let setShowsList: (Bool) -> Void
    let setBySource: (Bool) -> Void
    let setSourcesOnLeft: (Bool) -> Void
    let setExactTitles: (Bool) -> Void
    let setSortsByQuality: (Bool) -> Void
    let setBestCopyOnly: (Bool) -> Void
    let openSearchSources: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.showsList == rhs.showsList &&
        lhs.bySource == rhs.bySource &&
        lhs.canShowSourceSidebar == rhs.canShowSourceSidebar &&
        lhs.sourcesOnLeft == rhs.sourcesOnLeft &&
        lhs.exactTitles == rhs.exactTitles &&
        lhs.sortsByQuality == rhs.sortsByQuality &&
        lhs.merged == rhs.merged &&
        lhs.bestCopyOnly == rhs.bestCopyOnly
    }

    var body: some View {
        let viewTitle = L10n.text("View Options")
        #if os(iOS)
        // The pill as drawn; the UIKit button over it takes the taps so streaming search updates never reset an open menu (#10944).
        Button {} label: { icon }
            .searchAction()
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay {
                ViewOptionsMenuButton(
                    showsList: showsList,
                    bySource: bySource,
                    canShowSourceSidebar: canShowSourceSidebar,
                    sourcesOnLeft: sourcesOnLeft,
                    exactTitles: exactTitles,
                    sortsByQuality: sortsByQuality,
                    merged: merged,
                    bestCopyOnly: bestCopyOnly,
                    setShowsList: setShowsList,
                    setBySource: setBySource,
                    setSourcesOnLeft: setSourcesOnLeft,
                    setExactTitles: setExactTitles,
                    setSortsByQuality: setSortsByQuality,
                    setBestCopyOnly: setBestCopyOnly,
                    openSearchSources: openSearchSources,
                    title: viewTitle
                )
            }
        #else
        Menu {
            Picker(selection: Binding(get: { showsList }, set: setShowsList)) {
                Label(L10n.text("Show as Grid"), menuIcon: "square.grid.2x2").tag(false)
                Label(L10n.text("Show as List"), menuIcon: "list.bullet").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            Picker(selection: Binding(get: { bySource }, set: setBySource)) {
                Label(L10n.text("By Title"), menuIcon: "square.stack").tag(false)
                Label(L10n.text("By Source"), menuIcon: "server.rack").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            if bySource, canShowSourceSidebar {
                Picker(selection: Binding(get: { sourcesOnLeft }, set: setSourcesOnLeft)) {
                    Label(L10n.text("Sources on Top"), menuIcon: "rectangle.tophalf.inset.filled").tag(false)
                    Label(L10n.text("Sources on the Left"), menuIcon: "rectangle.split.2x1").tag(true)
                } label: { EmptyView() }
                .pickerStyle(.inline)
                .accessibilityIdentifier("search.sources.position")
            }
            Picker(selection: Binding(get: { exactTitles }, set: setExactTitles)) {
                Label(L10n.text("Fuzzy Match"), menuIcon: "text.magnifyingglass").tag(false)
                Label(L10n.text("Exact Titles"), menuIcon: "equal.circle").tag(true)
            } label: { EmptyView() }
            .pickerStyle(.inline)
            // A submenu that shows the order in use, as Sort By does in Files.
            Picker(selection: Binding(get: { sortsByQuality }, set: setSortsByQuality)) {
                Label(L10n.text("Default"), menuIcon: "list.number").tag(false)
                Label(L10n.text("Quality"), menuIcon: "tv").tag(true)
            } label: {
                Label(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("search.sort")
            // One source's own results have no other copies to leave out.
            if merged {
                Picker(selection: Binding(get: { bestCopyOnly }, set: setBestCopyOnly)) {
                    Label(L10n.text("All Copies"), menuIcon: "list.bullet.rectangle").tag(false)
                    Label(L10n.text("Best Copy Only"), menuIcon: "sparkles").tag(true)
                } label: { EmptyView() }
                .pickerStyle(.inline)
                .accessibilityIdentifier("search.copies")
            }
            Divider()
            Button { openSearchSources() } label: { Label(L10n.text("Sources to Search"), menuIcon: "checklist") }
                .accessibilityIdentifier("search.sources.open")
            SearchWidthMenu()
        } label: { icon }
        .menuStyle(.button).menuIndicator(.hidden)
        .searchAction()
        .fixedSize()
        .accessibilityLabel(viewTitle).help(viewTitle)
        .accessibilityIdentifier("search.layout")
        #endif
    }

    private var icon: some View {
        HStack(spacing: 4) {
            Image(systemName: showsList ? "list.bullet" : "square.grid.2x2")
                .font(.footnote.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
        }
        .frame(minWidth: 16)
    }
}

#if os(iOS)
/// `SearchViewOptionsMenu`'s button: its menu is built only when opened, so incoming search results and header
/// relayouts never touch or scroll-reset an open menu (#10944).
private struct ViewOptionsMenuButton: UIViewRepresentable {
    let showsList: Bool
    let bySource: Bool
    let canShowSourceSidebar: Bool
    let sourcesOnLeft: Bool
    let exactTitles: Bool
    let sortsByQuality: Bool
    let merged: Bool
    let bestCopyOnly: Bool
    let setShowsList: (Bool) -> Void
    let setBySource: (Bool) -> Void
    let setSourcesOnLeft: (Bool) -> Void
    let setExactTitles: (Bool) -> Void
    let setSortsByQuality: (Bool) -> Void
    let setBestCopyOnly: (Bool) -> Void
    let openSearchSources: () -> Void
    let title: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak coordinator] done in
            MainActor.assumeIsolated { done(coordinator?.items() ?? []) }
        }])
        button.accessibilityIdentifier = "search.layout"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let c = context.coordinator
        c.showsList = showsList
        c.bySource = bySource
        c.canShowSourceSidebar = canShowSourceSidebar
        c.sourcesOnLeft = sourcesOnLeft
        c.exactTitles = exactTitles
        c.sortsByQuality = sortsByQuality
        c.merged = merged
        c.bestCopyOnly = bestCopyOnly
        c.setShowsList = setShowsList
        c.setBySource = setBySource
        c.setSourcesOnLeft = setSourcesOnLeft
        c.setExactTitles = setExactTitles
        c.setSortsByQuality = setSortsByQuality
        c.setBestCopyOnly = setBestCopyOnly
        c.openSearchSources = openSearchSources
        button.accessibilityLabel = title
    }

    @MainActor final class Coordinator {
        var showsList = false
        var bySource = false
        var canShowSourceSidebar = false
        var sourcesOnLeft = false
        var exactTitles = false
        var sortsByQuality = false
        var merged = false
        var bestCopyOnly = false
        var setShowsList: (Bool) -> Void = { _ in }
        var setBySource: (Bool) -> Void = { _ in }
        var setSourcesOnLeft: (Bool) -> Void = { _ in }
        var setExactTitles: (Bool) -> Void = { _ in }
        var setSortsByQuality: (Bool) -> Void = { _ in }
        var setBestCopyOnly: (Bool) -> Void = { _ in }
        var openSearchSources: () -> Void = {}

        func items() -> [UIMenuElement] {
            var sections: [UIMenuElement] = [
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L10n.text("Show as Grid"), image: MenuIcon.uiImage("square.grid.2x2"), state: showsList ? .off : .on) { [setShowsList] _ in setShowsList(false) },
                    UIAction(title: L10n.text("Show as List"), image: MenuIcon.uiImage("list.bullet"), state: showsList ? .on : .off) { [setShowsList] _ in setShowsList(true) }
                ]),
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L10n.text("By Title"), image: MenuIcon.uiImage("square.stack"), state: bySource ? .off : .on) { [setBySource] _ in setBySource(false) },
                    UIAction(title: L10n.text("By Source"), image: MenuIcon.uiImage("server.rack"), state: bySource ? .on : .off) { [setBySource] _ in setBySource(true) }
                ])
            ]
            if bySource, canShowSourceSidebar {
                sections.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L10n.text("Sources on Top"), image: MenuIcon.uiImage("rectangle.tophalf.inset.filled"), state: sourcesOnLeft ? .off : .on) { [setSourcesOnLeft] _ in setSourcesOnLeft(false) },
                    UIAction(title: L10n.text("Sources on the Left"), image: MenuIcon.uiImage("rectangle.split.2x1"), state: sourcesOnLeft ? .on : .off) { [setSourcesOnLeft] _ in setSourcesOnLeft(true) }
                ]))
            }
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L10n.text("Fuzzy Match"), image: MenuIcon.uiImage("text.magnifyingglass"), state: exactTitles ? .off : .on) { [setExactTitles] _ in setExactTitles(false) },
                UIAction(title: L10n.text("Exact Titles"), image: MenuIcon.uiImage("equal.circle"), state: exactTitles ? .on : .off) { [setExactTitles] _ in setExactTitles(true) }
            ]))
            sections.append(UIMenu(title: L10n.text("Sort By"), image: MenuIcon.uiImage("arrow.up.arrow.down"), children: [
                UIAction(title: L10n.text("Default"), image: MenuIcon.uiImage("list.number"), state: sortsByQuality ? .off : .on) { [setSortsByQuality] _ in setSortsByQuality(false) },
                UIAction(title: L10n.text("Quality"), image: MenuIcon.uiImage("tv"), state: sortsByQuality ? .on : .off) { [setSortsByQuality] _ in setSortsByQuality(true) }
            ]))
            if merged {
                sections.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L10n.text("All Copies"), image: MenuIcon.uiImage("list.bullet.rectangle"), state: bestCopyOnly ? .off : .on) { [setBestCopyOnly] _ in setBestCopyOnly(false) },
                    UIAction(title: L10n.text("Best Copy Only"), image: MenuIcon.uiImage("sparkles"), state: bestCopyOnly ? .on : .off) { [setBestCopyOnly] _ in setBestCopyOnly(true) }
                ]))
            }
            let widthLanes: [UIMenuElement] = SearchWidths.Lane.allCases.map { lane in
                let current = SearchWidths.width(lane)
                let choices = SearchWidths.choices.map { width in
                    let label = width == SearchWidths.defaultWidth(lane) ? L10n.text("%@ (Default)", "\(width)") : "\(width)"
                    return UIAction(title: label, state: current == width ? .on : .off) { _ in SearchWidths.set(width, for: lane) }
                }
                return UIMenu(title: lane.title, subtitle: "\(current)", children: choices)
            }
            let isDefaultWidth = SearchWidths.Lane.allCases.allSatisfy { SearchWidths.width($0) == SearchWidths.defaultWidth($0) }
            let restoreWidths = UIAction(title: L10n.text("Restore Defaults"), attributes: isDefaultWidth ? .disabled : []) { _ in
                for lane in SearchWidths.Lane.allCases { SearchWidths.set(nil, for: lane) }
            }
            let widthMenu = UIMenu(title: L10n.text("Simultaneous Searches"), image: MenuIcon.uiImage("square.stack.3d.down.right"),
                                   children: widthLanes + [UIMenu(options: .displayInline, children: [restoreWidths])])
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L10n.text("Sources to Search"), image: MenuIcon.uiImage("checklist")) { [openSearchSources] _ in openSearchSources() },
                widthMenu
            ]))
            return sections
        }
    }
}
#endif
#endif

struct SearchPoster: Identifiable, Sendable {
    let site: Site
    let video: Video
    var id: String { "\(site.id.utf8.count):\(site.id)\(video.id)" }
}

struct GlobalSearchView: View {
    @Environment(Store.self) private var store
    /// The sections the phone's tab bar leaves to More (`RootView`): when Search itself is one of them, this
    /// page is pushed onto More's stack and the stack's own back button returns (#5877).
    @Environment(\.sectionsInMore) private var sectionsInMore
    @Environment(\.scenePhase) private var scenePhase
    /// Whether this page is the one on screen, so returning to the app resumes a search it
    /// suspended on the way out only while the viewer is still looking at it (#9088).
    @State private var pageVisible = false
    /// A video covers this page. On iPhone and iPad one in Picture in Picture doesn't: the viewer is on this page again.
    private var coveredByPlayer: Bool {
        #if os(iOS)
        store.fullScreenPlayerPresented
        #else
        store.playing != nil
        #endif
    }
    @FocusState private var inputFocused: Bool
    @State private var showFailures = false
    /// `SearchSourcesEditor`: which sources searches ask (#1552).
    @State private var editingSearchSources = false
    /// Scope revision when the editor opened, so Done re-searches only if the scope actually changed (#6399).
    @State private var scopeRevisionAtOpen = 0
    /// The tab Search was opened from, taken from the Store on appear (#3242). It stays in the Store so
    /// returning from a result and opening this page again still has a way back (#3382).
    @State private var swipeBackTo: AppSection?
    /// The sources being searched right now, under the summary; folded away unless asked for.
    @AppStorage("searchShowsActivity") private var showsActivity = false
    /// With this on, the chosen source chip is the whole search: the other sources are never asked (#3307).
    /// The choice carries over from search to search; it needs a chosen chip, so the button waits until one is.
    @State private var pageID = UUID()
    @AppStorage(SearchModel.restrictsKey) private var restrictsToSource = false
    /// Whether the end of the results is on screen, so finished pages can ask for the next.
    @State private var endVisible = false
    #if !os(tvOS)
    /// A jump is to the results already loaded, not a request to keep fetching pages until the source ends.
    /// Scrolling by hand or choosing Load More resumes ordinary paging; a new result scope also resets it.
    @State private var endPaging: SearchEndPaging = .automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif

    private func shouldAutomaticallyLoadMore(footerVisible: Bool) -> Bool {
        #if os(tvOS)
        footerVisible
        #else
        endPaging.allowsAutomaticLoad(footerVisible: footerVisible)
        #endif
    }
    /// The loosely related results of this search are on the page too, after "Show Other Results".
    @State private var othersShownFor: String?
    private var showsOthers: Bool { othersShownFor == model.keyword }
    /// ✨ AI Sort's order for a keyword (`SearchAIRanking`); a new search leaves it behind.
    @State private var aiRanking: (keyword: String, scope: String, ranking: SearchAIRanking.Ranking)?
    @State private var aiTask: Task<Void, Never>?
    @State private var aiError: (keyword: String, message: String)?
    private var aiSorted: Bool { aiRanking?.keyword == model.keyword && aiRanking?.scope == aiScope }
    /// What AI Sort ordered: the merged cards, or one source's (or every source's) own results. Another view of the
    /// page has other cards, so its order doesn't carry over.
    private var aiScope: String { merged ? "*" : "\(bySource)|\(model.selectedSource ?? "")" }
    /// 按来源: the sources' own results, one chip each and nothing merged, as before cards were merged. Off (按影片),
    /// the page shows one card per work and no source chips: a card already says which sources have it.
    @AppStorage(SearchModel.bySourceKey) private var bySource = false
    /// Exact titles only (`SearchTitleGroups.isExact`): off (fuzzy, the default) shows every result, as before;
    /// on keeps only the titles that are exactly the keyword, the rest behind the same "Show Other Results".
    /// Revealing those others is for that keyword only (`othersShownFor`): it must not turn this off, or the
    /// next search is fuzzy again although the viewer left exact on (#7032).
    @AppStorage(SearchModel.exactKey) private var exactTitles = false
    #if os(tvOS)
    /// The source chip the remote is on (`chipItems`).
    @FocusState private var focusedChip: String?
    #endif
    /// One card per work: by title, over every source.
    private var merged: Bool { !bySource && model.selectedSource == nil }
    /// The cards last built, and what they were built from: the summary, the chips and the grid all read them, and
    /// grouping every result once per redraw is plenty (#910).
    @State private var cardCache = SearchCardCache()
    /// Which subscription each source came from (#7895), worked out once per change of the subscriptions.
    @State private var ownersCache = SubscriptionOwnersCache()
    @State private var searchableSites = SearchableSitesCache()
    @State private var sourceItemsCache = SearchSourceItemsCache()
    /// The results' cover shape (#3622): wide covers (one source's, or most results') make the grid landscape.
    @State private var covers = CoverShapes()
    /// Settings › Appearance › Cover Shape (#4948): Landscape lays wide covers out whatever the list says.
    @StoredSetting(CoverShapePreference.key) private var coverShapeChoice = CoverShapePreference.automatic
    private var coverKey: String { [model.keyword, model.selectedSource ?? "*"].joined(separator: "\u{1}") }
    private var resultShape: Double {
        let chosen = model.selectedSource.flatMap { id in model.matches.first { $0.id == id }?.site.coverRatio }
        // The shape the first covers decide, until the viewer scrolls; from then on the columns stay as they are, as
        // switching from poster columns to wide ones moves every card under the finger (#6433). A repeat search of
        // the keyword starts at the remembered shape. Other grids keep using `sampled`.
        return coverShapeChoice.shape(chosen ?? covers.sessionShape)
    }
    /// Sort By › Quality (#2841, #2181): the cards whose titles, notes or sources name a sharper picture first
    /// (`VideoQualityHint.tier`), read from what the results already say — no site is asked anything more. Off, the
    /// page keeps the order the sources answered in.
    @AppStorage("searchSortsByQuality") private var sortsByQuality = false
    /// Only the sharpest copy of each work (#9273): the merged card keeps its best copy alone, so
    /// tapping it opens that copy instead of the list of sources.
    @AppStorage("searchBestCopyOnly") private var bestCopyOnly = false
    #if !os(tvOS)
    /// Results as rows of a small cover beside the whole title, instead of the poster grid: long or similar titles
    /// are cut to one line under a poster (#426).
    @AppStorage("searchResultsAsList") private var showsList = false
    /// Per-profile preference. The top strip remains the default and fits very narrow windows.
    @StoredSetting("search.sources.onLeft", store: Profiles.shared.currentDefaults) private var sourcesOnLeft = false
    @State private var searchPageWidth: CGFloat = 0
    private var canShowSourceSidebar: Bool {
        // A compact phone gets a 116-point rail and at least 227 points for the results before its margins.
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone { return searchPageWidth >= 350 }
        #endif
        return searchPageWidth >= 720
    }
    private var usesSourceSidebar: Bool { bySource && sourcesOnLeft && canShowSourceSidebar }
    private var compactSourceSidebar: Bool { usesSourceSidebar && searchPageWidth < 720 }
    #endif
    /// The open profile's searches (#1456).
    @AppStorage("videoSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    /// Titles iQiyi suggests for the draft, and 360kan's chart for an empty field (`SearchSuggestions`).
    @State private var suggested: [String] = []
    @State private var trending: [String] = []
    #if os(iOS)
    /// The actual chart width matters on iPad too: Split View and Stage Manager can shrink its column.
    @State private var idleQueryWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var idleQueryTypeSize
    #endif
    /// The viewer turned the chart off (#3556). Per profile, like the searches themselves.
    @StoredSetting("discover.search.trending.off", store: Profiles.shared.currentDefaults) private var trendingOff = false
    #if os(tvOS)
    /// The keyboard's own screen, opened from the search field.
    @State private var entering = false
    #endif
    private var model: SearchModel { store.searchModel }
    private var history: [String] { (try? JSONDecoder().decode([String].self, from: historyData)) ?? [] }
    /// First pages in source order, then later pages as they arrive, so loading more only adds at the end.
    private var posters: [SearchPoster] { listing.posters }
    /// The results on the page, and how many loosely related ones are kept behind "Show Other Results".
    private var listing: (posters: [SearchPoster], others: Int) {
        // One chosen source shows all its cards, also those waiting on disk once the memory window filled (#4932).
        let matches = model.selectedSource.map { id in model.matches.filter { $0.id == id }.map(model.complete) } ?? model.matches
        return Self.resultsList(matches: matches, batches: model.batches, selectedSource: model.selectedSource,
                         keyword: model.keyword, showsOthers: showsOthers, exactTitles: exactTitles, memo: cardCache.titles)
    }

    /// The same, as a function of the model's state alone. `memo` keeps which titles matched the keyword between
    /// the rebuilds a streaming search makes (#3993).
    static func resultsList(matches: [SearchSourceResult], batches: [SearchBatch], selectedSource: String?,
                            keyword: String, showsOthers: Bool, exactTitles: Bool = false,
                            memo: TitleMatch.Memo? = nil) -> (posters: [SearchPoster], others: Int) {
        let shown = matches.filter { selectedSource == nil || $0.id == selectedSource }
        let sites = Dictionary(shown.map { ($0.id, $0.site) }) { first, _ in first }
        var seen = Set<String>()
        // The titles that are what was searched for lead (#374). Later pages still only add at the end, so the grid
        // doesn't move under a scrolling thumb.
        let first = TitleMatch.split(
            shown.flatMap { result in (result.page?.videos ?? []).map { SearchPoster(site: result.site, video: $0) } },
            keyword: keyword, title: { $0.video.name }, memo: memo)
        let later = batches.flatMap { batch in sites[batch.source].map { site in batch.videos.map { SearchPoster(site: site, video: $0) } } ?? [] }
        // Exact titles: only the titles that are exactly the keyword show; everything else counts as the other
        // results, until the viewer reveals them for this keyword (`showsOthers`). Unlike the loosely related
        // fold below, this holds even when nothing is exact — the empty state says so instead of showing what
        // was asked to be hidden.
        if exactTitles, !showsOthers {
            let exact = (first.matching + first.other + later).filter { SearchTitleGroups.isExact(title: $0.video.name, keyword: keyword) }
            let posters = exact.filter { seen.insert($0.id).inserted }
            let all = (first.matching + first.other + later).filter { seen.insert($0.id).inserted }.count
            return (posters, all)
        }
        // Plenty of sources pad their answer with loosely related titles. While some titles do match, only those
        // show and the rest wait behind one button (#770, #773). A search no title matches (an actor's name, say)
        // shows everything, as before.
        if !showsOthers, !first.matching.isEmpty, !first.other.isEmpty {
            let more = TitleMatch.split(later, keyword: keyword, title: { $0.video.name }, memo: memo)
            let posters = (first.matching + more.matching).filter { seen.insert($0.id).inserted }
            return (posters, (first.other + more.other).filter { seen.insert($0.id).inserted }.count)
        }
        return ((first.matching + first.other + later).filter { seen.insert($0.id).inserted }, 0)
    }
    /// The cards on the page: one per work while every source shows (`SearchCard`), in ✨ AI Sort's order once asked,
    /// with the works it called unrelated folded behind "Show Other Results" too. Built on the main thread, once per
    /// batch of answers (`SearchModel`): the cache's memos keep what each title came to, so a rebuild reads only the
    /// titles that are new since the last one (#3993).
    private var displayed: (cards: [SearchCard], others: Int) {
        let key = [model.keyword, model.selectedSource ?? "*", "\(model.preferredYear ?? 0)", "\(bySource)", "\(exactTitles)", "\(model.videoCount)", "\(model.batches.count)", "\(model.matches.count)",
                   "\(showsOthers)", "\(sortsByQuality)", "\(bestCopyOnly)", aiSorted ? "\(aiRanking?.ranking.order.count ?? 0)" : "-"].joined(separator: "|")
            + "|\(model.orderRevision)"
        if cardCache.key == key { return cardCache.value }
        let listing = listing
        var cards = SearchCard.cards(listing.posters, merged: merged, sourceRank: sourceRanks, memo: cardCache.works)
        if let preferredYear = model.preferredYear {
            cards = SearchTitleGroups.prioritizeByYear(cards, preferredYear: preferredYear) { $0.year.flatMap(Int.init) }
            for index in cards.indices where cards[index].year != nil { cards[index].showsYear = true }
        }
        if sortsByQuality { cards = Self.byQuality(cards, tier: cardCache.tier) }
        if bestCopyOnly, merged { cards = cards.map { SearchCard(id: $0.id, posters: [$0.best], showsYear: $0.showsYear) } }
        let value = Self.ordered(cards, others: listing.others, ranking: aiSorted ? aiRanking?.ranking : nil, showsOthers: showsOthers)
        cardCache.key = key; cardCache.value = value
        return value
    }

    /// The cards sharpest first, for Sort By › Quality. A card is as sharp as its sharpest copy; within a tier the
    /// cards keep the order they came in (AI Sort, when asked, still has the last word).
    static func byQuality(_ cards: [SearchCard], tier: (String) -> Int = VideoQualityHint.tier) -> [SearchCard] {
        VideoQualityHint.sorted(cards, titles: { $0.posters.map { $0.video.name + " " + $0.video.remarks } },
                                sources: { $0.posters.map(\.site.name) }, tier: tier)
    }

    /// The rank each answering source's copies sort by within a card (2 failing, 1 unstable, 0 the rest), read once
    /// per source rather than once per result.
    private var sourceRanks: [String: Int] {
        guard let origin = store.subscription?.origin else { return [:] }
        var ranks: [String: Int] = [:]
        for result in model.matches {
            ranks[result.id] = switch SourceHealth.shared.status(result.site, origin: origin) {
            case .failing: 2
            case .unstable: 1
            default: 0
            }
        }
        return ranks
    }

    /// ✨ AI Sort's order applied, with the works it called unrelated folded behind "Show Other Results" too.
    static func ordered(_ cards: [SearchCard], others: Int, ranking: SearchAIRanking.Ranking?,
                        showsOthers: Bool) -> (cards: [SearchCard], others: Int) {
        guard let ranking else { return (cards, others) }
        let place = Dictionary(ranking.order.enumerated().map { ($1, $0) }) { first, _ in first }
        // Cards that arrived after the sort keep their order after the ones it placed.
        let ordered = cards.enumerated().sorted { lhs, rhs in
            let left = (ranking.unrelated.contains(lhs.element.id) ? 1 : 0, place[lhs.element.id] ?? .max, lhs.offset)
            let right = (ranking.unrelated.contains(rhs.element.id) ? 1 : 0, place[rhs.element.id] ?? .max, rhs.offset)
            return left < right
        }.map(\.element)
        if showsOthers { return (ordered, others) }
        let hidden = ordered.filter { ranking.unrelated.contains($0.id) }.count
        // Never fold everything away.
        guard hidden < ordered.count else { return (ordered, others) }
        return (Array(ordered.dropLast(hidden)), others + hidden)
    }

    /// Every source a search can ask, read from the subscription itself: the scope chips and menu are all
    /// there before any answer comes in, so a scope is chosen first instead of chasing a row that grew as
    /// sources answered and was empty again on re-entering the page (#3527). A source's count fills in once
    /// it answers. One the viewer hid is never searched; one paused for failing gets no chip, as the search
    /// itself skips it. One left out of search (Sources to Search, Don't Search This Source) isn't asked either, so
    /// it gets no chip: kept, it sat in the row with no count, as if still being searched, on every later search
    /// (#6705). Only an answer it gave before it was left out keeps its chip, as its results stay on the page.
    private var sourceItems: [SearchSourceItem] {
        // Read what the cache key only counts, so the page is drawn again when they change: the answers
        // (`model.revision` itself is not observed) and the health dots/pauses (`SourceHealth.revision`
        // likewise; `statusChanges` moves, throttled, when one of them does).
        _ = model.results; _ = model.videoCount; _ = SourceHealth.shared.statusChanges
        let config = store.subscription
        let key = SearchSourceItemsCache.Key(
            origin: config?.origin, importedAt: config?.importedAt, spider: config?.spiderURL,
            count: config?.sites.count ?? 0, merged: store.subscriptionRevision, entries: store.subscriptions,
            hidden: store.hiddenSources.revision, hiddenStore: ObjectIdentifier(store.hiddenSources),
            scope: store.searchSources.revision, scopeStore: ObjectIdentifier(store.searchSources),
            order: store.sourceOrder.revision, orderStore: ObjectIdentifier(store.sourceOrder),
            orderOn: store.sourceOrder.enabled,
            model: model.revision, modelStore: ObjectIdentifier(model),
            health: SourceHealth.shared.revision, locale: L10n.locale.identifier)
        let now = Date()
        return sourceItemsCache.items(key: key, now: now) {
            let all = SearchSourceItem(id: "", name: L10n.text("All Sources"), count: model.videoCount)
            guard let config else { return ([all], nil) }
            let answered = Set(model.results.map(\.id))
            // A paused source gets no chip; when the first pause ends the list is worked out again.
            var validUntil: Date?
            let sites = searchableSites.sites(config, store: store).filter { site in
                if let until = SourceHealth.shared.pausedUntil(site, origin: config.origin, now: now) {
                    validUntil = min(validUntil ?? until, until)
                    return false
                }
                return answered.contains(site.id) || store.searchSources.includes(site, origin: config.origin)
            }
            // The viewer's own order, while it is on: the search asks sources in it, so the chips show it too (#3565).
            // Otherwise built-in sources first, as the search asks them; the rest in the subscription's own order.
            let ordered = store.sourceOrder.enabled ? store.sourceOrder.arrange(sites, origin: config.origin)
                : sites.filter(\.isBuiltIn) + sites.filter { !$0.isBuiltIn }
            // Without an order of the viewer's own, sources that answered with results come first (#6214), most results
            // first; ties keep the order above. The viewer's own order stays as arranged (#8787). All Sources stays first.
            let owners = ownersCache.owners(store)
            let items = ordered.map { site in
                SearchSourceItem(id: site.id, name: site.name,
                                 count: answered.contains(site.id) ? model.videoCount(for: site.id) : nil,
                                 dot: store.health(of: site).warning, site: site, subscription: owners.shown(for: site))
            }
            return ([all] + (store.sourceOrder.enabled ? items : SearchSources.byResultCount(items) { $0.count }), validUntil)
        }
    }

    /// The chips of the source strip: `sourceItems` without the sources that answered with nothing (#5260) —
    /// a row of zero-count chips buries the ones that have results. A source still waiting (`count == nil`) and
    /// the one selected stay; the Sources menu keeps every source, so one can be left out of the search there.
    /// On Apple TV the chip the remote is on stays too until focus moves off it: a chip that left with the focus on it
    /// sent the focus somewhere else on the page.
    private var chipItems: [SearchSourceItem] {
        #if os(tvOS)
        let focused = focusedChip
        #else
        let focused: String? = nil
        #endif
        return sourceItems.filter { item in
            item.id.isEmpty || item.count == nil || (item.count ?? 0) > 0 || item.id == model.selectedSource || item.id == focused
        }
    }

    var body: some View {
        @Bindable var model = model
        #if os(tvOS)
        searchResults
            // Answers wait while the remote scrolls, as on iPhone and Mac: streaming results reorder
            // the cards, and a page that moves under the focus makes it jump (2026-12-30 report).
            .holdsSearchUpdates(model, as: "results")
            .onDisappear { model.holdUpdates(false, for: "results") }
            // A field beside the sidebar button rather than the system keyboard across the top of the page, so the
            // results get the screen (#415). Selecting it opens the keyboard on a screen of its own.
            .modifier(BesideSidebarButton(title: AppSection.search.title) { searchField })
            .screenBackdrop()
            .fullScreenCover(isPresented: $entering) { searchEntry }
            .sheet(isPresented: $showFailures) { failureDetails }
            .onChange(of: editingSearchSources) { _, open in if open { scopeRevisionAtOpen = store.searchSources.revision } }
            // Turning exact on filters this keyword again, even if its other results were revealed (#7032).
            .onChange(of: exactTitles) { _, exact in if exact { othersShownFor = nil } }
            .tvFullScreen(isPresented: $editingSearchSources, onDismiss: resubmitIfScopeChanged) { SearchSourcesEditor() }
            .onAppear { if let config = store.subscription { model.resumeSuspended(config: config) } }
            // The keyboard's screen covers the page without leaving it, so a running search goes on under it.
            .onDisappear { if !entering { endVisible = false; model.suspend() } }
            #if DEBUG
            // Yingxia's own sources arrive after the subscription and rebuild it, which clears the search.
            .task(id: store.subscription?.sites.count) { qaSearch() }
            #endif
        #else
        ScrollViewReader { proxy in
            besideSourceColumn(searchResults
            .holdsSearchUpdates(model, as: "results")
            .onScrollByHand {
                guard endPaging == .pausedAfterJump else { return }
                endPaging = .automatic
                if endVisible, let config = store.subscription { model.loadMore(model.selectedSource, config: config) }
            }
            .scrollPosition(id: Binding(get: { model.scrollID }, set: { id in
                model.scrollID = id
                // Past the first row: the grid keeps its cover shape from here on (`CoverShapes.hold`).
                if let id, id != cardCache.value.cards.first?.id { covers.hold() }
            }))
            // Switching sources used to keep the old scroll offset: `select` clears `scrollID`, which scrolls
            // nowhere, so a source with one result showed a blank page after a source with many (#3561).
            .onChange(of: model.selectedSource) { _, _ in
                endPaging = .automatic
                model.scrollID = displayed.cards.first?.id
            }
            .onChange(of: [model.keyword, String(bySource), String(exactTitles), String(showsOthers)]) { _, _ in endPaging = .automatic })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { searchPageWidth = $0 }
            // A hard edge: the summary, the activity and the source chips are a tall bar, and results showed through it.
            .topBar(hardEdge: true) {
                if let config = store.subscription, showsHeader {
                    searchHeader(config, jumpToResultsEnd: {
                        guard let last = displayed.cards.last?.id else { return }
                        endPaging = .pausedAfterJump
                        // Use the existing card IDs; the scroll-position binding still records the visible
                        // top card and holds the cover shape only when it has moved past the first row.
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.65)) {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }, jumpToResultsTop: {
                        guard let first = displayed.cards.first?.id else { return }
                        endPaging = .automatic
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.65)) {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    })
                }
            }
            .screenBackdrop()
            .screenTitle(L10n.text("Global Search"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .opaqueTabBar()
            // A tab's root page has no system back button, so search opened in place from another tab
            // showed no way back but the tab bar and a hidden edge swipe (#3349). The edge swipe's return
            // (#3242) already exists and is accepted — this only makes it visible, as a chevron with the
            // tab it returns to. Hidden when search was opened from its own tab.
            .toolbar {
                if let back = swipeBackTo {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { store.section = back } label: {
                            Label(back.title, systemImage: "chevron.left")
                        }
                        .accessibilityIdentifier("search.back")
                    }
                }
            }
            #endif
            // The system search field, as on Sources and Live TV: under the title on iPhone and iPad, in the toolbar on
            // the Mac. Only Return or the keyboard's Search key searches; clearing the field goes back to the recent searches.
            .catalogSearchable(text: $model.draft, prompt: L10n.text("Search videos"))
            #if os(macOS)
            .searchBackButton(!model.keyword.isEmpty || swipeBackTo != nil) {
                if let back = swipeBackTo { store.section = back } else { model.draft = ""; model.reset() }
            }
            #endif
            .searchFieldFocused($inputFocused)
            .onSearchSubmit { if let config = store.subscription { submit(config) } }
            .onChange(of: model.draft) { _, draft in if draft.isEmpty && !model.keyword.isEmpty { model.reset() } }
            .task(id: model.draft) { if model.keyword.isEmpty { await suggest(model.draft) } }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .sheet(isPresented: $showFailures) { failureDetails }
            .onChange(of: editingSearchSources) { _, open in if open { scopeRevisionAtOpen = store.searchSources.revision } }
            // Turning exact on filters this keyword again, even if its other results were revealed (#7032).
            .onChange(of: exactTitles) { _, exact in if exact { othersShownFor = nil } }
            .tvFullScreen(isPresented: $editingSearchSources, onDismiss: resubmitIfScopeChanged) { SearchSourcesEditor() }
            .onAppear {
                // Not on iPhone and iPad: the keyboard would cover the tab bar, and a tab's root page has no back
                // button, so there would be no way to leave without searching.
                #if os(macOS)
                if model.keyword.isEmpty { inputFocused = true }
                #endif
                // Pushed in More (no Global Search tab), the stack's own back button returns: a second one beside it,
                // back to More itself, only repeated it (#3845). Opened from a page inside More, the section is
                // appended to More's stack without `store.section` becoming `.more` (`RootView`), so the guard
                // above would miss it: Search being in More's sections is the same case (#5877). Also on the Mac,
                // so its back button can return to where the search came from (#5849).
                swipeBackTo = (store.section == .more || sectionsInMore.contains(.search)) ? nil : store.sectionBeforeSearch
                pageVisible = true
                followVisibility()
            }
            .onDisappear { pageVisible = false; followVisibility() }
            // Leaving the app suspends the search like leaving the page does: while the app stays
            // alive in the background (picture in picture, audio), its plugin calls kept asking
            // sources and draining the battery (#9088). Coming back to this page resumes it; a
            // video playing over it keeps it suspended until playback ends.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.suspend() }
                else if phase == .active, pageVisible, !coveredByPlayer,
                        let config = store.subscription {
                    model.resumeSuspended(config: config)
                }
            }
            #if os(iOS)
            .onChange(of: store.fullScreenPlayerPresented) { _, covered in
                if covered { model.suspend() }
                else if pageVisible, scenePhase == .active, let config = store.subscription {
                    model.resumeSuspended(config: config)
                }
            }
            #endif
            #if os(iOS)
            // Search opened in place from Watch Now has no pushed page to swipe back to (#3242).
            .background {
                SearchTabEdgeSwipe(canBegin: { swipeBackTo != nil }) {
                    if let back = swipeBackTo { store.section = back }
                }
            }
            #endif
            #if DEBUG
            .task(id: store.subscription?.origin) { qaSearch() }
            #endif
        }
        #endif
    }

    #if DEBUG
    /// `-qaSection search -qaQuery <text>` searches once the subscription has loaded, for screenshots and UI tests.
    private func qaSearch() {
        guard QALaunch.section == .search, model.keyword.isEmpty, let config = store.subscription else { return }
        // `-qaQueries "a|b|c"` searches each in turn, the next once one has finished: the memory rig of #4932.
        if let queries = UserDefaults.standard.string(forKey: "qaQueries")?.split(separator: "|").map(String.init), !queries.isEmpty {
            Task {
                for query in queries {
                    model.draft = query; submit(config)
                    print("QA_SEARCH_BEGIN \(query) sources=\(model.total)")
                    try? await Task.sleep(for: .seconds(2))
                    while model.busy { try? await Task.sleep(for: .milliseconds(500)) }
                    print("QA_SEARCH_END \(query) completed=\(model.completed) results=\(model.videoCount) failures=\(model.failures.count)")
                    try? await Task.sleep(for: .seconds(5))
                }
                print("QA_SEARCHES_DONE")
            }
            return
        }
        guard let text = UserDefaults.standard.string(forKey: "qaQuery") else { return }
        model.draft = text; submit(config)
        // `-qaAbandonAfter <s> -qaAbandonDetails "key,key"` leaves the search after s seconds, as opening a result does,
        // then times each source's detail: the rig for plugin calls that outlive a search the viewer left.
        let abandonAfter = UserDefaults.standard.double(forKey: "qaAbandonAfter")
        if abandonAfter > 0 {
            let keys = (UserDefaults.standard.string(forKey: "qaAbandonDetails") ?? "").split(separator: ",").map(String.init)
            Task {
                try? await Task.sleep(for: .seconds(abandonAfter))
                print("QA_ABANDON leave completed=\(model.completed) total=\(model.total)")
                model.suspend()
                await withTaskGroup(of: Void.self) { group in
                    for key in keys {
                        guard let site = config.sites.first(where: { $0.key == key }) else { continue }
                        group.addTask {
                            let began = ContinuousClock.now
                            do {
                                let video = try await CatalogClient(site: site, origin: config.origin, http: HTTPClient(), jarURL: config.spiderURL).detail("qa-1")
                                print("QA_ABANDON_DETAIL \(key) ok elapsed=\(began.duration(to: .now)) name=\(video.name)")
                            } catch {
                                print("QA_ABANDON_DETAIL \(key) failed elapsed=\(began.duration(to: .now)) error=\(error)")
                            }
                        }
                    }
                }
                print("QA_ABANDON_DONE")
            }
        }
        // `-qaSearchSources 1` opens Sources to Search over the results.
        // A moment later: on tvOS a sheet asked for while the search is starting never showed.
        if UserDefaults.standard.bool(forKey: "qaSearchSources") {
            Task { try? await Task.sleep(for: .seconds(2)); editingSearchSources = true }
        }
        // `-qaSearchFailures 1` opens Unavailable Sources once the search has finished.
        if UserDefaults.standard.bool(forKey: "qaSearchFailures") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                while model.busy { try? await Task.sleep(for: .milliseconds(500)) }
                showFailures = true
            }
        }
    }
    #endif

    /// The search field is the system's, so the bar below it waits for a search.
    private var showsHeader: Bool { !model.keyword.isEmpty }

    private var searchResults: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                if let config = store.subscription, !model.keyword.isEmpty {
                    searchHeader(config).padding(.horizontal, -Layout.gutter)
                }
                #endif
                if let config = store.subscription {
                    if model.keyword.isEmpty {
                        #if os(tvOS)
                        // Recent searches are on the keyboard's screen, with the suggestions.
                        Text(L10n.text("Search all available sources in your subscription.")).font(.body).foregroundStyle(.secondary)
                            .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                        #else
                        idle.frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                        #endif
                    }
                    else {
                        // Once per update: it checks every result's title against the keyword.
                        let display = displayed
                        if model.total == 0 {
                            if !model.paused.isEmpty {
                                // Every source was left out because it is failing: say so and offer the
                                // same retry as the no-results state, instead of claiming the device has
                                // no searchable sources at all (#2864).
                                EmptyResults(symbol: "wifi.exclamationmark",
                                             title: L10n.text("All Sources Paused"),
                                             message: L10n.text("All sources are paused after repeated failures, so nothing was searched."),
                                             hasActions: true) {
                                    Button(L10n.text("Retry failed sources")) { model.resume(config: config, retryFailures: true) }
                                        .controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else if store.searchSources.isLimited {
                                EmptyResults(symbol: "checklist", title: L10n.text("None of the sources you chose can be searched."), hasActions: true) {
                                    Button(L10n.text("Sources to Search")) { editingSearchSources = true }.controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else {
                                EmptyResults(symbol: "magnifyingglass", title: L10n.text("No searchable sources are available on this device."))
                            }
                        } else if display.cards.isEmpty {
                            if model.busy {
                                VStack(spacing: 18) {
                                    ProgressView()
                                    Text(L10n.text("Searching for “%@”…", model.keyword)).font(.title3.weight(.semibold))
                                    Text(L10n.text("Results appear as each source responds.")).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity).padding(.vertical, 70)
                            } else if exactTitles, display.others > 0 {
                                EmptyResults(symbol: "text.magnifyingglass",
                                             title: L10n.text("No Exact Matches"),
                                             message: L10n.text("No result is titled exactly “%@”. Aliases and titles in another language are hidden while exact titles are on.", model.keyword),
                                             hasActions: true) {
                                    Button(L10n.text("Show All Results")) { othersShownFor = model.keyword }
                                        .controlButton(prominent: true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 420)
                            } else {
                                emptyResults(config)
                            }
                        } else {
                            LazyVGrid(columns: resultColumns,
                                      spacing: listed ? Layout.gridSpacing : Layout.gridRowSpacing) {
                                resultLinks(display.cards, config)
                            }.scrollTargetLayout()
                            .levelsPosterTitles(allowsFullTitles: true)
                            .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
                            // A single row of results leaves nothing under the right of the rows above; as a section the
                            // remote still moves Down onto it (#481).
                            .tvFocusSection()
                            // Scrolling the end into view asks for the next page; while it stays in view each new page asks again.
                            if display.others > 0 {
                                // The sources have started answering with other titles: their further pages wait with them.
                                // A focus section of its own: the results above are one, and without this the remote
                                // has nowhere to move to when the results are folded (#2163).
                                Group {
                                    Button { othersShownFor = model.keyword } label: {
                                        searchActionLabel(L10n.text("Show %lld Other Results", display.others), symbol: "ellipsis")
                                    }
                                    .searchAction()
                                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .accessibilityIdentifier("search.showOthers")
                                }
                                .tvFocusSection()
                            } else if model.canLoadMore(model.selectedSource) || model.loadingMore {
                                Group {
                                    #if !os(tvOS)
                                    if endPaging == .pausedAfterJump && !model.loadingMore {
                                        // Re-enable ordinary paging without needing a manual drag.
                                        Button(L10n.text("Load More")) {
                                            endPaging = .automatic
                                            model.loadMore(model.selectedSource, config: config)
                                        }
                                        .searchAction()
                                        .accessibilityIdentifier("search.loadMoreAfterJump")
                                    } else {
                                        ProgressView()
                                    }
                                    #else
                                    ProgressView()
                                    #endif
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 24)
                                .onScrolledIntoView(threshold: 0.2) { visible in
                                    endVisible = visible
                                    if shouldAutomaticallyLoadMore(footerVisible: visible) { model.loadMore(model.selectedSource, config: config) }
                                }
                                .onChange(of: model.loadingMore) { _, loading in
                                    if !loading, shouldAutomaticallyLoadMore(footerVisible: endVisible) { model.loadMore(model.selectedSource, config: config) }
                                }
                                #if !os(tvOS)
                                .onDisappear { endVisible = false }
                                #endif
                            }
                        }
                    }
                } else {
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("No Sources Yet"), message: L10n.text("Add a TVBox subscription in Settings."),
                                 action: L10n.text("Settings"), actionSymbol: "gearshape") { store.section = .settings }
                }
            }
            #if os(iOS)
            .padding(.vertical, Layout.gutter).frame(maxWidth: .infinity)
            #else
            .pageContainer()
            #endif
        }
        .onChange(of: store.sourceOrder.revision, initial: true) { _, _ in
            guard let config = store.subscription else { return }
            let previous = cardCache.value.cards
            guard model.refreshSourceOrder(config: config), model.selectedSource == nil else { return }
            // At the top, show the new first card. Further down, keep the card the viewer was reading.
            if model.scrollID == previous.first?.id {
                model.scrollID = displayed.cards.first?.id
            } else if merged, let id = model.scrollID, let card = previous.first(where: { $0.id == id }) {
                // A work's id takes the first year seen, which can change when another source leads.
                let cards = displayed.cards
                guard !cards.contains(where: { $0.id == id }) else { return }
                let copies = Set(card.posters.map(\.id))
                // In Best Copy Only the copy that used to lead may now be hidden.
                let works = bestCopyOnly ? SearchCard.cards(posters, merged: true, sourceRank: [:], memo: cardCache.works) : cards
                let replacement = works.first { work in work.posters.contains { copies.contains($0.id) } }
                model.scrollID = cards.first { $0.id == replacement?.id }?.id
            }
        }
        #if os(iOS)
        .modifier(GridScrollMargins())
        #endif
    }

    /// Separates "nothing matched" from "most sources never answered" so the empty state does not blame the keyword.
    private func emptyResults(_ config: Subscription) -> some View {
        let mostlyFailed = model.failures.count * 2 > model.completed
        let canRetry = !model.failures.isEmpty || !model.paused.isEmpty
        return EmptyResults(symbol: mostlyFailed ? "wifi.exclamationmark" : "magnifyingglass",
                            title: L10n.text(mostlyFailed ? "Most Sources Unavailable" : "No Videos"),
                            message: mostlyFailed
                                ? L10n.text("%lld of %lld sources didn't respond, so results may be incomplete.", model.failures.count, model.total)
                                : L10n.text("Try another keyword."),
                            hasActions: canRetry) {
            if canRetry {
                Button(L10n.text("Retry failed sources")) { model.resume(config: config, retryFailures: true) }
                    .controlButton(prominent: true)
                Button(L10n.text("Show Details")) { showFailures = true }.controlButton()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 420)
    }

    #if os(tvOS)
    /// Drawn as a text field showing the draft; selecting it opens `searchEntry`.
    private var searchField: some View {
        Button { entering = true } label: {
            Label {
                Text(model.draft.isEmpty ? L10n.text("Search videos") : model.draft)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(model.draft.isEmpty ? 0.6 : 1)
            } icon: { Image(systemName: "magnifyingglass") }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Keeps its size on focus (it turns white): grown, the full-width field covered the sidebar button.
        .glassPill(lift: 1)
        .accessibilityLabel(L10n.text("Search videos"))
        .accessibilityValue(model.draft)
        .accessibilityIdentifier("search.field")
    }

    /// The system search keyboard, full screen: past searches and suggested titles under it, then the button that
    /// runs the search and closes it. Back closes it without searching.
    private var searchEntry: some View {
        @Bindable var model = model
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // Editing, dictation and search completions only update the draft. The remote
                    // needs an explicit, focusable submit action before starting expensive plugins.
                    if let config = store.subscription {
                        let query = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !query.isEmpty, query != model.keyword {
                            SearchQueryButton(query: query) { submit(config) }.accessibilityIdentifier("search.submit")
                        }
                    }
                    idle.frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }.pageContainer()
            }
            .searchable(text: $model.draft, prompt: Text(L10n.text("Search videos")))
            .searchFieldWidth()
            .searchSuggestions {
                // Past searches first, then titles for what is typed: a remote spells "xyj" and picks 西游记, as on
                // FongMi's TV search. A completion only fills the field; the Search button below still starts the search.
                let past = Array(history.filter { model.draft.isEmpty || $0.localizedCaseInsensitiveContains(model.draft) }.prefix(6))
                ForEach(past + (model.draft.isEmpty ? trending : suggested).filter { !past.contains($0) }, id: \.self) { query in
                    Text(query).searchCompletion(query)
                }
            }
            .task(id: model.draft) { await suggest(model.draft) }
            .onSearchSubmit { if let config = store.subscription { submit(config) } }
            .screenBackdrop()
        }
    }
    #endif

    private func searchHeader(_ config: Subscription, jumpToResultsEnd: (() -> Void)? = nil, jumpToResultsTop: (() -> Void)? = nil) -> some View {
        @Bindable var model = model
        // Worked out once per pass, not once per use below: it walks every source of the subscription (#3961).
        #if os(tvOS)
        let chipItems = chipItems
        #else
        let chipItems = usesSourceSidebar ? [] : self.chipItems
        #endif
        return VStack(alignment: .leading, spacing: 14) {
            if !model.keyword.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        searchSummary
                        Spacer(minLength: 16)
                        searchActions(config, trailing: true)
                        #if !os(tvOS)
                        resultEndButton(jumpToResultsEnd, jumpToTop: jumpToResultsTop)
                        #endif
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        #if os(tvOS)
                        searchSummary
                        #else
                        HStack(spacing: 8) {
                            searchSummary
                            Spacer(minLength: 0)
                            resultEndButton(jumpToResultsEnd, jumpToTop: jumpToResultsTop)
                        }
                        #endif
                        // The row itself can be wider than a small phone in English while a search runs (scope,
                        // view options, Stop, the unavailable pill): it scrolls sideways instead of widening the
                        // whole header past the screen and clipping both edges (#7042).
                        #if os(iOS)
                        ScrollView(.horizontal, showsIndicators: false) {
                            searchActions(config, trailing: false)
                        }
                        #else
                        searchActions(config, trailing: false)
                        #endif
                    }
                }
                #if os(tvOS)
                // Stop and the unavailable sources sit at the row's far end, out of line with the suggestions above and
                // the source chips below, so the remote passed them by. As a section, moving onto the row lands on them.
                .focusSection()
                #endif
                if let scope = model.scope {
                    HStack(spacing: 12) {
                        Text(L10n.text("Asking only %@", scope.title)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Button {
                            model.limit(to: nil)
                            resubmitAfterScopeChange()
                        } label: { searchActionLabel(L10n.text("Search Every Source"), symbol: "magnifyingglass") }
                        .searchAction()
                        .fixedSize()
                        .accessibilityIdentifier("search.scope.clear")
                    }
                }
                if let message = model.resultLimitMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                if let aiError, aiError.keyword == model.keyword {
                    Text(aiError.message).font(.footnote).foregroundStyle(Brand.rose).fixedSize(horizontal: false, vertical: true)
                }
                if model.busy {
                    SearchActivityList(origin: config.origin, sources: model.activeSources, waiting: model.waitingSources, completed: model.completed, total: model.total, runStart: model.runStart,
                                       showsSources: showsActivity)
                        .transition(.opacity)
                }
                if bySource, chipItems.count > 1 {
                    #if os(tvOS)
                    ChipRow {
                        // One chip per source still being asked: with several hundred sources a plain stack built every chip
                        // each time sources answered (#6235), so only the ones on screen are. The remote moving along the
                        // row scrolls it, and the next chips are built as they come into view. A lazy stack takes all the
                        // height offered, so it keeps the chips' own.
                        LazyHStack(spacing: 8) {
                            ForEach(chipItems) { item in
                                Chip(title: item.count.map { "\(ContentText.display(item.name)) · \($0)" } ?? ContentText.display(item.name), selected: (model.selectedSource ?? "") == item.id,
                                     mark: item.id == Bilibili.siteKey, dot: item.dot,
                                     subtitle: item.subscription.map { EpisodeFileInfo.Detail(text: $0) }) {
                                    model.select(item.id.isEmpty ? nil : item.id)
                                }
                                .focused($focusedChip, equals: item.id)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    // The chips sit at the left, under the field and the summary row's far end: as a section, Down
                    // from anywhere above lands on them (#481).
                    .focusSection()
                    #else
                    if !usesSourceSidebar {
                        searchSourceStrip(chipItems, config, vertical: false)
                    }
                    #endif
                }
            }
        }
        // Leading inside the column: with no source chips (by title) and no progress list (stopped), nothing else
        // spans it, and the summary and its buttons drifted to the middle.
        .frame(maxWidth: model.keyword.isEmpty ? 760 : Layout.maxWidth - Layout.gutter * 2, alignment: .leading)
        .frame(maxWidth: .infinity)
        #if os(iOS)
        // Right under the search bar, which has its own margin.
        .padding(.horizontal, Layout.gutter).padding(.top, 6).padding(.bottom, 12)
        #elseif os(macOS)
        .padding(.horizontal, Layout.gutter).padding(.vertical, 10)
        #else
        .padding(.horizontal, Layout.gutter).padding(.vertical, 16)
        #endif
    }

    #if !os(tvOS)
    /// Resumes the search once this page is on screen, suspends it once it is covered, after the update that said so.
    /// Done inside it, on iPad with the sidebar open each redrew the header, which had the page come and go again within
    /// the same update, for ever: opening a result of a chosen source while the search ran froze the app (#10222, #10224).
    private func followVisibility() {
        Task { @MainActor in
            if pageVisible {
                model.page = pageID
                if let config = store.subscription { model.resumeSuspended(config: config) }
            } else {
                endVisible = false
                if model.page == pageID { model.suspend() }
            }
        }
    }

    /// Jumping to the end is offered where getting there takes many swipes (#7898).
    private static let manySources = 12, manyResults = 60

    /// The results as they are, or with the sources in a column on their left (#4152) when that was chosen.
    @ViewBuilder private func besideSourceColumn(_ results: some View) -> some View {
        if usesSourceSidebar, showsHeader, let config = store.subscription, case let items = chipItems, items.count > 1 {
            HStack(spacing: 0) {
                searchSourceStrip(items, config, vertical: true, compact: compactSourceSidebar)
                    .frame(width: compactSourceSidebar ? 116 : 220)
                    .padding(.leading, compactSourceSidebar ? 6 : Layout.gutter)
                Divider()
                results
            }
        } else {
            results
        }
    }

    /// Both layouts use the same filtered, ordered items, selection and context actions.
    private func searchSourceStrip(_ items: [SearchSourceItem], _ config: Subscription, vertical: Bool, compact: Bool = false) -> some View {
        let sites = Dictionary(items.compactMap { item in item.site.map { (item.id, $0) } }) { first, _ in first }
        let titles = (leave: L10n.text("Don't Search This Source"), choose: L10n.text("Sources to Search"))
        // Separate holders so an old layout disappearing cannot release a new layout's scrolling hold.
        let holder = vertical ? "sidebarChips" : "chips"
        return SourceStrip(items: items.map { .init(id: $0.id, name: $0.name, count: $0.count, dot: $0.dot, detail: $0.subscription) },
                           selection: model.selectedSource ?? "",
                           select: { id in model.select(id.isEmpty ? nil : id) },
                           actions: { id in AnyView(chipActions(sites[id], config, titles: titles)) },
                           skipsUnchangedChips: true, offersEndJump: !vertical && items.count > Self.manySources,
                           vertical: vertical, compactVertical: compact)
            .holdsSearchUpdates(model, as: holder)
            .onDisappear { model.holdUpdates(false, for: holder) }
    }
    #endif

    private var searchSummary: some View {
        // A spinner has no text baseline, so it centers on the row; only the two labels share a baseline.
        HStack(alignment: .center, spacing: 12) {
            #if !os(iOS)
            if model.busy { ProgressView().appControlSize(.small) }
            #endif
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // What the page shows: one per work across every source (`SearchCard`).
                Text(L10n.text("%lld results", merged || exactTitles ? displayed.cards.count : model.videoCount)).font(.headline).foregroundStyle(.primary)
                Text(summaryDetail)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Failed sources count as "completed", so once the search ends report how many actually answered.
    private var summaryDetail: String {
        if model.stopped { return L10n.text("Search paused") }
        if model.busy || model.failures.isEmpty { return L10n.text("Searched %lld of %lld sources", model.completed, model.total) }
        return L10n.text("%lld of %lld sources responded", model.completed - model.failures.count, model.total)
    }

    /// Always one row. Stacking them here let the summary keep them beside it on a phone, as a lopsided
    /// column; too narrow a row now moves the whole row under the summary instead.
    ///
    /// The steady buttons come first, then the ones a search turns on and off. Right-aligned beside the summary on the
    /// Mac and iPad, the steady ones go last instead and keep the row's trailing edge, so a search that starts or stops
    /// doesn't slide them sideways under the pointer (#5735). iPhone and Apple TV keep the steady ones first.
    private func searchActions(_ config: Subscription, trailing: Bool) -> some View {
        HStack(spacing: 8) {
            if trailing && Self.steadyActionsLast {
                searchMomentaryActions(config)
                searchSteadyActions(config)
            } else {
                searchSteadyActions(config)
                searchMomentaryActions(config)
            }
        }
        .fixedSize()
    }

    #if !os(tvOS)
    /// Keep the direct jumps visible even on a narrow phone whose other search actions scroll horizontally.
    /// The way back up sits beside the way down once the results have scrolled past the first card (#11877):
    /// after jumping to the bottom there was no way back but swiping through every result.
    @ViewBuilder private func resultEndButton(_ action: (() -> Void)?, jumpToTop: (() -> Void)?) -> some View {
        if let action, displayed.cards.count > Self.manyResults {
            HStack(spacing: 8) {
                if let jumpToTop, let scrollID = model.scrollID, scrollID != displayed.cards.first?.id {
                    Button(action: jumpToTop) {
                        Image(systemName: "arrow.up.to.line")
                            .font(.footnote.weight(.semibold))
                    }
                    .searchAction()
                    .accessibilityLabel(L10n.text("Back to Top"))
                    .help(L10n.text("Back to Top"))
                    .accessibilityIdentifier("search.jumpToTop")
                    .padding(.vertical, -10)
                }
                Button(action: action) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.footnote.weight(.semibold))
                }
                .searchAction()
                .accessibilityLabel(L10n.text("Jump to Bottom"))
                .help(L10n.text("Jump to Bottom"))
                .accessibilityIdentifier("search.jumpToBottom")
                // The row keeps the height of its text.
                .padding(.vertical, -10)
            }
        }
    }
    #endif

    /// Where a pointer clicks the row (#5735): the Mac and iPad.
    private static var steadyActionsLast: Bool {
        #if os(macOS)
        true
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// ✨ AI Sort, one toggle: tap to have the model order the cards, tap again for the sources' own order. Its
    /// title never changes, so the row beside the summary doesn't jump while it works; the symbol shows the state.
    private var aiSortButton: some View {
        let working = aiTask != nil
        return Button {
            if working { aiTask?.cancel(); aiTask = nil }
            else if aiSorted { withAnimation(.smooth(duration: 0.45)) { aiRanking = nil } }
            else { startAISort() }
        } label: {
            HStack(spacing: Self.aiSymbolSpacing) {
                Group {
                    if working { ProgressView().appControlSize(.small) }
                    else { Image(systemName: "sparkles").font(.footnote.weight(.semibold)) }
                }
                // One width for the spinner and the symbol, so the title stays put.
                .frame(width: Self.aiSymbolWidth)
                Text(L10n.text("AI Sort"))
            }
        }
        .searchAction(selected: aiSorted)
        .accessibilityAddTraits(aiSorted ? .isSelected : [])
        .accessibilityIdentifier("search.aiSort")
    }

    #if os(tvOS)
    private static let aiSymbolWidth: CGFloat = 36, aiSymbolSpacing: CGFloat = 8
    #else
    private static let aiSymbolWidth: CGFloat = 18, aiSymbolSpacing: CGFloat = 5
    #endif

    /// A source chip's menu: leave the source out of this and later searches (`SearchSources`). The words on screen
    /// run again without it, so its cards leave the page with it (#6705).
    @ViewBuilder private func chipActions(_ site: Site?, _ config: Subscription, titles: (leave: String, choose: String)) -> some View {
        if let site {
            Button {
                store.searchSources.set([site], origin: config.origin, included: false)
                resubmitAfterScopeChange()
            } label: {
                Label(titles.leave, systemImage: "minus.circle")
            }
            Button { editingSearchSources = true } label: { Label(titles.choose, systemImage: "checklist") }
        }
    }

    /// By title drops a picked source: its chip isn't on the page any more.
    private func showBySource(_ on: Bool) {
        // Every card changes, so there's nothing to animate from: animating hundreds of them in and out lagged.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            bySource = on
            if !on { model.select(nil) }
        }
    }

    /// Asks the assistant's model to order the cards on the page; cards arriving later go after them. The order
    /// starts from the cards on show, exactly what the viewer asked to have sorted.
    private func startAISort() {
        let keyword = model.keyword, scope = aiScope
        let cards = displayed.cards
        aiError = nil
        aiTask = Task {
            do {
                let ranking = try await SearchAISort.rank(keyword: keyword, cards: cards)
                if !Task.isCancelled { withAnimation(.smooth(duration: 0.45)) { aiRanking = (keyword, scope, ranking) } }
            } catch {
                if !Task.isCancelled, !(error is CancellationError), (error as? AgentFailure)?.kind != .cancelled {
                    aiError = (keyword, (error as? AgentFailure)?.message ?? error.localizedDescription)
                }
            }
            if !Task.isCancelled { aiTask = nil }
        }
    }

    /// tvOS pills lead with a symbol, as the search pill does; elsewhere the title stands alone.
    @ViewBuilder private func searchActionLabel(_ title: String, symbol: String) -> some View {
        #if os(tvOS)
        Label(title, systemImage: symbol)
        #else
        Text(title)
        #endif
    }

    /// The buttons that come and go while a search runs: Stop while it runs, Continue when it stopped short, AI Sort
    /// once answers are in, and the count of sources that didn't answer.
    @ViewBuilder private func searchMomentaryActions(_ config: Subscription) -> some View {
        if model.busy {
            Button { model.stop() } label: { searchActionLabel(L10n.text("Stop"), symbol: "stop.fill") }.searchAction()
            let title = L10n.text(showsActivity ? "Hide Details" : "Show Details")
            Button { withAnimation(.smooth(duration: 0.25)) { showsActivity.toggle() } } label: {
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                    .rotationEffect(.degrees(showsActivity ? 180 : 0))
            }
            .searchAction()
            .accessibilityLabel(title).help(title)
        } else if model.completed < model.total {
            Button { model.resume(config: config) } label: { searchActionLabel(L10n.text("Continue search"), symbol: "arrow.clockwise") }.searchAction()
        }
        // Once the sources have answered: sorting half the answers would leave the rest out of order.
        // In every view of the results (by title, by source, one source): the row keeps the same buttons, so the
        // header doesn't change height as the view does.
        if SearchAISort.isAvailable, model.total > 0, !model.busy || aiTask != nil {
            aiSortButton
        }
        if !model.failures.isEmpty || !model.paused.isEmpty {
            Button { showFailures = true } label: {
                Label {
                    Text(L10n.text("%lld unavailable", model.failures.count + model.paused.count))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Brand.amber)
                }
            }.searchAction()
        }
    }

    /// The buttons a search always shows: which sources it asks and how the results are drawn — on the TV, its two
    /// toggles instead of the view options.
    @ViewBuilder private func searchSteadyActions(_ config: Subscription) -> some View {
        #if !os(tvOS)
        limitedSourcesButton
        viewOptions
        #else
        // The TV has no list layout: its view choice is this one toggle.
        Button { showBySource(!bySource) } label: { searchActionLabel(L10n.text("By Source"), symbol: "square.stack") }
            .searchAction(selected: bySource)
            .accessibilityAddTraits(bySource ? .isSelected : [])
        Button { exactTitles.toggle() } label: { searchActionLabel(L10n.text("Exact Titles"), symbol: "text.magnifyingglass") }
            .searchAction(selected: exactTitles)
            .accessibilityAddTraits(exactTitles ? .isSelected : [])
        Button { sortsByQuality.toggle() } label: { searchActionLabel(L10n.text("Sort by Quality"), symbol: "arrow.up.arrow.down") }
            .searchAction(selected: sortsByQuality)
            .accessibilityAddTraits(sortsByQuality ? .isSelected : [])
        if merged {
            Button { bestCopyOnly.toggle() } label: { searchActionLabel(L10n.text("Best Copy Only"), symbol: "sparkles") }
                .searchAction(selected: bestCopyOnly)
                .accessibilityAddTraits(bestCopyOnly ? .isSelected : [])
        }
        Button { editingSearchSources = true } label: { searchActionLabel(L10n.text("Sources to Search"), symbol: "checklist") }
            .searchAction(selected: store.searchSources.isLimited)
        #endif
        // #3307: a chosen chip usually only filters the results while every source is asked anyway. This makes
        // the choice the whole search — a page of a few hundred answers in the time of one. Searching again at
        // once applies it; the restriction persists, and every source comes back with one tap of the button.
        // #3400: a funnel that was disabled until a chip was picked looked broken and gave no hint how to filter.
        // Make it a menu that picks the source itself: choose one to ask only that source, or All Sources to ask
        // everyone again. The chip strip stays as the quick filter over the results already on the page.
        // Its own view, redrawn only when its list or its tick changes (#3759, #3570).
        // Pass the same owner already resolved for the chips through to both menu implementations. Its name
        // belongs to this source's ID and provenance, not another source that happens to share its name.
        SearchScopeMenu(sources: sourceItems.filter { !$0.id.isEmpty }.map {
            .init(id: $0.id, name: $0.name, subscription: $0.subscription)
        },
                        chosen: restrictsToSource ? model.selectedSource : nil) { id in
            model.select(id)
            restrictsToSource = id != nil
            // A running search of the same words went on asking every source: the choice only filtered it.
            if model.busy { model.stop() }
            submit(config)
        }
        .equatable()
    }

    #if !os(tvOS)
    /// Lit while Sources to Search leaves sources out (a whitelist or a blacklist), as the TV's Sources to Search pill
    /// is; it opens the same page. It took the place of a line under the summary that said so with a Change link
    /// (owner, 12-14). With every source searched there's nothing to tell, so it isn't drawn: Sources to Search stays
    /// in View Options and in a source chip's menu.
    @ViewBuilder private var limitedSourcesButton: some View {
        if store.searchSources.isLimited {
            let title = L10n.text("Search is limited to the sources you chose.")
            Button { editingSearchSources = true } label: {
                MenuIcon.image("checklist")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 16)
            }
            .searchAction(selected: true)
            .accessibilityLabel(L10n.text("Sources to Search"))
            .accessibilityValue(title)
            .help(title)
            .accessibilityIdentifier("search.sources.limited")
        }
    }

    /// View Options, as in Files and Photos: grid or list, and one card per work or each source's own results.
    /// Its own equatable view so incoming search results don't rebuild an open menu and jump it back to the top (#10944).
    private var viewOptions: some View {
        SearchViewOptionsMenu(
            showsList: showsList,
            bySource: bySource,
            canShowSourceSidebar: canShowSourceSidebar,
            sourcesOnLeft: sourcesOnLeft,
            exactTitles: exactTitles,
            sortsByQuality: sortsByQuality,
            merged: merged,
            bestCopyOnly: bestCopyOnly,
            setShowsList: { list in withAnimation(.smooth(duration: 0.35)) { showsList = list } },
            setBySource: showBySource,
            setSourcesOnLeft: { sourcesOnLeft = $0 },
            setExactTitles: { exactTitles = $0 },
            setSortsByQuality: { sortsByQuality = $0 },
            setBestCopyOnly: { bestCopyOnly = $0 },
            openSearchSources: { editingSearchSources = true }
        )
        .equatable()
    }
    #endif

    @ViewBuilder private func resultLinks(_ cards: [SearchCard], _ config: Subscription) -> some View {
        ForEach(cards) { card in
            RouteLink {
                // A work several sources have opens the list of them; a single copy opens as before.
                if card.posters.count > 1 {
                    SearchWorkSourcesView(card: card, config: config, owners: ownersCache.owners(store)).onAppear { rememberQuery() }
                } else {
                    CatalogDestination(video: card.best.video, client: CatalogClient(site: card.best.site, origin: config.origin, jarURL: config.spiderURL))
                        .onAppear { rememberQuery() }
                }
            } label: {
                if listed { searchRow(card) } else { searchPoster(card) }
            }
            .cardButton().id(card.id)
        }
    }

    private var listed: Bool {
        #if os(tvOS)
        false
        #else
        showsList
        #endif
    }

    private var resultColumns: [GridItem] {
        #if !os(tvOS)
        // An opt-in phone sidebar takes a portion of the width. A flexible column lets list rows and wide
        // posters fit the remaining space instead of forcing their usual adaptive minimums past the edge.
        if compactSourceSidebar, showsHeader, chipItems.count > 1 { return [GridItem(.flexible(minimum: 0), alignment: .top)] }
        #endif
        return listed ? Self.rowColumns : Layout.coverColumns(resultShape)
    }

    /// Rows side by side where they fit: one column on a phone, two or three on an iPad or a Mac window.
    private static let rowColumns = [GridItem(.adaptive(minimum: 320), spacing: Layout.gridSpacing, alignment: .top)]

    /// A small cover beside the whole title (up to three lines), what the source says of it, and the source.
    private func searchRow(_ card: SearchCard) -> some View {
        let video = card.best.video
        let detail = [card.year ?? video.year, video.category?.split(separator: ",").first.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: 64, height: 96)
                .overlay { PosterImage(url: card.cover.poster, headers: card.cover.posterHeaders) }
                .posterClip(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(3).multilineTextAlignment(.leading)
                if !video.remarks.isEmpty {
                    Text(video.remarks).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(card.caption(withYear: false)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                let kinds = card.mediaServers
                if !kinds.isEmpty { SearchMediaServerBadges(kinds: kinds) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        // A plain fill, not glass: a long list of results would otherwise draw a glass layer per row.
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func searchPoster(_ card: SearchCard) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let key = coverKey, listed = displayed.cards.count, covers = covers
            // On Apple TV, which has no list layout for results, a long title moves through its two lines while its
            // card has focus, so the whole of it can be read (#6807).
            PosterCard(name: card.title, poster: card.cover.poster, headers: card.cover.posterHeaders, remarks: card.best.video.remarks,
                       shape: resultShape, scrollsLongTitle: true) { aspect in covers.add(aspect, id: card.id, listed: listed, key: key) }
            Text(card.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).cardCaption()
            let kinds = card.mediaServers
            if !kinds.isEmpty { SearchMediaServerBadges(kinds: kinds).cardCaption() }
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: idleSpacing) {
            #if os(tvOS)
            Text(L10n.text("Search all available sources in your subscription.")).font(.body).foregroundStyle(.secondary)
            if !history.isEmpty {
                HStack {
                    Text(L10n.text("Recent Searches")).font(.headline)
                    Spacer()
                    Button(L10n.text("Clear")) { historyData = Data() }.controlButton()
                }
            }
            #else
            let typed = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                // Past searches that hold what is typed, then the titles it may be: "xyj" offers 西游记 (#1737, #2263).
                let past = Array(history.filter { $0.localizedCaseInsensitiveContains(typed) }.prefix(4))
                let titles = suggested.filter { !past.contains($0) }
                if !past.isEmpty || !titles.isEmpty {
                    queryList(past.map { ($0, "clock.arrow.circlepath") } + titles.map { ($0, "magnifyingglass") }, removable: false)
                }
            } else {
                // Which sources a search asks could only be chosen once results were on the page, so with
                // many sources the first search was always the slow one (#6589). Offer it here, before one.
                Button { editingSearchSources = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "checklist").font(.body).foregroundStyle(.secondary).frame(width: 24)
                        Text(L10n.text("Sources to Search")).font(.body)
                        Spacer(minLength: 0)
                        Text(store.searchSources.isLimited ? L10n.text("Limited") : L10n.text("All Sources"))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 18).frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                // Not while the chart is turned off: its "Show Trending Searches" row stands in its place, and the chart
                // isn't fetched then, so after a relaunch this placeholder came up above that row while the same
                // page right after hiding the chart showed the row alone (#4061).
                if history.isEmpty && trending.isEmpty && !trendingOff {
                    VStack(spacing: 14) {
                        Image(systemName: "magnifyingglass").font(.system(size: 44, weight: .light)).foregroundStyle(.tertiary)
                        Text(L10n.text("Search all available sources in your subscription.")).font(.title3.weight(.medium)).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding(.top, 80)
                }
                if !history.isEmpty {
                    HStack {
                        Text(L10n.text("Recent Searches")).font(.title3.weight(.bold))
                        Spacer()
                        Button(L10n.text("Clear")) { historyData = Data() }.buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(minHeight: 44)
                    }
                    historyQueries
                }
                // What people are watching now (#1110), under the viewer's own searches. The viewer can turn it
                // off here and ask for it back in the same place (#3556).
                if !trendingOff, !trending.isEmpty {
                    HStack {
                        Text(L10n.text("Trending Searches")).font(.title3.weight(.bold))
                        Spacer()
                        Button { trendingOff = true } label: { Image(systemName: "eye.slash") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).frame(minHeight: 44).padding(.leading, 12)
                            .accessibilityLabel(L10n.text("Hide Trending Searches"))
                    }
                    .padding(.top, history.isEmpty ? 0 : 16)
                    trendingQueries
                }
                if trendingOff {
                    Button {
                        trendingOff = false
                        // The chart was never fetched while it was hidden, and coming back here doesn't change the
                        // draft, so the task that loads it doesn't run again. Ask for it here, or the row shows
                        // nothing underneath it.
                        if trending.isEmpty { Task { trending = await SearchSuggestions.trending() } }
                    } label: { Label(L10n.text("Show Trending Searches"), systemImage: "eye") }
                        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, history.isEmpty ? 0 : 16)
                }
            }
            #endif
        }
    }

    #if !os(tvOS)
    /// The idle chart fits more ranked titles on a phone or iPad (#4392). A narrow column or accessibility
    /// text size keeps the original one-column list; typed suggestions always use that list.
    @ViewBuilder private var trendingQueries: some View {
        let items = trending.enumerated().map { (index, title) in (title, "\(index + 1).circle") }
        #if os(iOS)
        Group {
            if trending.count >= 6, idleQueryWidth >= 320, !idleQueryTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 0) {
                    ForEach(Array(trending.enumerated()), id: \.offset) { index, title in
                        Button { useHistory(title) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "\(index + 1).circle")
                                    .font(.body).foregroundStyle(.secondary).frame(width: 22)
                                    .accessibilityHidden(true)
                                Text(title).font(.body).lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "\(index + 1). \(title)"))
                    }
                }
                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else {
                queryList(items, removable: false)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { idleQueryWidth = $0 }
        #else
        queryList(items, removable: false)
        #endif
    }

    /// Past searches in the chart's two columns (#10662), under the same conditions: at least six of them, a
    /// column wide enough for two, and no accessibility text size. Fewer, narrower or larger keeps the list,
    /// where each row also carries the arrow that fills the field instead of searching. A two-column row keeps
    /// its remove button; tapping the row itself searches, as a chart row does.
    @ViewBuilder private var historyQueries: some View {
        #if os(iOS)
        Group {
            if history.count >= 6, idleQueryWidth >= 320, !idleQueryTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 0) {
                    ForEach(history, id: \.self) { item in
                        HStack(spacing: 0) {
                            Button { useHistory(item) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.body).foregroundStyle(.secondary).frame(width: 22)
                                        .accessibilityHidden(true)
                                    Text(item).font(.body).lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .padding(.leading, 10).padding(.vertical, 6)
                                .frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { removeSearch(item) } label: {
                                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                    .frame(width: 32, height: 48)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("Remove"))
                        }
                    }
                }
                .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            } else {
                queryList(history.map { ($0, "clock.arrow.circlepath") }, removable: true)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { idleQueryWidth = $0 }
        #else
        queryList(history.map { ($0, "clock.arrow.circlepath") }, removable: true)
        #endif
    }

    /// Searches to run with a tap: the recent ones (removable), suggestions, the chart.
    private func queryList(_ items: [(text: String, symbol: String)], removable: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.text) { index, item in
                HStack(spacing: 0) {
                    Button { useHistory(item.text) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.symbol).font(.body).foregroundStyle(.secondary).frame(width: 24)
                            Text(item.text).font(.body).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.leading, 18).padding(.trailing, removable ? 0 : 18).frame(minHeight: 48).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if removable {
                        Button { removeSearch(item.text) } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .frame(width: 36, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Remove"))
                        Button { useHistory(item.text) } label: {
                            Image(systemName: "arrow.up.left").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                .padding(.trailing, 18).frame(height: 48)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if index < items.count - 1 { Divider().padding(.leading, 56) }
            }
        }
        .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
    #endif

    private var idleSpacing: CGFloat {
        #if os(tvOS)
        22
        #else
        8
        #endif
    }

    private func pauseNote(_ site: Site) -> String {
        guard let until = store.subscription.flatMap({ SourceHealth.shared.pausedUntil(site, origin: $0.origin) }) else {
            return L10n.text("Skipped after repeated failures")
        }
        return L10n.text("Skipped after repeated failures; back in search at %@", until.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)))
    }

    private var failureDetails: some View {
        #if os(tvOS)
        tvFailureDetails
        #else
        let owners = ownersCache.owners(store)
        return NavigationStack {
            List {
                ForEach(model.failures) { result in
                    VStack(alignment: .leading, spacing: 6) {
                        let health = store.health(of: result.site)
                        HStack(spacing: 6) { Text(result.site.name).font(.headline); SourceHealthDot(status: health) }
                        if let owner = owners.shown(for: result.site) { Text(owner).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        Text(result.error ?? "").font(.caption).foregroundStyle(.secondary)
                        if health == .failing { Text(health.summary).font(.caption).foregroundStyle(Brand.rose) }
                    }
                }
                // Sources this search left out for failing; the retry below asks them too.
                ForEach(model.paused) { site in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) { Text(site.name).font(.headline); SourceHealthDot(status: .failing) }
                        if let owner = owners.shown(for: site) { Text(owner).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        Text(pauseNote(site)).font(.caption).foregroundStyle(Brand.rose)
                    }
                }
                // One tap takes the sources listed here out of Global Search, and asks the words on screen again
                // without them, rather than leaving the viewer to untick them one by one (#6284).
                Section {
                    Button { leaveOutUnavailableSources() } label: {
                        Label(L10n.text("Don't Search These Sources"), systemImage: "minus.circle")
                    }
                    .accessibilityIdentifier("search.failures.leaveOut")
                }
            }
            .screenTitle(L10n.text("Unavailable Sources"))
            .screenBackdrop()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { showFailures = false } }
                ToolbarItem(placement: .primaryAction) {
                    Button(L10n.text("Retry failed sources")) { retryFailedSources() }
                        .disabled(model.failures.isEmpty && model.paused.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 380)
        #endif
        #endif
    }

    /// Asks the sources that failed, and those left out for failing, again.
    private func retryFailedSources() {
        if let config = store.subscription { model.resume(config: config, retryFailures: true) }
        showFailures = false
    }

    #if os(tvOS)
    /// A failing source's row on Apple TV: whose it is (#7895), then why it is listed.
    private static func detail(_ owner: String?, _ note: String?) -> String? {
        let parts = [owner, note].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Unavailable Sources on the TV, laid out like Sources to Search: what happened and the two ways out on the left,
    /// the sources on the right under what went wrong with them, the most common reason first, so forty sources timing
    /// out read as one reason rather than the same line under every name. Every row takes focus: the List's rows were
    /// text only, focus had nowhere to go but the buttons, and the remote couldn't scroll past the first few (tg 36108).
    private var tvFailureDetails: some View {
        let groups = SearchFailureGroup.make(model.failures)
        let owners = ownersCache.owners(store)
        return SearchTVColumns {
            VStack(alignment: .leading, spacing: 16) {
                SearchTVHeading(symbol: "exclamationmark.triangle", title: L10n.text("Unavailable Sources"),
                                note: model.failures.isEmpty ? nil
                                    : L10n.text("%lld of %lld sources didn't respond, so results may be incomplete.",
                                                model.failures.count, model.total))
                VStack(alignment: .leading, spacing: 4) {
                    Button { retryFailedSources() } label: {
                        tvFailureAction(L10n.text("Retry failed sources"), symbol: "arrow.clockwise")
                    }
                    .glassRow()
                    .accessibilityIdentifier("search.failures.retry")
                    // One press takes every source listed out of Global Search and asks the words on screen again
                    // without them, rather than leaving the viewer to untick them one by one (#6284).
                    Button { leaveOutUnavailableSources() } label: {
                        tvFailureAction(L10n.text("Don't Search These Sources"), symbol: "minus.circle")
                    }
                    .glassRow()
                    .accessibilityIdentifier("search.failures.leaveOut")
                }
                // The buttons' text lines up with the column; their glass reaches into the gutter.
                .padding(.leading, -28)
                .padding(.top, 30)
            }
        } rows: {
            ForEach(groups) { group in
                tvFailureGroup(group.reason, count: group.results.count) {
                    ForEach(group.results) { result in
                        let health = store.health(of: result.site)
                        TVSettingsRowLabel(title: result.site.name, detail: Self.detail(owners.shown(for: result.site), health == .failing ? health.summary : nil)) {
                            SourceHealthDot(status: health)
                        }
                        .modifier(TVReadOnlyRow())
                    }
                }
            }
            // Sources this search left out for failing; Retry asks them too.
            if !model.paused.isEmpty {
                tvFailureGroup(L10n.text("Skipped after repeated failures"), count: model.paused.count) {
                    ForEach(model.paused) { site in
                        TVSettingsRowLabel(title: site.name, detail: Self.detail(owners.shown(for: site), pauseNote(site))) { SourceHealthDot(status: .failing) }
                            .modifier(TVReadOnlyRow())
                    }
                }
            }
        }
        .padding(.leading, 64)
        .padding(.trailing, 24)
        .frame(width: 1240, height: 800)
        .screenBackdrop()
    }

    private func tvFailureAction(_ title: String, symbol: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 26, weight: .semibold)).frame(width: 32)
            Text(title).font(.system(size: 27, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A reason and how many sources it took out, over their rows.
    private func tvFailureGroup<Rows: View>(_ reason: String, count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(reason).font(.system(size: 31, weight: .semibold)).lineLimit(2)
                Text(verbatim: "\(count)").font(.system(size: 24)).monospacedDigit().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, 28)
            .padding(.bottom, 8)
            rows()
        }
    }
    #endif

    /// Takes every source the sheet lists out of Global Search and asks the words on screen again: the fresh run
    /// reads the new scope through `leftOutOfSearch`, so the excluded sources neither answer nor show (#6284).
    private func leaveOutUnavailableSources() {
        guard let config = store.subscription else { return }
        store.searchSources.set(model.failures.map(\.site) + model.paused, origin: config.origin, included: false)
        showFailures = false
        resubmitAfterScopeChange()
    }

    private func useHistory(_ item: String) {
        model.draft = item
        if let config = store.subscription { submit(config) }
    }

    private func removeSearch(_ item: String) {
        historyData = (try? JSONEncoder().encode(history.filter { $0 != item })) ?? historyData
    }

    private func rememberQuery(_ query: String? = nil) {
        let keyword = query ?? model.keyword
        guard !keyword.isEmpty, Incognito.remembers else { return }
        historyData = (try? JSONEncoder().encode(Array(([keyword] + history.filter { $0 != keyword }).prefix(20)))) ?? Data()
    }

    /// A quarter second after typing stops, so a word spelled out key by key on the remote asks once; a newer draft
    /// cancels the wait and the answer.
    private func suggest(_ draft: String) async {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            suggested = []
            if trending.isEmpty, !trendingOff { trending = await SearchSuggestions.trending() }
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let titles = await SearchSuggestions.titles(for: typed)
        if !Task.isCancelled { suggested = titles }
    }

    private func submit(_ config: Subscription) {
        let keyword = model.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        rememberQuery(keyword)
        aiTask?.cancel(); aiTask = nil
        inputFocused = false
        #if os(tvOS)
        entering = false
        #else
        endPaging = .automatic
        #endif
        model.search(keyword, config: config) { [store] site in
            store.leftOutOfSearch(site, origin: config.origin)
        }
    }

    /// Changing which sources Global Search asks must re-run the words already on screen with the new scope (#6399).
    /// Done in the sheet's `onDismiss` only when the scope actually changed, so opening and closing it with no edit
    /// leaves the current results (and their scroll position) alone.
    private func resubmitIfScopeChanged() {
        guard store.searchSources.revision != scopeRevisionAtOpen else { return }
        resubmitAfterScopeChange()
    }

    /// Stops a run in flight and asks the words on screen again: `model.search` re-reads the scope through
    /// `leftOutOfSearch`, so the fresh run asks exactly the newly ticked sources and drops the unticked ones.
    private func resubmitAfterScopeChange() {
        guard !model.keyword.isEmpty, let config = store.subscription else { return }
        let keyword = model.keyword
        model.stop()
        model.draft = keyword
        #if !os(tvOS)
        endPaging = .automatic
        #endif
        model.search(keyword, config: config) { [store] site in
            store.leftOutOfSearch(site, origin: config.origin)
        }
    }
}
#if os(tvOS)
/// A row that only shows something, with `GlassRowStyle`'s look: it takes focus so the remote can move down a list of
/// them and the scroll view follows.
private struct TVReadOnlyRow: ViewModifier {
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 28).padding(.vertical, 12)
            .glassSurface(focused ? .regular.tint(.white.opacity(0.22)).interactive() : .identity, in: Capsule())
            .scaleEffect(focused ? 1.02 : 1, anchor: .leading)
            .animation(.easeOut(duration: 0.15), value: focused)
            .accessibilityElement(children: .combine)
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
    }
}
#endif

/// What a running search is doing: overall progress, a time estimate, and one row per
/// source in flight across every runtime and subscribed document. A first search can spend minutes building plugin components, and the
/// summary count alone looks stuck.
private struct SearchActivityList: View {
    let origin: URL
    let sources: [SearchSourceActivity]
    /// The sources still to be asked, next first; they fill the rows the running ones leave.
    let waiting: [Site]
    let completed: Int
    let total: Int
    let runStart: (date: Date, completed: Int)?
    /// The progress bar always shows; the sources being searched fold behind the chevron.
    let showsSources: Bool
    /// Five rows: the sources in flight, then the next ones in line. Each runtime asks at most four at a time, so
    /// in flight alone there were often only four.
    private let limit = 5
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let active = Array(sources.prefix(limit))
            let next = Array(waiting.prefix(limit - active.count))
            // The list keeps the height of all its rows until the search ends. A source that answers leaves its row a
            // moment before the next one starts, and the chips and results under the list jumped up and back each time.
            let blank = max(0, min(limit, total) - active.count - next.count)
            let snapshots = Dictionary(active.compactMap { item in
                PluginPreparation.snapshot(site: item.site, origin: item.site.origin(or: origin)).map { (item.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    #if os(tvOS)
                    SearchProgressBar(fraction: Double(completed) / Double(max(total, 1)))
                    #else
                    ProgressView(value: Double(completed), total: Double(max(total, 1)))
                        .progressViewStyle(.linear).tint(Brand.accent)
                    #endif
                    if let remaining = remaining(at: timeline.date) {
                        Text(remaining).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                    if let runStart {
                        Text(Duration.seconds(max(0, Int(timeline.date.timeIntervalSince(runStart.date))))
                                .formatted(.time(pattern: .minuteSecond)))
                            .foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    }
                }
                if snapshots.values.contains(where: { $0.stage == .converting || $0.converted > 0 }) {
                    Label(L10n.text("Preparing plugins for first use. Later searches are much faster."), systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
                if showsSources {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(active) { item in
                            GridRow {
                                Text(item.site.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(.primary)
                                Text(snapshots[item.id].map(status) ?? L10n.text("Searching…")).foregroundStyle(.secondary).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Duration.seconds(max(0, Int(timeline.date.timeIntervalSince(item.started))))
                                        .formatted(.time(pattern: .minuteSecond)))
                                    .monospacedDigit().foregroundStyle(.secondary)
                                    .gridColumnAlignment(.trailing)
                            }
                        }
                        ForEach(next) { site in
                            GridRow {
                                Text(site.name).fontWeight(.semibold).lineLimit(1).foregroundStyle(.primary)
                                Text(L10n.text("Waiting")).foregroundStyle(.tertiary).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(verbatim: "")
                            }
                        }
                        ForEach(0..<blank, id: \.self) { _ in
                            GridRow { Text(verbatim: " ").hidden() }
                        }
                    }
                    .transition(.opacity)
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
            .animation(.smooth(duration: 0.25), value: active.map(\.id) + next.map(\.id))
        }
    }
    /// While searching, the plugin's "loading" stage is the search itself.
    private func status(_ snapshot: PluginPreparation.Snapshot) -> String {
        let title = snapshot.stage == .loading ? L10n.text("Searching…") : snapshot.stage.title
        return snapshot.detail.map { "\(title) · \($0)" } ?? title
    }
    /// Extrapolates this run's finishing rate; hidden until a few sources have answered.
    private func remaining(at now: Date) -> String? {
        guard let runStart, total > completed else { return nil }
        let done = completed - runStart.completed
        let elapsed = now.timeIntervalSince(runStart.date)
        guard done >= 3, elapsed >= 20 else { return nil }
        let minutes = Int((elapsed / Double(done) * Double(total - completed) / 60).rounded(.up))
        return minutes <= 1 ? L10n.text("Less than a minute left") : L10n.text("About %lld min left", minutes)
    }
}

#if os(tvOS)
/// Puts `field` in the row of the collapsed sidebar's button, just after it. The system draws that button (the section's
/// symbol and name) at the top left and gives no way to add to its row, so a hidden copy of the name, at the button's
/// font and insets as tvOS 27 draws it, takes its width. tvOS 17 and 18 have the tab bar along the top instead
/// (`RootView.tabView`): the field goes in the navigation bar under it.
private struct BesideSidebarButton<Field: View>: ViewModifier {
    let title: String
    @ViewBuilder let field: Field
    func body(content: Content) -> some View {
        if #available(tvOS 26, *) {
            content.overlay(alignment: .topLeading) {
                HStack(spacing: 32) {
                    Text(title).font(.system(size: 31, weight: .medium)).lineLimit(1).fixedSize()
                        .padding(.leading, 83).hidden().accessibilityHidden(true)
                    field.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 58)
                // Out to the right edge of the results, so pressing up from anywhere on the page reaches it (as a
                // section, the whole row takes the move): a 560-point field left most of the results with nothing above.
                // The page sits inside the 80-point side safe area, which this overlay ignores, so it ends where the results do.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                .padding(.leading, 50).padding(.trailing, Layout.gutter + max(80, (1920 - Layout.maxWidth) / 2)).padding(.top, 51)
                .ignoresSafeArea()
            }
        } else {
            content.toolbar { ToolbarItem(placement: .topBarLeading) { field } }
        }
    }
}

/// The search's progress, drawn rather than a linear `ProgressView`. On tvOS that is a UIProgressView, and setting
/// its progress makes UIKit's accessibility ask SwiftUI for the focused element in the middle of a view update.
/// With the remote moving through the results as sources answer, AttributeGraph then loops on the cycle with the
/// main thread at 100%, and the app freezes until it is quit (#325).
private struct SearchProgressBar: View {
    let fraction: Double
    var body: some View {
        Capsule().fill(Color.primary.opacity(0.2))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Brand.accent).frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}
#endif

#if !os(tvOS)
private struct QuietPillStyle: ButtonStyle {
    /// On (✨ AI Sort while it orders the results): drawn as a selected source chip.
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(selected ? Brand.onAccent : Color.primary)
            .padding(.horizontal, 12).frame(height: SourceStrip.controlSize - 2)
            // Liquid Glass where the system draws it, as the source chips under them.
            .glassOrFill(selected ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive(),
                         selected ? Brand.accent : Color.primary.opacity(configuration.isPressed ? 0.14 : 0.07), in: Capsule())
            .animation(.smooth(duration: 0.2), value: selected)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
#endif

private extension View {
    @ViewBuilder func searchAction(selected: Bool = false) -> some View {
        #if os(tvOS)
        glassPill(selected: selected)
        #else
        buttonStyle(QuietPillStyle(selected: selected))
        #endif
    }
}

struct RecommendationsView: View {
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    let config: Subscription
    var fixedSite: Site? = nil
    /// Apple TV's Watch Now: the picks as a row of covers, then a row for each of the source's first categories.
    var rails = false
    /// The open profile's pick, not one value shared by everyone (#6786). The main profile keeps the standard
    /// defaults, so long-time users keep the source they chose; other profiles hold their own.
    @AppStorage(RecommendationSource.key, store: Profiles.shared.currentDefaults) private var sourceKey = ""
    @State private var revision = 0
    @State private var forceRefresh = false
    @State private var choosingSource = false
    /// A source's page opened from its long-press menu, outside a stack that takes `openRoute`.
    @State private var openedSource: Route?
    #if os(tvOS)
    @FocusState private var focusedSource: String?
    /// The long-press action chosen in the source picker, run once its sheet has closed.
    @State private var afterPicker: (() -> Void)?
    #endif
    /// The source category shown instead of its recommendations; nil shows the recommendations.
    @State private var category: String?
    /// The open category's filter choices (key to value), set with `category`.
    @State private var categoryFilters: [String: String] = [:]
    /// The source `category` belongs to. A source change clears it inside the load task, which is the last writer.
    @State private var categorySite: String?
    @State private var browser = CatalogBrowser()
    @State private var covers = CoverShapes()
    /// Settings › Appearance › Cover Shape (#4948): Landscape lays wide covers out whatever the list says.
    @StoredSetting(CoverShapePreference.key) private var coverShapeChoice = CoverShapePreference.automatic
    private var model: RecommendationModel { store.recommendationModel }
    private var sites: [Site] { fixedSite.map { [$0] } ?? store.recommendationSites(config) }
    /// Until the user picks a source, default to the first in strategy order, so opening the app
    /// does not start the JVM when a standard API or script source is available. A source paused for
    /// failing (`SourceHealth.paused`) is passed over unless it is the viewer's pick.
    private var site: Site? {
        sites.first(where: { $0.key == sourceKey })
            ?? sites.first(where: { !SourceHealth.shared.paused($0, origin: config.origin) }) ?? sites.first
    }
    /// `model.resets`: the store resets the model when it rebuilds the subscription, which drops a load in flight.
    private var requestID: String { "\(config.origin)|\(config.importedAt)|\(site?.key ?? "")|\(revision)|\(model.resets)" }

    private var recommendationControls: some View {
        HStack(spacing: 12) {
            if let site {
                if fixedSite == nil {
                #if os(tvOS)
                // The name opens the source, as on the Sources page; the switch beside it chooses another.
                Button { openSite(site) } label: {
                    Label(site.name, systemImage: "chevron.right")
                        .lineLimit(1)
                }
                .glassPill()
                .contextMenu { sourceActions(site) }
                .accessibilityIdentifier("recommendations.open")
                Button {
                    // The sheet only where nothing can be pushed.
                    if openRoute != nil { pickSource(site) } else { choosingSource = true }
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .glassPill()
                .accessibilityLabel(L10n.text("Recommendation Source"))
                .accessibilityIdentifier("recommendations.switch")
                .sheet(isPresented: $choosingSource, onDismiss: { afterPicker?(); afterPicker = nil }) {
                    NavigationStack {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 4) {
                                    ForEach(sites) { candidate in
                                        Button { choose(candidate); choosingSource = false } label: {
                                            HStack {
                                                Text(candidate.name).lineLimit(1)
                                                Spacer()
                                                if candidate.key == site.key { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
                                            }
                                            .frame(maxWidth: .infinity)
                                            .contentShape(Rectangle())
                                        }
                                        .glassRow()
                                        .contextMenu { sourceActions(candidate) { afterPicker = $0; choosingSource = false } }
                                        .focused($focusedSource, equals: candidate.key)
                                        .id(candidate.key)
                                    }
                                }
                                .glassRowInsets()
                            }
                            // Open on the current source rather than the top of a long list.
                            .defaultFocus($focusedSource, site.key)
                            .onAppear { proxy.scrollTo(site.key, anchor: .center) }
                        }
                        .screenTitle(L10n.text("Recommendation Source"))
                        .screenBackdrop()
                    }
                    .frame(width: 1000, height: 700)
                    .onExitCommand { choosingSource = false }
                }
                #endif
                }
                Spacer(minLength: 0)
                #if os(tvOS)
                Button { refresh() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .glassPill()
                .disabled(model.busy).accessibilityLabel(L10n.text("Refresh"))
                #else
                Button { refresh() } label: {
                    ZStack {
                        if model.busy {
                            ProgressView().appControlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                    // Liquid Glass where the system draws it, as the source and switch buttons beside it.
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel(L10n.text(model.busy ? "Loading…" : "Refresh"))
                .help(L10n.text("Refresh"))
                #endif
            }
        }
    }

    /// Refresh asks the source again: its home, and on Watch Now the category rows under it too. Those rows are
    /// kept for ten minutes (`WatchNowRows`), so reloading the home alone left a source whose home is only
    /// categories (Bilibili's 推荐 and 热门, #6497) showing the same lists however often Refresh was tapped.
    private func refresh() {
        forceRefresh = true; revision += 1
        guard rails, let loadedSite = model.site else { return }
        let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
        for item in model.categories.prefix(4) { store.watchNowLayout.categoryRows.load(category: item, client: client, force: true) }
    }

    /// Opens the Sources page to choose the source from, as on every platform; choosing comes back here.
    private func pickSource(_ current: Site) {
        let sites = sites, key = current.key
        openRoute?(Route { AnyView(SitesView(pick: { choose($0) }, pickable: sites, picked: key)) })
    }

    #if !os(tvOS)
    /// The chosen source as a capsule that switches to another, and Details beside it opening the source's
    /// own page: the name used to open the page and switching sat beside it as a bare icon, so the first
    /// button did not do what its name promised (#9918, as the comics page's in #9914).
    private func sourcePickerButton(_ site: Site) -> some View {
        HStack(spacing: 8) {
            Button { pickSource(site) } label: {
                HStack(spacing: 6) {
                    Text(site.name).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .contextMenu { sourceActions(site) }
            .accessibilityLabel(L10n.text("Recommendation Source"))
            .accessibilityValue(site.name)
            .accessibilityIdentifier("recommendations.switch")
            #if os(macOS)
            .help(L10n.text("Recommendation Source"))
            #endif
            Button { openSite(site) } label: {
                HStack(spacing: 6) {
                    Text(L10n.text("Details")).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityIdentifier("recommendations.open")
        }
    }
    #endif

    /// The source's own page, as choosing it on the Sources page opens.
    private func openSite(_ site: Site) {
        let route = sitePage(site)
        if let openRoute { openRoute(route) } else { openedSource = route }
    }

    /// The source's page, opening on the picks already shown here; it refreshes them and swaps in a different answer.
    /// With `category`, it opens on that category instead, as a category row's heading asks (#1267).
    private func sitePage(_ site: Site, category: TVCore.Category? = nil) -> Route {
        let config = config
        var preview: (videos: [Video], categories: [TVCore.Category], hasRecommendations: Bool)?
        if model.site?.key == site.key, !model.busy {
            let videos = model.items.compactMap { item -> Video? in if case .detail(let video) = item.destination { video } else { nil } }
            if category != nil { preview = ([], model.categories, !model.items.isEmpty) }
            else if !videos.isEmpty, videos.count == model.items.count { preview = (videos, model.categories, true) }
        }
        return Route { AnyView(SiteView(site: site, origin: config.origin, jarURL: config.spiderURL, preview: preview, category: category)) }
    }

    /// Leaving this source drops its open category before the new home loads.
    private func choose(_ candidate: Site) {
        category = nil
        sourceKey = candidate.key
        revision = 0
        forceRefresh = false
    }

    /// The source's picks in a grid, under its categories as chips.
    private var grid: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if os(tvOS)
            recommendationControls.tvFocusSection()
            #else
            if fixedSite == nil, let site, sites.count > 1, openRoute != nil {
                HStack(spacing: 10) {
                    sourcePickerButton(site)
                    Spacer(minLength: 0)
                    recommendationControls.fixedSize()
                }
            } else if fixedSite == nil, let site, sites.count > 1 {
                HStack(spacing: 10) {
                    SourceStrip(items: sites.map { .init(id: $0.key, name: $0.name) }, selection: site.key) { key in
                        // Clear before the key changes. The load task opens a category-only home after it returns;
                        // an onChange that also clears would run after a cached load and wipe that category.
                        if key != sourceKey { category = nil }
                        sourceKey = key; revision = 0; forceRefresh = false
                    } actions: { key in
                        AnyView(sites.first(where: { $0.key == key }).map { sourceActions($0) })
                    }
                    recommendationControls.fixedSize()
                }
            } else {
                HStack(spacing: 16) {
                    Text(L10n.text("Recommendations")).font(.title3.weight(.bold))
                    Spacer()
                    recommendationControls.fixedSize()
                }
            }
            #endif
            if model.busy, let site {
                LoadingCard { .source(site, origin: config.origin, title: L10n.text("Loading recommendations…")) }
            }
            if model.busy && model.items.isEmpty { PosterSkeletonGrid(landscape: site.map { expectsVideoTiles($0, category: nil) } ?? false) }
            if let error = model.error {
                Text(error).foregroundStyle(.secondary)
                Button(L10n.text("Retry")) { forceRefresh = true; revision += 1 }
            }
            if let loadedSite = model.site, !model.categories.isEmpty {
                categoryChips(loadedSite).tvFocusSection()
            }
            if let category, let current = model.categories.first(where: { $0.id == category }), !current.filters.isEmpty {
                CategoryFilterBar(filters: current.filters, choices: categoryFilters,
                                  memoryKey: model.site.map { PinnedTabs.scope(site: $0, origin: config.origin) + "|" + current.id })
                { categoryFilters = $0 }.tvFocusSection()
            }
            if category != nil, let loadedSite = model.site {
                categoryContent(loadedSite)
            } else if !model.busy && model.error == nil && model.items.isEmpty {
                Text(L10n.text("This source has no recommendations. Choose another source or use Global Search."))
                    .foregroundStyle(.secondary)
            }
            if category == nil, !model.items.isEmpty, let loadedSite = model.site {
                if (loadedSite.raw["indexs"]?.int ?? 0) == 1 {
                    Text(L10n.text("Choose a title to find it across your sources.")).font(.subheadline).foregroundStyle(.secondary)
                }
                let shape = coverShapeChoice.shape(loadedSite.coverRatio ?? covers.sampled)
                let tiles = showsVideoTiles(loadedSite, first: model.items.first.flatMap { if case .detail(let video) = $0.destination { video } else { nil } })
                LazyVGrid(columns: tiles ? BilibiliVideoTile.columns : Layout.coverColumns(shape), spacing: Layout.gridRowSpacing) {
                    ForEach(model.items) { item in
                        let cover = PosterCard(recommendation: item, shape: shape, measured: measure(item.id, listed: model.items.count))
                        switch item.destination {
                        case .search(let keyword):
                            Button { store.searchVideos(keyword) } label: { cover }.cardButton()
                        case .detail(let video):
                            RouteLink {
                                CatalogDestination(video: video, client: CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL))
                            } label: { if tiles { BilibiliVideoTile(video: video, width: nil) } else { cover } }.cardButton()
                        }
                    }
                }
                .levelsPosterTitles(allowsFullTitles: true)
                .onChange(of: coverKey, initial: true) { _, key in covers.show(key) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .tvFocusSection()
            }
        }
    }

    var body: some View {
        Group {
            #if os(tvOS)
            if rails { tvRails } else { grid }
            #else
            if rails { phoneRails } else { grid }
            #endif
        }
        .task(id: requestID) {
            #if DEBUG && os(tvOS)
            // `-qaSourcePicker 1` opens the recommendation source picker, for screenshots.
            if UserDefaults.standard.bool(forKey: "qaSourcePicker"), fixedSite == nil { choosingSource = true }
            #endif
            let requested = site?.key
            guard let site else { model.reset(); return }
            // Reset here, while this task is the last writer. A later onChange would clear the category
            // a cached home opens below: that home has no posters, so the page would say it has none.
            if categorySite != requested { category = nil; categorySite = requested }
            let refresh = forceRefresh; forceRefresh = false
            await model.load(client: CatalogClient(site: site, origin: config.origin, jarURL: config.spiderURL), subscriptionDate: config.importedAt, force: refresh)
            guard !Task.isCancelled, site.key == requested else { return }
            // A source whose home names only categories (list sites) opens its first one, including while a kept home
            // refreshes in the background: its categories are already on screen.
            if category == nil, (!model.busy || !model.categories.isEmpty), model.error == nil, model.items.isEmpty,
               let first = store.pinnedTabs.firstPinned(model.categories, scope: PinnedTabs.scope(site: site, origin: config.origin), id: \.id) ?? model.categories.first {
                category = first.id; categoryFilters = CategoryFilter.initialChoices(first.filters)
            }
        }
        .task(id: "\(requestID)|\(category ?? "")|" + categoryFilters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")) {
            // The rows load their own categories.
            guard !rails, let category, let loadedSite = model.site, loadedSite.key == site?.key else { return }
            await browser.load(.list(category: category, query: "", page: 1, filters: categoryFilters),
                               client: CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL))
        }
        .onDisappear { browser.cancel() }
        .navigationDestination(item: $openedSource) { route in
            #if os(macOS)
            route.build().musicBar().environment(\.swapRoute, nil)
            #else
            route.build().environment(\.swapRoute, nil)
            #endif
        }
    }

    #if os(tvOS)
    /// The picks as a row of covers, then a row for each of the source's first four categories, each loaded when it
    /// comes on screen. See All opens the source's page.
    private var tvRails: some View {
        LazyVStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 24) {
                Text(L10n.text("Recommendations")).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                recommendationControls
            }
            .padding(.horizontal, DiscoverLayout.gutter)
            .tvFocusSection()
            // Every category row starts loading with the heading, not when it scrolls on screen: a row that filled in
            // under the remote moved the page.
            .task(id: "\(model.site?.key ?? "")|" + model.categories.prefix(4).map(\.id).joined(separator: ",")) {
                guard let loadedSite = model.site else { return }
                let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
                for item in model.categories.prefix(4) { store.watchNowLayout.categoryRows.load(category: item, client: client) }
            }
            if let error = model.error {
                HStack(spacing: 24) {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.text("Retry")) { forceRefresh = true; revision += 1 }.controlButton()
                }
                .padding(.horizontal, DiscoverLayout.gutter)
                // Retry stands at the end of the message, right of everything above it: the remote passed it by (#9642).
                .tvFocusSection()
            }
            if let loadedSite = model.site, !model.busy || !model.items.isEmpty {
                let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
                let page = sitePage(loadedSite)
                if !model.items.isEmpty {
                    WatchNowTVRow(seeAll: WatchNowTVSeeAll(height: WatchNowTVCover.height, route: page)) {
                            ForEach(model.items) { item in
                                let cover = WatchNowTVCover(title: item.name, detail: item.remarks, poster: item.poster?.url, headers: item.poster?.headers ?? [:])
                                switch item.destination {
                                case .search(let keyword):
                                    Button { store.searchVideos(keyword) } label: { cover }.cardButton()
                                case .detail(let video):
                                    RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.cardButton()
                                }
                            }
                    }
                } else if !model.busy, model.error == nil, model.categories.isEmpty {
                    Text(L10n.text("This source has no recommendations. Choose another source or use Global Search."))
                        .foregroundStyle(.secondary).padding(.horizontal, DiscoverLayout.gutter)
                }
                ForEach(railCategories(client)) { item in
                    WatchNowTVCategoryRail(title: item.name, category: item, client: client, seeAll: sitePage(loadedSite, category: item))
                }

            } else if model.busy {
                HStack(spacing: DiscoverLayout.spacing) {
                    ForEach(0..<7, id: \.self) { _ in
                        SkeletonBlock(cornerRadius: 12).frame(width: WatchNowTVCover.width, height: WatchNowTVCover.height)
                            .frame(height: WatchNowTVCover.height + DiscoverLayout.captionHeight, alignment: .top)
                    }
                }
                .padding(.horizontal, DiscoverLayout.gutter).padding(.vertical, 24)
                .accessibilityLabel(L10n.text("Loading…"))
            }
        }
    }
    #endif

    #if !os(tvOS)
    /// Watch Now on iPhone and the Mac: the picks as a row of covers under the source, then a row for each of its first four
    /// categories, as on Apple TV. A category's heading opens that category on the source's page.
    private var phoneRails: some View {
        VStack(alignment: .leading, spacing: 30) {
            // One line: the source and its switch stand in for the heading (#997), with Refresh at the end.
            HStack(spacing: 8) {
                if fixedSite == nil, let site, sites.count > 1, openRoute != nil {
                    sourcePickerButton(site)
                } else {
                    Text(L10n.text("Recommendations")).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 8)
                recommendationControls.fixedSize()
            }
            .padding(.horizontal, DiscoverLayout.gutter)
            // Every category row starts loading with the heading, not when it scrolls on screen.
            .task(id: "\(model.site?.key ?? "")|" + model.categories.prefix(4).map(\.id).joined(separator: ",")) {
                guard let loadedSite = model.site else { return }
                let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
                for item in model.categories.prefix(4) { store.watchNowLayout.categoryRows.load(category: item, client: client) }
            }
            if let error = model.error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(error).font(.subheadline).foregroundStyle(.secondary)
                    Button(L10n.text("Retry")) { forceRefresh = true; revision += 1 }.controlButton()
                }
                .padding(.horizontal, DiscoverLayout.gutter)
            }
            if let loadedSite = model.site, !model.busy || !model.items.isEmpty {
                let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
                let page = sitePage(loadedSite)
                if !model.items.isEmpty {
                    WatchNowPhoneRow {
                        ForEach(model.items) { item in
                            let cover = WatchNowPhoneCover(title: item.name, detail: item.remarks, poster: item.poster?.url, headers: item.poster?.headers ?? [:],
                                                          landscape: loadedSite.landscapeCovers)
                            switch item.destination {
                            case .search(let keyword):
                                Button { store.searchVideos(keyword) } label: { cover }.tmdbCardButton()
                            case .detail(let video):
                                RouteLink { CatalogDestination(video: video, client: client) } label: { cover }.tmdbCardButton()
                            }
                        }
                    }
                    .padding(.top, -16)
                } else if !model.busy, model.error == nil, model.categories.isEmpty {
                    Text(L10n.text("This source has no recommendations. Choose another source or use Global Search."))
                        .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, DiscoverLayout.gutter)
                }
                ForEach(railCategories(client)) { item in
                    WatchNowPhoneCategoryRail(title: item.name, category: item, client: client, seeAll: sitePage(loadedSite, category: item))
                }
            } else if model.busy {
                WatchNowPhoneSkeletonRow().padding(.top, -16)
            }
        }
    }
    #endif

    /// The source's first four categories as Watch Now rows, without one that only repeats a row above it: a source's
    /// picks and its first category often hold the very same titles, so the page showed the row twice (#8361), as the
    /// Music page's shelves did before they dropped the repeat. Only an exact repeat of what is shown goes — the picks
    /// as shown, a category's first twenty — so a row with anything of its own stays. A category still loading keeps
    /// its skeleton row and goes once its titles land as a repeat.
    private func railCategories(_ client: CatalogClient) -> [TVCore.Category] {
        let categories = Array(model.categories.prefix(4))
        let rows = categories.map { category in
            store.watchNowLayout.categoryRows.rows[WatchNowRows.key(category: category, client: client, profile: store.profile.id)]?.videos ?? []
        }
        let isIndex = (client.site.raw["indexs"]?.int ?? 0) == 1
        return DuplicateRows.keepingCategories(picks: model.items, categories: rows, isIndex: isIndex).map { categories[$0] }
    }

    /// A long press on a source (a right click on Mac): hide it, open its page to search only that source, as the
    /// Sources page does, or go to the Sources page to manage them all. `leave` runs the two that leave Watch Now;
    /// the tvOS picker passes one that closes its sheet first.
    @ViewBuilder private func sourceActions(_ candidate: Site, leave: @escaping (@escaping () -> Void) -> Void = { $0() }) -> some View {
        HideSourceButton(site: candidate, origin: config.origin)
        SourceHistoryMenu(site: candidate, origin: config.origin)
        WatchNowRowButton(site: candidate, origin: config.origin)
        Button {
            leave {
                let route = Route { AnyView(SiteView(site: candidate, origin: config.origin, jarURL: config.spiderURL)) }
                if let openRoute { openRoute(route) } else { openedSource = route }
            }
        } label: { Label(L10n.text("Search This Source"), systemImage: "magnifyingglass") }
            .accessibilityIdentifier("source.search." + candidate.key)
        Button { leave { store.section = .sites } } label: { Label(L10n.text("Manage Sources"), systemImage: AppSection.sites.icon) }
    }

    private func categoryChips(_ loadedSite: Site) -> some View {
        // One pin list for a source's categories everywhere they show: here and on the source's own page.
        let pinScope = PinnedTabs.scope(site: loadedSite, origin: config.origin)
        return ChipRow(scrollTo: category) {
            HStack(spacing: 8) {
                if !model.items.isEmpty {
                    Chip(title: L10n.text("Recommendations"), selected: category == nil) { category = nil }
                }
                // The source's own "推荐" category: the chip above shows the home's recommendations, so the source's
                // copy would be a second chip with the same name (#2209). Without the home's recommendations the
                // chip above is not there, and the source's category stays, so its content is still reachable.
                ForEach(store.pinnedTabs.arrange(model.categories.filter { !($0.isRecommendations && !model.items.isEmpty) }, scope: pinScope, id: \.id)) { item in
                    let pinned = store.pinnedTabs.contains(scope: pinScope, id: item.id)
                    Chip(title: ContentText.display(item.name), selected: category == item.id, symbol: pinned ? "pin.fill" : nil) {
                        category = item.id; categoryFilters = CategoryFilter.initialChoices(item.filters)
                    }
                    .id(item.id)
                    .pinTabMenu(pinned: pinned) {
                        store.pinnedTabs.toggle(scope: pinScope, id: item.id)
                        if !pinned { category = item.id; categoryFilters = CategoryFilter.initialChoices(item.filters) }
                    }
                }
            }.padding(.vertical, 4)
        }
    }

    /// The shown list, for `covers` (#3622): the source's picks or one of its categories.
    private var coverKey: String { [config.origin.absoluteString, site?.key ?? "", category ?? ""].joined(separator: "\u{1}") }
    /// A category's cover shape: what the source gives it, its answer or itself, else what its first covers showed.
    /// Cover Shape › Landscape makes it wide (#4948).
    private func categoryShape(_ loadedSite: Site) -> Double {
        let given = model.categories.first { $0.id == category }?.coverRatio
        return coverShapeChoice.shape(given ?? browser.coverRatio ?? loadedSite.coverRatio ?? covers.sampled)
    }
    private func measure(_ id: String, listed: Int) -> (Double) -> Void {
        let key = coverKey, covers = covers
        return { aspect in covers.add(aspect, id: id, listed: listed, key: key) }
    }

    /// Bilibili's videos keep their own 16:9 here too, as on its page (`SiteContentView.showsBilibiliTiles`); its anime
    /// and films, whose covers are posters, stay posters.
    private func showsVideoTiles(_ site: Site, first: Video?) -> Bool {
        #if os(tvOS)
        false
        #else
        site.isBilibili && first.map { BilibiliAPI.isVideo($0.id) } == true
        #endif
    }
    /// What the loading tiles stand in for, before the list says.
    private func expectsVideoTiles(_ site: Site, category: String?) -> Bool {
        #if os(tvOS)
        false
        #else
        site.isBilibili && !BilibiliAPI.listsPosters(category: category ?? "")
        #endif
    }

    @ViewBuilder private func categoryContent(_ loadedSite: Site) -> some View {
        let client = CatalogClient(site: loadedSite, origin: config.origin, jarURL: config.spiderURL)
        let isIndex = (loadedSite.raw["indexs"]?.int ?? 0) == 1
        if browser.busy && browser.videos.isEmpty { PosterSkeletonGrid(landscape: expectsVideoTiles(loadedSite, category: category)) }
        if let error = browser.error {
            Text(error).foregroundStyle(.secondary)
            Button(L10n.text("Retry")) { Task { await browser.load(browser.request, client: client) } }
        }
        if !browser.videos.isEmpty {
            if isIndex && browser.videos.contains(where: \.namesTitle) {
                Text(L10n.text("Choose a title to find it across your sources.")).font(.subheadline).foregroundStyle(.secondary)
            }
            let shape = categoryShape(loadedSite)
            let tiles = showsVideoTiles(loadedSite, first: browser.videos.first)
            LazyVGrid(columns: tiles ? BilibiliVideoTile.columns : Layout.coverColumns(shape), spacing: Layout.gridRowSpacing) {
                ForEach(browser.videos) { video in
                    let cover = PosterCard(video: video, shape: shape, measured: measure(video.id, listed: browser.videos.count))
                    Group {
                        // An index source's lists (a chart, a playlist) open as lists of their titles (#3739).
                        if isIndex && video.namesTitle {
                            Button { store.searchVideos(video.name) } label: { cover }.cardButton()
                        } else {
                            RouteLink { CatalogDestination(video: video, client: client) } label: {
                                if tiles { BilibiliVideoTile(video: video, width: nil) } else { cover }
                            }.cardButton()
                        }
                    }
                    .onAppear {
                        // The last cover coming on screen appends the next page, so scrolling never stops
                        // at a page boundary. A failed page waits for the footer's Retry instead.
                        guard browser.moreError == nil, video.id == browser.videos.last?.id else { return }
                        Task { await browser.loadMore(client: client) }
                    }
                }
            }
            .levelsPosterTitles(allowsFullTitles: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(browser.busy ? 0.55 : 1)
            .tvFocusSection()
            // A focus section, so moving down from a cover in any column reaches Load More or Try Again.
            Group {
                if let message = browser.moreError {
                    VStack(spacing: 12) {
                        Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button(L10n.text("Try Again")) { Task { await browser.loadMore(client: client) } }
                            .controlButton()
                            .accessibilityIdentifier("recommendations.loadMore.retry")
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                } else if browser.loadingMore {
                    ProgressView().appControlSize(.large)
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                        .accessibilityLabel(L10n.text("Loading…"))
                } else if browser.hasMore {
                    Button(L10n.text("Load More")) { Task { await browser.loadMore(client: client) } }
                        .controlButton()
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .accessibilityIdentifier("recommendations.loadMore")
                }
            }
            .tvFocusSection()
        }
    }
}

#if !os(tvOS)
/// Recommendation source picker. It is its own view so scrolling and dragging
/// re-render only the strip, never the poster grid below it.
struct SourceStrip: View {
    #if os(macOS)
    static let controlSize: CGFloat = 30
    #else
    static let controlSize: CGFloat = 44
    #endif
    struct Item: Identifiable {
        let id: String
        let name: String
        var count: Int? = nil
        var dot: Color? = nil
        /// Pinned at the row's front with a long press: the chip leads with a pin.
        var pinned = false
        /// A small line under the name, such as the subscription a search's source came from (#7895).
        var detail: String? = nil
    }
    let items: [Item]
    let selection: String
    let select: (String) -> Void
    /// A chip's long-press (right-click) menu, by item id.
    var actions: ((String) -> AnyView)? = nil
    /// A chip whose name, count, dot and selection are as before isn't drawn again, and keeps the `select` and
    /// `actions` it was first given: only for closures that read nothing that changes (Global Search's, #3961).
    var skipsUnchangedChips = false
    /// Only Global Search needs a direct jump to the last source; other strips keep their usual controls.
    var offersEndJump = false
    var vertical = false
    var compactVertical = false
    /// Every chip at once, on as many lines as they need.
    var wraps = false
    /// Told whether the row holds more than fits.
    var overflows: ((Bool) -> Void)? = nil

    var body: some View {
        if wraps {
            MangaFlow(spacing: 6) { chips }.padding(.vertical, 4)
        } else if vertical {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) { chips }
                        .padding(compactVertical ? 4 : 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear {
                    if items.contains(where: { $0.id == selection }) { proxy.scrollTo(selection, anchor: .center) }
                }
                .onChange(of: selection) { _, id in
                    if items.contains(where: { $0.id == id }) { proxy.scrollTo(id, anchor: .center) }
                }
            }
        } else {
            horizontalStrip.modifier(PlayerPanelStripPlace())
        }
    }

    private var horizontalStrip: some View {
        ScrollStrip(scrollTo: selection, leftLabel: "Scroll sources left", rightLabel: "Scroll sources right",
                    jumpEndID: offersEndJump ? items.last?.id : nil, overflows: overflows) {
            Group {
                // Global Search's row holds a chip for every source still being asked: with several hundred sources a
                // plain stack built and laid out all of them each time sources answered, which kept the main thread busy
                // for most of a search and froze the app on a phone (#6235). Lazily, only the chips on screen are built.
                // A lazy stack takes all the height offered, so it keeps the chips' own height as the plain one does.
                if skipsUnchangedChips {
                    LazyHStack(spacing: 6) { chips }
                        .fixedSize(horizontal: false, vertical: true)
                        #if os(macOS)
                        // The Mac's arrows scroll by the row's width, which a lazy stack only estimates from the chips it
                        // has built: scrolled back from the far end, it lost its place and both arrows turned off midway.
                        // The chips' labels alone, laid out unseen, give the row its exact width.
                        .frame(width: rowWidth, alignment: .leading)
                        #endif
                } else {
                    HStack(spacing: 6) { chips }
                }
            }
            .padding(.vertical, 4)
            .scrollTargetLayout()
        }
        #if os(macOS)
        // Outside the scroll view, which would otherwise look through all the labels for its position and edges too.
        .background(alignment: .leading) { if skipsUnchangedChips { widthProbe } }
        #endif
    }

    #if os(macOS)
    /// The lazy row's width: its chips' labels side by side, as wide as the plain row of chips.
    @State private var rowWidth: CGFloat?

    private var widthProbe: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                // Each at its own size, so the stack asks it for that alone and its text is measured once, not
                // again for every size a stack tries each time a source answers.
                SourceChipLabel(name: item.name, count: item.count, dot: item.dot, pinned: item.pinned, selected: item.id == selection, detail: item.detail)
                    .equatable()
                    .fixedSize()
            }
        }
        .fixedSize()
        .hidden()
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    }
    #endif

    private var chips: some View {
        ForEach(items) { item in
            let chip = StripChip(item: item, selected: item.id == selection, select: select, actions: actions, fillsRow: vertical, compactRow: compactVertical)
            Group {
                if skipsUnchangedChips { chip.equatable() } else { chip }
            }
            .id(item.id)
        }
    }
}

/// One chip of a `SourceStrip` and its menu, drawn again only when what it shows changes: while a search runs the row
/// is built again each time sources answer, and redrawing all of a few hundred chips each time stuttered (#3961).
private struct StripChip: View, Equatable {
    let item: SourceStrip.Item
    let selected: Bool
    let select: (String) -> Void
    let actions: ((String) -> AnyView)?
    var fillsRow = false
    var compactRow = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.id == rhs.item.id && lhs.item.name == rhs.item.name && lhs.item.count == rhs.item.count && lhs.item.dot == rhs.item.dot
            && lhs.item.pinned == rhs.item.pinned && lhs.item.detail == rhs.item.detail
            && lhs.selected == rhs.selected && (lhs.actions == nil) == (rhs.actions == nil) && lhs.fillsRow == rhs.fillsRow && lhs.compactRow == rhs.compactRow
    }

    var body: some View {
        let chip = SourceChip(name: item.name, count: item.count, dot: item.dot, pinned: item.pinned, detail: item.detail, selected: selected, fillsRow: fillsRow, compactRow: compactRow) { select(item.id) }
        if let actions { chip.contextMenu { actions(item.id) } } else { chip }
    }
}

/// Outside ScrollStrip so measuring it in a sendable closure does not capture the generic content type.
private struct ScrollStripMetrics: Equatable { var offset: CGFloat, viewport: CGFloat, maximum: CGFloat }

/// A horizontal row of chips or cards. A mouse wheel cannot scroll sideways, so on Mac the row can
/// also be dragged like a trackpad swipe and shows arrow buttons once it overflows. Elsewhere it is
/// a plain horizontal scroll view (touch on iOS; tvOS rows stay focus-driven and do not use it).
struct ScrollStrip<Content: View>: View {
    let scrollTo: String?
    let followsSelectionOnMac: Bool
    let leftLabel: String
    let rightLabel: String
    /// Floats the arrows over the strip's ends instead of beside it, for strips that run edge to edge,
    /// centred this far from the strip's top (the middle of its artwork), or on the strip when nil.
    var overlayArrows = false
    var arrowCenter: CGFloat?
    let jumpEndID: String?
    var overflows: ((Bool) -> Void)?
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @State private var position = ScrollPosition(idType: String.self)
    #endif
    @State private var edges = Edges()
    /// Live geometry and drag state. A plain reference, so updating it never invalidates the view.
    @State private var tracking = Tracking()

    init(scrollTo: String? = nil, followsSelectionOnMac: Bool = false,
         leftLabel: String = "Scroll left", rightLabel: String = "Scroll right",
         overlayArrows: Bool = false, arrowCenter: CGFloat? = nil,
         jumpEndID: String? = nil, overflows: ((Bool) -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.scrollTo = scrollTo
        self.followsSelectionOnMac = followsSelectionOnMac
        self.leftLabel = leftLabel
        self.rightLabel = rightLabel
        self.overlayArrows = overlayArrows
        self.arrowCenter = arrowCenter
        self.jumpEndID = jumpEndID
        self.overflows = overflows
        self.content = content()
    }

    #if !os(macOS)
    /// How far the shadow around a glass chip reaches; earlier systems have no such chips, and keep the strip's own clip.
    private static var shadowRoom: CGFloat { if #available(iOS 26, tvOS 26, *) { 30 } else { 0 } }
    #endif

    private struct Edges: Equatable { var leading = false, trailing = false }
    private typealias Metrics = ScrollStripMetrics
    @MainActor private final class Tracking {
        var metrics = Metrics(offset: 0, viewport: 0, maximum: 0)
        var dragOrigin: CGFloat?
        let drag = StripDrag()
        func clamp(_ x: CGFloat) -> CGFloat { min(metrics.maximum, max(0, x)) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 8) {
                measured(
                    ScrollView(.horizontal, showsIndicators: false) {
                        measuredContent
                    }
                    #if os(macOS)
                    .scrollPosition($position)
                    #else
                    // iOS 26 draws a shadow around glass chips, and the strip's own bounds cut it into a grey box behind
                    // them (#9100): the mask below clips the ends, with room for the shadow.
                    .scrollClipDisabled(Self.shadowRoom > 0)
                    #endif
                )
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [edges.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 20)
                        Rectangle()
                        LinearGradient(colors: [.black, edges.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 28)
                    }
                    #if !os(macOS)
                    .padding(.vertical, -Self.shadowRoom)
                    .padding(.leading, edges.leading ? 0 : -Self.shadowRoom)
                    .padding(.trailing, edges.trailing ? 0 : -Self.shadowRoom)
                    #endif
                }
                .environment(\.stripDrag, tracking.drag)
                #if os(macOS)
                .simultaneousGesture(dragToScroll)
                .overlay(alignment: arrowCenter == nil ? .center : .top) {
                    if overlayArrows {
                        HStack {
                            if edges.leading { arrow(forward: false) }
                            Spacer(minLength: 0)
                            if edges.trailing { arrow(forward: true) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, arrowCenter.map { max(0, $0 - 17) } ?? 0)
                    }
                }
                #endif
                #if os(macOS)
                if !overlayArrows, edges.leading || edges.trailing {
                    HStack(spacing: 4) { arrow(forward: false); arrow(forward: true) }
                }
                #endif
                if let jumpEndID {
                    Button {
                        // This moves the strip, not its selection. Every press scrolls anew, even to the same ID.
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.65)) {
                            #if os(macOS)
                            position.scrollTo(id: jumpEndID, anchor: .trailing)
                            #else
                            proxy.scrollTo(jumpEndID, anchor: .trailing)
                            #endif
                        }
                    } label: {
                        Image(systemName: "arrow.right.to.line")
                            .font(.footnote.weight(.semibold))
                            .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.text("Jump to the End"))
                    .help(L10n.text("Jump to the End"))
                    .accessibilityIdentifier("search.jumpToLastSource")
                }
            }
            .onChange(of: edges.leading || edges.trailing) { _, more in overflows?(more) }
            .onAppear {
                guard let scrollTo else { return }
                #if os(macOS)
                position.scrollTo(id: scrollTo, anchor: .center)
                #else
                proxy.scrollTo(scrollTo, anchor: .center)
                #endif
            }
            #if os(macOS)
            // The Live TV menu can select a group well beyond the visible chips.
            .onChange(of: scrollTo) { _, id in
                guard followsSelectionOnMac, let id else { return }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { position.scrollTo(id: id) }
            }
            #elseif os(iOS)
            // A choice made away from the strip (swiping the Sources page, #1052) brings its chip into view; one
            // already in view stays put.
            .onChange(of: scrollTo) { _, id in
                guard let id else { return }
                withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(id) }
            }
            #endif
        }
    }

    private func update(_ metrics: Metrics) {
        tracking.metrics = metrics
        #if os(macOS)
        // The geometry arrives while AppKit lays the window out, and a state change then asks for another constraints
        // pass. In the assistant's inspector that fed the split view's column size until AppKit gave up with an exception
        // (#3960). The arrows follow on the next turn instead, from the latest geometry; dragging keeps the live metrics.
        guard Self.edges(metrics) != edges else { return }
        Task { @MainActor in
            let next = Self.edges(tracking.metrics)
            if next != edges { edges = next }
        }
        #else
        let next = Self.edges(metrics)
        if next != edges { edges = next }
        #endif
    }

    private static func edges(_ metrics: Metrics) -> Edges {
        Edges(leading: metrics.offset > 1, trailing: metrics.offset < metrics.maximum - 1)
    }

    @ViewBuilder private func measured(_ scrollView: some View) -> some View {
        if #available(iOS 18, *) {
            scrollView.onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                        viewport: geometry.containerSize.width,
                        maximum: max(0, geometry.contentSize.width + geometry.contentInsets.leading
                            + geometry.contentInsets.trailing - geometry.containerSize.width))
            } action: { _, metrics in update(metrics) }
        } else {
            scrollView
        }
    }

    /// Before iOS 18 the scroll view cannot report its geometry, so the content measures the part of
    /// itself that is on screen.
    @ViewBuilder private var measuredContent: some View {
        if #available(iOS 18, *) {
            content
        } else {
            content.onGeometryChange(for: Metrics.self) { geometry in
                let visible = geometry.bounds(of: .scrollView(axis: .horizontal)) ?? .zero
                return Metrics(offset: visible.minX, viewport: visible.width, maximum: max(0, geometry.size.width - visible.width))
            } action: { update($0) }
        }
    }

    #if os(macOS)
    /// Mouse users can grab the strip like a trackpad swipe, with momentum on release.
    private var dragToScroll: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let origin = tracking.dragOrigin ?? tracking.metrics.offset
                tracking.dragOrigin = origin
                tracking.drag.active = true
                position.scrollTo(x: tracking.clamp(origin - value.translation.width))
            }
            .onEnded { value in
                let origin = tracking.dragOrigin ?? tracking.metrics.offset
                tracking.dragOrigin = nil
                withAnimation(.smooth(duration: 0.45)) {
                    position.scrollTo(x: tracking.clamp(origin - value.predictedEndTranslation.width))
                }
                let drag = tracking.drag
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    drag.active = false
                }
            }
    }

    private func arrow(forward: Bool) -> some View {
        let enabled = forward ? edges.trailing : edges.leading
        let label = L10n.text(forward ? rightLabel : leftLabel)
        return Button {
            let step = max(1, tracking.metrics.viewport * 0.8)
            withAnimation(.smooth(duration: 0.3)) {
                position.scrollTo(x: tracking.clamp(tracking.metrics.offset + (forward ? step : -step)))
            }
        } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: overlayArrows ? 14 : 11, weight: .bold))
                .frame(width: overlayArrows ? 34 : 26, height: overlayArrows ? 34 : 26)
                .background(Color.primary.opacity(0.07), in: Circle())
                .glassSurface(overlayArrows ? .regular.interactive() : .identity, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
    #endif
}

/// Flat capsule chip: cheap to draw in long rows, high contrast only for the selection.
private struct SourceChip: View {
    let name: String
    var count: Int? = nil
    var dot: Color? = nil
    var pinned = false
    var detail: String? = nil
    let selected: Bool
    var fillsRow = false
    var compactRow = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.stripDrag) private var drag
    @Environment(\.glassControls) private var glass

    var body: some View {
        if compactRow { chip(in: RoundedRectangle(cornerRadius: 12, style: .continuous)) } else { chip(in: Capsule()) }
    }

    private func chip(in shape: some Shape) -> some View {
        let label = SourceLabel(name)
        // The chip under the pointer receives the mouse-up that ends a drag.
        return Button { if drag?.active != true { action() } } label: {
            SourceChipLabel(name: name, count: count, dot: dot, pinned: pinned, selected: selected, detail: detail, compact: compactRow)
            .frame(maxWidth: fillsRow ? .infinity : nil, alignment: .leading)
            .frame(minHeight: compactRow ? SourceStrip.controlSize : nil)
            .frame(height: compactRow ? nil : SourceStrip.controlSize)
            .glassOrFill(glass ? (selected ? GlassStyle.regular.tint(Brand.accent).interactive() : .regular.interactive()) : nil, fill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.smooth(duration: 0.15), value: hovering)
        .animation(.smooth(duration: 0.2), value: selected)
        .accessibilityLabel(detail.map { "\(label.title), \($0)" } ?? label.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .help(detail.map { "\(name) · \($0)" } ?? name)
    }

    private var fill: Color {
        if selected { return Brand.accent }
        return Color.primary.opacity(hovering ? 0.12 : 0.06)
    }
}

/// What a `SourceChip` shows inside its capsule; on the Mac a lazy `SourceStrip` also lays these out unseen for its width.
private struct SourceChipLabel: View, Equatable {
    let name: String
    let count: Int?
    let dot: Color?
    let pinned: Bool
    let selected: Bool
    var detail: String? = nil
    var compact = false

    var body: some View {
        if compact {
            let label = SourceLabel(name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 4) {
                    if pinned { Image(systemName: "pin.fill").font(.system(size: 10)) }
                    if name == CloudSources.site(where: \.isBilibili)?.name {
                        BilibiliGlyph(size: 13).foregroundStyle(selected ? Brand.onAccent : BilibiliMark.blue)
                    } else if let symbol = label.symbol { Text(symbol) }
                    Text(label.title)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                if let detail {
                    Text(detail).font(.system(size: 10)).lineLimit(1).opacity(0.7)
                }
                if count != nil || dot != nil {
                    HStack(spacing: 4) {
                        if let count { Text("\(count)").monospacedDigit().opacity(0.75) }
                        if let dot { Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(dot) }
                    }
                    .font(.system(size: 12))
                }
            }
            .foregroundStyle(selected ? Brand.onAccent : Color.primary.opacity(0.82))
            .padding(.horizontal, 10).padding(.vertical, 7)
        } else if let detail {
            // Two short lines in the chip's own height: the source, and under it whose it is (#7895).
            VStack(alignment: .leading, spacing: 0) {
                line
                Text(detail).font(.system(size: 10)).lineLimit(1).opacity(0.6)
            }
            .foregroundStyle(selected ? Brand.onAccent : Color.primary.opacity(0.82))
            .padding(.horizontal, 12)
        } else {
            line.padding(.horizontal, 12)
        }
    }

    private var line: some View {
        let label = SourceLabel(name)
        return HStack(spacing: 6) {
            if pinned { Image(systemName: "pin.fill").font(.system(size: 10)) }
            if name == CloudSources.site(where: \.isBilibili)?.name { BilibiliGlyph(size: 15).foregroundStyle(selected ? Brand.onAccent : BilibiliMark.blue) } else if let symbol = label.symbol { Text(symbol) }
            Text(label.title).lineLimit(1)
            if let count { Text("\(count)").monospacedDigit().opacity(0.55) }
            if let dot { Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(dot) }
        }
        .font(.system(size: 13, weight: selected ? .semibold : .medium))
        .foregroundStyle(selected ? Brand.onAccent : Color.primary.opacity(0.82))
    }
}

#endif

/// Source names often pack a leading emoji and box-drawing separators ("🌕┃片单┃精选").
/// Split them into a symbol and a readable title ("片单 · 精选").
struct SourceLabel {
    var symbol: String?
    var title: String
    /// The name's segments ("片单", "精选"); the first is the source's own name, the rest are taglines.
    var parts: [String]
    var text: String { [symbol, title].compactMap { $0 }.joined(separator: " ") }
    init(_ name: String) {
        // A source named after its file shows without the extension (#8607).
        var text = Substring(SourceName.shown(name.trimmingCharacters(in: .whitespaces)))
        if let first = text.first, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) {
            symbol = String(first)
            text = text.dropFirst()
        }
        let parts = text.split(whereSeparator: { character in
            "|｜丨¦·・".contains(character)
                || character.unicodeScalars.allSatisfy { (0x2500...0x257F).contains($0.value) } // box drawing
        })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        self.parts = parts.isEmpty ? [name] : parts
        title = self.parts.joined(separator: " · ")
    }
}

#if os(iOS)
/// `pageContainer`'s side margins as the scroll view's content margins, so the results grid starts at the content's
/// leading edge. iOS 17 keeps a `scrollPosition(id:)` in place, as results arrive or rows lay out, by moving the content
/// so that the grid's leading edge meets the screen's: with the margins inside the content, every update slid the
/// results sideways by the margin, and the next drag slid them back (#6433).
/// The width is measured beside the page, not read in a `GeometryReader` around it: iOS 17 builds a GeometryReader's
/// content late, and a tab switch that showed Search (Search Sources on a title, a Watch Now card) asked for the page's
/// title before that, so SwiftUI stopped the app ("attempting to create attribute with no subgraph", #7041, #6970).
private struct GridScrollMargins: ViewModifier {
    @State private var width: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, Layout.gutter + max(0, (width - Layout.maxWidth) / 2), for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A swipe from the left edge that returns from Global Search to the tab that opened it. Search is a tab root, not a
/// pushed page, so it has no system swipe back; this mirrors DiscoverSearchEdgeSwipe but only reports the gesture's
/// end (there is no view to drag aside). It sits on the window to get the edge touch before the sideways-scrolling
/// source chips, and fires only while Search is the topmost page and was entered from another tab (#3242).
private struct SearchTabEdgeSwipe: UIViewRepresentable {
    var canBegin: () -> Bool
    var goBack: @MainActor () -> Void

    func makeUIView(context: Context) -> Anchor {
        // Only a place to find the window from: the swipe lives on the window, and taps behind the results
        // must reach them, not this view.
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.detach() }
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.attach(self) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SearchTabEdgeSwipe
        private weak var anchor: UIView?
        private var pan: UIScreenEdgePanGestureRecognizer?
        init(parent: SearchTabEdgeSwipe) { self.parent = parent }

        func attach(_ anchor: UIView) {
            guard anchor.window !== pan?.view else { return }
            detach()
            guard let window = anchor.window else { return }
            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.edges = .left
            pan.delegate = self
            pan.name = "searchTab.edgeSwipe"
            window.addGestureRecognizer(pan)
            self.pan = pan
            self.anchor = anchor
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor, let window = anchor.window, touch.location(in: window).x < 40, parent.canBegin() else { return false }
            var top = window.rootViewController
            while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
            return top.map { anchor.isDescendant(of: $0.view) } ?? false
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other !== pan
        }

        @objc private func handle(_ pan: UIScreenEdgePanGestureRecognizer) {
            guard pan.state == .ended, let view = pan.view else { return }
            let distance = pan.translation(in: view).x, speed = pan.velocity(in: view).x
            if distance > 80 || (distance > 20 && speed > 400) { parent.goBack() }
        }
    }
}
#endif

extension View {
    /// While the first scroll view in here scrolls, the search's new answers wait (`SearchModel.holdUpdates`): a page
    /// that changes under a moving finger drops frames (#3961). iOS 17 has no scroll phases; batching alone serves it.
    @ViewBuilder func holdsSearchUpdates(_ model: SearchModel, as holder: String) -> some View {
        if #available(iOS 18, macOS 15, tvOS 18, *) {
            onScrollPhaseChange { _, phase in model.holdUpdates(phase.isScrolling, for: holder) }
        } else {
            self
        }
    }
}

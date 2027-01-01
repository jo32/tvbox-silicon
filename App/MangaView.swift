import SwiftUI
import TVCore

/// A comic source's home page rows sit closer together than a page's sections (#8620): one category per row left a
/// wide gap between rows, so each shelf looked like a section of its own. Scoped here so other pages keep their
/// usual `Layout.sectionSpacing`.
enum MangaCategoryLayout {
    static let rowSpacing: CGFloat = max(Layout.cardSpacing, Layout.sectionSpacing * 0.5)
}

/// The rows of the reader's own comics at the top of the Manga page, each hidden on its own (#9804, #6857) as Watch Now's
/// are. Both show until switched off, and hiding one keeps what it lists.
enum MangaPageRows {
    static let historyKey = "manga.showsContinueReading"
    static let favoritesKey = "manga.showsFavorites"
}

/// The Manga page's three parts.
enum MangaSection: String, CaseIterable, Identifiable {
    case library, browse, history
    static let key = "manga.section"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: L10n.text("Bookshelf")
        case .browse: L10n.text("Browse")
        case .history: L10n.text("History")
        }
    }
    var symbol: String {
        switch self {
        case .library: "books.vertical"
        case .browse: "safari.fill"
        case .history: "clock"
        }
    }
}

/// The Manga section: the viewer's own comics on a bookshelf, the chosen source's comics, and what was read lately.
struct MangaView: View {
    @State private var store = MangaStore.shared
    @Environment(\.openRoute) private var openRoute
    @StoredSetting(MangaSection.key) private var chosen = MangaSection.library
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaShelfStyle.key) private var shelfStyle = MangaShelfStyle.covers
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaFeaturedStyle.key) private var featured = MangaFeaturedStyle.hero
    @State private var tint = MangaFeaturedTint()
    @State private var confirmsClear = false
    #if !os(tvOS)
    /// The history's filter and ticks: the bar and the page share them.
    @State private var picks = ReadingPicks()
    private var historySources: [String] { ReadingHistoryFilter.sourceKeys(store.history) { $0.comic.sourceKey } }
    #endif
    #if os(iOS)
    @State private var roomy = false
    #endif

    private var section: MangaSection { chosen == .history && !showsHistory ? .library : chosen }
    private var sections: [MangaSection] { MangaSection.allCases.filter { $0 != .history || showsHistory } }
    private var nothing: Bool {
        store.sources.isEmpty && store.history.isEmpty && store.favorites.isEmpty && store.bookmarks.isEmpty && store.cloudLibraries.libraries.isEmpty
    }
    #if !os(tvOS)
    /// The wood is its own light or dark, and the bars over it follow.
    private var barScheme: ColorScheme? { !nothing && section == .library && !scripted ? shelfStyle.wood?.scheme : nil }
    /// A layout project draws the bookshelf.
    private var scripted: Bool {
        #if os(iOS)
        LayoutBoard.draws(.comics)
        #else
        false
        #endif
    }
    #endif

    var body: some View {
        Group {
            if nothing {
                MangaWelcome().background { Backdrop() }
            } else {
                #if os(tvOS)
                VStack(spacing: 20) { sectionSwitch.zIndex(1); parts }.padding(.top, 20).background { Backdrop() }
                #else
                parts
                    .sectionSwipe(items: sections,
                                  chosen: Binding(get: { section }, set: { chosen = $0 }),
                                  enabled: !(section == .history && picks.editing) && !(section == .library && scripted))
                #endif
            }
        }
        .modifier(MangaNoticeBanner())
        .tabTitle(L10n.text("Manga"))
        #if !os(tvOS)
        .modifier(MangaBarScheme(scheme: barScheme))
        .toolbar { if !nothing { toolbar } }
        #if os(iOS)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { roomy = $0 }
        #endif
        .confirmationDialog(L10n.text("Clear Reading History?"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(L10n.text("Clear"), role: .destructive) { withAnimation(ContinuousMotion.rows) { store.clearHistory() } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
        #endif
        .onAppear {
            store.checkUpdates()
            // Someone who has nothing on the shelf yet starts among the comics to find.
            if UserDefaults.standard.object(forKey: MangaSection.key) == nil { chosen = store.favorites.isEmpty && store.history.isEmpty && !store.sources.isEmpty ? .browse : .library }
        }
        #if DEBUG
        .task { await MangaQA.start(openRoute: openRoute) }
        #endif
    }

    private var sectionSwitch: some View {
        SectionSwitch(items: sections.map { .init(value: $0, title: $0.title, symbol: $0.symbol) },
                      chosen: $chosen, name: "manga") {
            #if os(tvOS)
            if chosen == .library { MangaShelfControlsTV() }
            #endif
        }
    }

    @ViewBuilder private var parts: some View {
        switch section {
        case .library: MangaBookshelfView { chosen = .browse }
        case .browse: browse
        case .history:
            #if os(tvOS)
            MangaHistoryPage()
            #else
            MangaHistoryPage(picks: picks)
            #endif
        }
    }

    private var browse: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                    if store.sources.isEmpty {
                        EmptyResults(symbol: "books.vertical", title: L10n.text("No Comic Sources"),
                                     message: L10n.text("Add comic sources under Sources › Comic Sources to read comics here."))
                            .padding(.top, Layout.gutter)
                    } else if let source = store.currentSource {
                        MangaSourceBrowse(source: source.key, revision: source.revision, width: proxy.size.width, above: proxy.safeAreaInsets.top, tint: tint)
                    } else {
                        EmptyResults(symbol: "eye.slash", title: L10n.text("No Comic Sources"),
                                     message: L10n.text("Every comic source is hidden. Show them again under Comic Sources › Check Comic Sources."))
                            .padding(.top, Layout.gutter)
                    }
                }
                .padding(.bottom, Layout.gutter)
                // Leading: with nothing wider under it, the source's heading was centred on the page (#3851).
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            #if os(iOS)
            // Pull to re-ask the browsed source: its explore shelves are kept ten minutes, so a
            // source that just updated otherwise shows the old shelves with no way to sync them,
            // as a comic's chapter list could before its own pull (#7169).
            .refreshable {
                if let source = store.currentSource { await MangaRuntime.shared.forgetExplore(source.key) }
            }
            #endif
        }
        .background { MangaTintedBackdrop(tint: featured == .off ? nil : tint.tint, scene: tint.scene).underSectionBar() }
    }

    // MARK: The bar

    #if !os(tvOS)
    /// The switch in the middle and one menu at the end hold everything the page has.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        #if os(iOS)
        // A wide iPad has its tabs in the middle of the bar: beside them the switch needs no second row.
        ToolbarItem(placement: roomy ? .topBarLeading : .principal) { sectionSwitch }
        #else
        ToolbarItem(placement: .principal) { sectionSwitch }
        #endif
        if section == .history, picks.editing {
            ToolbarItem(placement: .primaryAction) { ReadingFilterButton(picks: picks, sources: historySources, name: store.name(of:)) }
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("Done")) { picks.finish() }.accessibilityIdentifier("manga.history.done")
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    #if os(iOS)
                    if section == .library { StandardLayoutButton(page: .comics) }
                    #endif
                    switch section {
                    case .library: libraryItems
                    case .browse: browseItems
                    case .history:
                        Menu(L10n.text("Filter"), menuIcon: "line.3.horizontal.decrease") {
                            ReadingFilterItems(picks: picks, sources: historySources, name: store.name(of:))
                        }
                        .disabled(store.history.isEmpty)
                        Button(L10n.text("Select"), menuIcon: "checklist") { picks.editing = true }.disabled(store.history.isEmpty)
                            .accessibilityIdentifier("manga.history.select")
                        Button(L10n.text("Search History"), menuIcon: "magnifyingglass") { openLibrarySearch(.reading) }
                        Button(L10n.text("Clear Reading History"), menuIcon: "trash", role: .destructive) { confirmsClear = true }.disabled(store.history.isEmpty)
                    }
                } label: { Label(L10n.text("More"), systemImage: "ellipsis") }
                .menuIndicator(.hidden)
                .accessibilityLabel(L10n.text("More")).accessibilityIdentifier("manga.page.more")
            }
        }
    }

    @ViewBuilder private var libraryItems: some View {
        Menu(L10n.text("Category"), menuIcon: "tag") { MangaShelfCategoryPicker() }
        Menu(L10n.text("Sort By"), menuIcon: "arrow.up.arrow.down") { MangaShelfSortPicker() }
        Menu(L10n.text("Bookshelf Style"), menuIcon: "books.vertical") { MangaShelfStylePicker() }
        Section {
            Button(L10n.text("Search Library"), menuIcon: "magnifyingglass") { openLibrarySearch(.all) }
            // The shelf's own multi-select, as the bookshelf's Select Books and the history's Select
            // already offer (#10742): tick several comics and take them off together.
            Button(L10n.text("Select Comics"), menuIcon: "checklist") { openRoute?(Route { AnyView(MangaShelfSelectView()) }) }
                .disabled(store.favorites.isEmpty && store.history.isEmpty && store.bookmarks.isEmpty)
                .accessibilityIdentifier("manga.shelf.select")
            // Ask every favorite's source now, past the six-hour wait.
            Button(L10n.text("Check for Updates…"), menuIcon: "arrow.clockwise") { store.checkUpdates(force: true) }
                .disabled(store.checkingUpdates || store.favorites.isEmpty)
            Button(L10n.text("Cached Comics"), menuIcon: "arrow.down.circle") { openRoute?(Route { AnyView(ComicDownloadsView()) }) }
            sourcesButton
        }
    }

    @ViewBuilder private var browseItems: some View {
        if let source = store.currentSource {
            Button(L10n.text("Search"), menuIcon: "magnifyingglass") { openRoute?(Route { AnyView(MangaSearchView()) }) }
            Button(L10n.text("Search This Source"), menuIcon: "text.magnifyingglass") { openRoute?(Route { AnyView(MangaSourceSearchView(source: source.key)) }) }
            Button(L10n.text("Categories"), menuIcon: "square.grid.2x2") { openRoute?(Route { AnyView(MangaCategoriesView(source: source.key)) }) }
            Menu(L10n.text("Featured Comics"), menuIcon: "rectangle.portrait") { MangaFeaturedPicker() }
            // Looked at and found wanting (#10896): hide it here, not by searching for it again elsewhere.
            Button(L10n.text("Hide This Source"), menuIcon: "eye.slash") { store.hideBrowsedSource(source.key) }
                .accessibilityIdentifier("manga.source.hide")
        }
        Section { sourcesButton }
    }

    private var sourcesButton: some View {
        Button(L10n.text("Comic Sources"), menuIcon: "server.rack") { openRoute?(Route { AnyView(MangaSourcesView()) }) }
    }

    /// Every comic on the shelf, or in the history, with a search field over them.
    private func openLibrarySearch(_ category: MangaBookshelf.Category) {
        let comics = MangaBookshelf.entries(category: category, favorites: store.favorites, history: store.history, bookmarks: store.bookmarks, cached: [],
                                            updates: store.updates, sort: .recentlyRead, showsHistory: showsHistory).map(\.comic)
        openRoute?(Route { AnyView(MangaShelfPage(title: category == .all ? L10n.text("Bookshelf") : L10n.text("History"), comics: comics)) })
    }
    #endif
}

#if !os(tvOS)
/// The bars take the wood's light or dark; without wood they are left to the system.
struct MangaBarScheme: ViewModifier {
    let scheme: ColorScheme?
    @Environment(\.colorScheme) private var system
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, scheme ?? system)
            #if os(iOS)
            .barsColorScheme(scheme)
            #endif
    }
}
#endif

/// What was read, the latest first, each where it was left. Off Apple TV the page's menu narrows it by time or source
/// and selects several to remove.
private struct MangaHistoryPage: View {
    #if !os(tvOS)
    let picks: ReadingPicks
    #endif
    @State private var store = MangaStore.shared
    private var shown: [MangaLibrary.Progress] {
        #if os(tvOS)
        store.history
        #else
        picks.filter(store.history, key: { $0.comic.sourceKey }, updated: { $0.updated })
        #endif
    }
    var body: some View {
        let shown = shown
        ScrollView {
            #if !os(tvOS)
            ReadingFilterTags(picks: picks, name: store.name(of:)).padding(.top, Layout.gutter)
                .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            #endif
            if store.history.isEmpty {
                EmptyResults(symbol: "clock", title: L10n.text("No Comics"), message: L10n.text("Comics you read show here.")).padding(.top, 60)
            }
            #if !os(tvOS)
            if shown.isEmpty, !store.history.isEmpty {
                EmptyResults(symbol: "line.3.horizontal.decrease", title: L10n.text("No Matches"), action: L10n.text("Show All"),
                             actionSymbol: "xmark") { withAnimation(ContinuousMotion.rows) { picks.showAll() } }
            }
            #endif
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(shown) { progress in
                    MangaComicLink(comic: progress.comic, continuesReading: true, caption: MangaProgressText.short(progress), remainingChapters: progress.remainingChapters)
                        .contextMenu { MangaShelfMenu(entry: .init(comic: progress.comic, progress: progress)) }
                        #if !os(tvOS)
                        .modifier(ReadingTick(picks: picks, id: progress.id, title: progress.comic.title))
                        #endif
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        #if !os(tvOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if picks.editing {
                ReadingSelectionBar(picks: picks, shown: shown.map(\.id), action: L10n.text("Delete selected (%lld)", picks.selected.count),
                                    question: L10n.text("Delete %lld selected items?", picks.selected.count), confirm: L10n.text("Delete")) {
                    withAnimation(ContinuousMotion.rows) { store.forgetAll(store.history.filter { picks.selected.contains($0.id) }) }
                    picks.finish()
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: picks.editing)
        .onChange(of: shown.map(\.id)) { _, ids in picks.keep(ids) }
        .onChange(of: ReadingHistoryFilter.sourceKeys(store.history) { $0.comic.sourceKey }) { _, keys in picks.keepSource(among: keys) }
        .onChange(of: store.history.isEmpty) { _, empty in if empty { picks.finish(); picks.showAll() } }
        .onDisappear { picks.finish() }
        #endif
    }
}

/// Nothing to read yet: sources are managed in Settings (the section shows once one is installed).
private struct MangaWelcome: View {
    #if os(tvOS)
    private let icon: CGFloat = 132, titleSize: CGFloat = 46, text: CGFloat = 28, width: CGFloat = 960
    #else
    private let icon: CGFloat = 84, titleSize: CGFloat = 24, text: CGFloat = 15, width: CGFloat = 440
    #endif
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: icon * 0.42, weight: .bold)).foregroundStyle(Brand.accent)
                .frame(width: icon, height: icon).background(Brand.accent.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Text(L10n.text("Read Comics")).font(.system(size: titleSize, weight: .bold))
            Text(L10n.text("Add comic sources under Sources › Comic Sources to read comics here."))
                .font(.system(size: text)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: width)
            // Goes straight to the sources. On Apple TV it is also the page's only focusable control: with none, focus
            // had nowhere to land when the section opened directly, and Back did nothing.
            RouteLink { MangaSourcesView() } label: { Label(L10n.text("Comic Sources"), systemImage: "books.vertical") }
                .controlButton(prominent: true).padding(.top, 10)
                .accessibilityIdentifier("manga.welcome.sources")
        }
        .padding(Layout.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvFocusSection()
    }
}

#if os(tvOS)
/// Apple TV's Switch Source: every installed comic source as a row, the one being browsed ticked; picking one goes
/// back to the page with it. Comic Sources, to add or manage them, is under the list.
private struct MangaSourcePickerTV: View {
    @State private var store = MangaStore.shared
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: String?
    var body: some View {
        TVSettingsListPage(symbol: "books.vertical", title: L10n.text("Switch Source"),
                          subtitle: store.currentSource.map { ContentText.display($0.name) }) {
            TVSettingsSection(title: L10n.text("Comic Sources")) {
                TVSettingsColumns { ForEach(store.visibleSources) { source in
                    let chosen = source.key == store.currentSource?.key
                    TVSettingsAction(title: ContentText.display(source.name), value: chosen ? "✓" : nil) {
                        store.selectedSource = source.key
                        dismiss()
                    }
                    .focused($focused, equals: source.key)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                } }
            }
            TVSettingsSection {
                TVSettingsLink(title: L10n.text("Comic Sources")) { MangaSourcesView() }
            }
        }
        // On the source being browsed: it was the 29th row down from the first (QA, 12-22).
        .defaultFocus($focused, store.currentSource?.key)
    }
}
#endif

/// One source's explore pages (shelves or a grid), with its categories and ranking a tap away.
struct MangaSourceBrowse: View {
    let source: String
    let revision: String
    /// The page's width and how far its bars reach over it, for the comics across its top.
    var width: CGFloat = 0
    var above: CGFloat = 0
    let tint: MangaFeaturedTint
    @StoredSetting(MangaFeaturedStyle.key) private var featuredStyle = MangaFeaturedStyle.hero
    /// The comics at the top: the first of the page shown, kept while another of the source's pages loads.
    @State private var featured: [MangaComic] = []
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var loadedInfo: MangaSourceInfo?
    @State private var firstPage: MangaPage?
    @State private var infoRequest = UUID()
    @State private var failure: String?
    @State private var page = 0
    private let keptGrids = MangaGridKept.shared
    @State private var shownShelves: (key: String, shelves: [MangaShelf])?
    @State private var shelfRequest: UUID?
    /// The cover-header batch behind the shelves shown, cancelled when they are replaced.
    @State private var shelfPrepareTask: Task<Void, Never>?
    private var loadingShelves: Bool { shelfRequest != nil }
    private func shelfKey(_ page: Int) -> String { "\(sourceID)|\(page)" }
    private var shelves: [MangaShelf] {
        keptGrids.state(for: shelfKey(page))?.shelves ?? (shownShelves?.key == shelfKey(page) ? shownShelves?.shelves ?? [] : [])
    }
    /// The explore page the shelves hold, so coming back to this tab does not fetch them again (#4711).
    private var loadedPage: Int? { keptGrids.state(for: shelfKey(page))?.shelves != nil || shownShelves?.key == shelfKey(page) ? page : nil }
    @State private var shelfFailure: (page: Int, message: String)?
    /// The source (and its revision) the state above belongs to. This view keeps one identity across
    /// sources — it holds the switch menu, and tearing its host down while the menu dismisses froze
    /// the page — so a new source resets the state instead of rebuilding the view.
    private var sourceID: String {
        "\(source)|\(revision)|\(keptGrids.generation(source))|\(keptGrids.profileGeneration)"
    }
    @State private var loadedSource: String?
    private var info: MangaSourceInfo? { loadedSource == sourceID ? loadedInfo : nil }

    private var explorePinScope: String { PinnedTabs.scope(kind: "mangaExplore", owner: source) }
    /// The explore pages as (position, page) pairs, with the pinned ones first. `page` selects and loads
    /// by the source's own index, but a pin is saved under the page's stable id (`explorePinIDs`): a
    /// source update that reorders its pages used to move every pin to whichever page took its index.
    private func orderedExplore(_ info: MangaSourceInfo) -> [EnumeratedSequence<[MangaSourceInfo.ExplorePage]>.Element] {
        let pinIDs = info.explorePinIDs
        return store.pinnedTabs.arrange(Array(info.explore.enumerated()), scope: explorePinScope, id: { pinIDs[$0.offset] })
    }

    var body: some View {
        let found = foundFeatured
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            if featuredStyle != .off, featured.count > 2, width > 0 {
                MangaFeatured(comics: featured.map { ShelfVolume(id: $0.identity, title: $0.title, detail: $0.subtitle, cover: .comic(source: $0.sourceKey, url: $0.cover), scored: .init($0)) },
                              style: featuredStyle, width: width, above: above, page: tint) { volume in
                    AnyView(Group { if let comic = featured.first(where: { $0.identity == volume.id }) { MangaDetailView(comic: comic) } })
                } tell: { volume in
                    guard let comic = featured.first(where: { $0.identity == volume.id }), !(MangaStore.shared.throttledUntil.map { $0 > Date() } ?? false),
                          let details = try? await MangaRuntime.shared.details(comic.sourceKey, id: comic.id) else { return nil }
                    return .init(status: details.facts.status.map { MangaStatus.text($0.value) }, blurb: details.comic.description)
                }
                    .id(sourceID)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            } else {
                Color.clear.frame(height: Layout.gutter - Layout.headerSpacing)
            }
            #if os(tvOS)
            tvHeader
            #else
            // Also while the source loads or after it failed, as Novels does: this header has the only way to another
            // source, and the failed one stays chosen, so the page offered nothing but Try Again (#7117).
            phoneHeader
            #endif
            if let info {
                content(info)
            } else if loadedSource == sourceID, let failure {
                EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure, action: L10n.text("Try Again")) {
                    Task { await load() }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(40)
            }
        }
        .onChange(of: found, initial: true) { _, found in
            if found.count > 2, found != featured { withAnimation(ContinuousMotion.settle) { featured = found } }
        }
        .onChange(of: page) {
            shownShelves = nil
            shelfPrepareTask?.cancel()
        }
        // Once per source: `.task` runs again each time the page shows, as on switching back to the Manga
        // tab, and refetching the source's info each time is the refresh the report sees (#4711; novels,
        // #4360). A different source, or the same one updated, resets and loads afresh.
        .task(id: sourceID) {
            guard !Task.isCancelled else { return }
            if loadedSource == sourceID {
                // Already this source: only an info load that never answered (the tab was left
                // mid-load) is asked again; a loaded or failed one stays (#4711).
                if info == nil, failure == nil { await load() }
                return
            }
            loadedSource = sourceID
            loadedInfo = nil; firstPage = nil; failure = nil; page = 0
            if !foundFeatured.isEmpty { featured = foundFeatured } else { featured = []; tint.tint = nil }
            shelfPrepareTask?.cancel(); shelfPrepareTask = nil
            shownShelves = nil; shelfRequest = nil; shelfFailure = nil
            await load()
        }
    }

    /// The first comics with covers of what the page shows: its first shelf, or the top of its list.
    private var foundFeatured: [MangaComic] {
        guard let state = keptGrids.state(for: shelfKey(page)) else { return [] }
        var known = Set<String>()
        var found: [MangaComic] = []
        for comic in state.shelves.flatMap(\.comics) + state.comics where !comic.cover.isEmpty && known.insert(comic.identity).inserted {
            found.append(comic)
            if found.count == 8 { break }
        }
        return found
    }

    private func load() async {
        guard !Task.isCancelled, loadedSource == sourceID else { return }
        let request = UUID()
        infoRequest = request
        failure = nil
        do {
            let loaded = try await MangaRuntime.shared.browseInfo(source)
            guard !Task.isCancelled, infoRequest == request, loadedSource == sourceID else { return }
            firstPage = loaded.firstPage
            loadedInfo = loaded.info
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, infoRequest == request, loadedSource == sourceID else { return }
            failure = error.mangaMessage
        }
        if let info {
            // Pins saved by index before stable ids: renamed to the page now at that index, and an index
            // past the last page dropped, so no pin is left pointing at a page it never named.
            let pinIDs = info.explorePinIDs
            store.pinnedTabs.rename(scope: explorePinScope,
                                    ids: Dictionary(uniqueKeysWithValues: pinIDs.enumerated().map { ("\($0.offset)", $0.element) }),
                                    droppingUnmappedWhere: { Int($0) != nil })
            if page == 0, let pin = store.pinnedTabs.firstPinned(Array(info.explore.enumerated()), scope: explorePinScope, id: { pinIDs[$0.offset] }) {
                page = pin.offset
            }
        }
    }

    #if !os(tvOS)
    /// The source's categories as a labelled chip and Search This Source; a source with several explore pages lists them
    /// under it. The source itself is named, and switched, at its start (`MangaSourceSwitch`), also while it
    /// loads or after it failed.
    private var phoneHeader: some View {
        let hasCategories = info.map { !$0.categoryParts.isEmpty || !$0.rankingOptions.isEmpty } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MangaSourceSwitch(name: ContentText.display(MangaStore.shared.name(of: source)))
                // A source with one page has no strip under this to name it.
                if let info, info.explore.count == 1, !info.explore[0].title.isEmpty, info.text(info.explore[0].title) != info.name {
                    Text(info.text(info.explore[0].title)).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                        .accessibilityAddTraits(.isHeader).padding(.trailing, 4)
                }
                // A source whose explore is a single page (47O: only 推荐, its 22 categories in
                // category.parts) shows no strip either, so the categories look absent. A labelled chip
                // beside the source is the discoverable way in (#8151, lost in the header redesign), and
                // now the only one (#9914).
                if hasCategories {
                    Button { openRoute?(Route { AnyView(MangaCategoriesView(source: source)) }) } label: {
                        Label(info?.ownCategoryTitle ?? L10n.text("Categories"),
                              systemImage: "square.grid.2x2")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manga.source.categories")
                }
                Spacer(minLength: 8)
                // Search this source alone, not every installed one (#4098).
                Button { openRoute?(Route { AnyView(MangaSourceSearchView(source: source)) }) } label: {
                    Image(systemName: "magnifyingglass").font(.subheadline.weight(.semibold))
                        .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Search This Source"))
                .accessibilityIdentifier("manga.source.search")
                #if os(macOS)
                .help(L10n.text("Search This Source"))
                #endif
                .disabled(info == nil)
            }
            if let info, info.explore.count > 1 {
                // The strip selects by index, as `page` does; the pin behind a chip is its stable id.
                let pinIDs = info.explorePinIDs
                SourceStrip(items: orderedExplore(info).map { .init(id: "\($0.offset)", name: info.text($0.element.title),
                                                                   pinned: store.pinnedTabs.contains(scope: explorePinScope, id: pinIDs[$0.offset])) },
                            selection: "\(page)", select: { page = Int($0) ?? 0 },
                            actions: { id in AnyView(PinTabButton(pinned: store.pinnedTabs.contains(scope: explorePinScope, id: pinIDs[Int(id) ?? 0])) {
                                let pinID = pinIDs[Int(id) ?? 0]
                                store.pinnedTabs.toggle(scope: explorePinScope, id: pinID)
                                if store.pinnedTabs.contains(scope: explorePinScope, id: pinID) { page = Int(id) ?? 0 }
                            }) })
            }
        }
        .padding(.horizontal, DiscoverLayout.gutter)
    }
    #endif

    /// Where a shelf's heading leads: the source's own "more" link, else the shelf as a grid.
    private func shelfRoute(_ shelf: MangaShelf, _ info: MangaSourceInfo) -> Route {
        let title = info.text(shelf.title), source = source, comics = shelf.comics
        if let jump = shelf.viewMore { return Route { AnyView(MangaJumpView(source: source, jump: jump, title: title)) } }
        return Route { AnyView(MangaShelfPage(title: title, comics: comics)) }
    }

    #if os(tvOS)
    /// As on iPhone (owner, 12-22): a heading, then one row: the source's name (it opens its categories), Switch Source,
    /// Search This Source and Search Comics across every source. A source with several explore pages lists them under
    /// it. Shown while the source loads or after it failed too, so another source is always one press away. It replaces
    /// a chip per installed source over the page and a second row whose categories pill carried the source's own name.
    private var tvHeader: some View {
        let hasCategories = info.map { !$0.categoryParts.isEmpty || !$0.rankingOptions.isEmpty } ?? false
        let name = ContentText.display(info?.name ?? MangaStore.shared.name(of: source))
        return VStack(alignment: .leading, spacing: 18) {
            SectionHeader(title: L10n.text("Browse Comics"))
            HStack(spacing: 20) {
                if hasCategories {
                    RouteLink { MangaCategoriesView(source: source) } label: {
                        HStack(spacing: 10) {
                            Text(name).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .mangaPill()
                    .accessibilityHint(L10n.text("Categories"))
                    .accessibilityIdentifier("manga.source.open")
                } else {
                    Text(name).font(.system(size: 29, weight: .semibold)).lineLimit(1).padding(.horizontal, 8)
                }
                RouteLink { MangaSourcePickerTV() } label: {
                    Label(L10n.text("Switch Source"), systemImage: "arrow.left.arrow.right")
                }
                .mangaPill()
                // As on the other platforms (#10896): hide this source from its own page.
                .contextMenu {
                    Button(L10n.text("Hide This Source"), menuIcon: "eye.slash") { MangaStore.shared.hideBrowsedSource(source) }
                }
                .accessibilityIdentifier("manga.source.switch")
                // Search this source alone, not every installed one (#4098).
                RouteLink { MangaSourceSearchView(source: source) } label: {
                    Label(L10n.text("Search This Source"), systemImage: "magnifyingglass")
                }
                .mangaPill()
                .disabled(info == nil)
                .accessibilityIdentifier("manga.source.search")
                RouteLink { MangaSearchView() } label: {
                    Label(L10n.text("Search Comics"), systemImage: "text.magnifyingglass")
                }
                .mangaPill()
            }
            if let info, info.explore.count > 1 {
                let pinIDs = info.explorePinIDs
                ChipRow {
                    HStack(spacing: 10) {
                        ForEach(orderedExplore(info), id: \.offset) { index, item in
                            let pinned = store.pinnedTabs.contains(scope: explorePinScope, id: pinIDs[index])
                            Chip(title: info.text(item.title), selected: index == page, symbol: pinned ? "pin.fill" : nil) { page = index }
                                .pinTabMenu(pinned: pinned) {
                                    store.pinnedTabs.toggle(scope: explorePinScope, id: pinIDs[index])
                                    if !pinned { page = index }
                                }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Layout.gutter)
        .tvFocusSection()
    }
    #endif

    @ViewBuilder private func content(_ info: MangaSourceInfo) -> some View {
        if info.explore.isEmpty {
            EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search This Source"),
                         message: L10n.text("This source has no explore page. Search it, or open its categories."))
        } else {
            let item = info.explore[min(page, info.explore.count - 1)]
            switch item.type {
            case "multiPartPage", "singlePageWithMultiPart":
                VStack(alignment: .leading, spacing: MangaCategoryLayout.rowSpacing) {
                    if loadingShelves && loadedPage != page { ProgressView().frame(maxWidth: .infinity).padding(40) }
                    if let shelfFailure, shelfFailure.page == page {
                        EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: shelfFailure.message, action: L10n.text("Try Again")) {
                            Task { await loadShelves() }
                        }
                    } else if loadedPage == page, shelves.isEmpty {
                        // A page that parsed to nothing (the site sent another page, say) said nothing at all (#3851).
                        EmptyResults(symbol: "books.vertical", title: L10n.text("No Comics"))
                    }
                    ForEach(loadedPage == page ? shelves : []) { shelf in
                        MangaShelfRow(title: info.text(shelf.title), comics: shelf.comics, route: shelfRoute(shelf, info))
                    }
                }
                .onDisappear { shelfPrepareTask?.cancel() }
                .task(id: shelfKey(page)) { await loadShelves() }
            case "mixed":
                MangaMixedPage(source: source, page: page, keptID: shelfKey(page)).id(shelfKey(page))
            default:
                MangaComicGrid(load: loadGrid, id: shelfKey(page), kept: keptGrids).id(shelfKey(page))
            }
        }
    }

    private func loadGrid(_ cursor: MangaCursor?) async throws -> MangaPage {
        guard loadedSource == sourceID, !Task.isCancelled else { throw CancellationError() }
        if cursor == nil, let firstPage {
            self.firstPage = nil
            return firstPage
        }
        return try await MangaRuntime.shared.explore(source, page: page, cursor: cursor).page
    }

    private func loadShelves() async {
        // The task runs again on every appearance; the page already held needs no refetch (#4711).
        // A failed load records nothing, so Try Again still retries.
        guard !Task.isCancelled, loadedSource == sourceID else { return }
        let requested = page, request = UUID()
        let key = shelfKey(requested)
        shelfFailure = nil
        if let kept = keptGrids.state(for: key)?.shelves {
            shownShelves = (key, kept)
            shelfRequest = nil
            return
        }
        shelfPrepareTask?.cancel(); shelfPrepareTask = nil
        shelfRequest = request
        keptGrids.begin(key, request: request)
        func current() -> Bool {
            !Task.isCancelled && shelfRequest == request && loadedSource == sourceID && key == shelfKey(page)
                && keptGrids.current(key, request: request)
        }
        defer {
            if shelfRequest == request { shelfRequest = nil }
            keptGrids.end(key, request: request)
        }
        do {
            let result = try await MangaRuntime.shared.explore(source, page: requested, cursor: nil)
            guard current() else { return }
            // The shelves show now; their cover headers (one serial call per cover on a Tachiyomi
            // source) are asked for behind them. The batch is promised before the titles publish, so a
            // visible cover waits for it instead of racing it.
            let urls = result.shelves.flatMap { $0.comics.map(\.cover) }
            let sourceKey = source
            let token = MangaImages.shared.expectCoverPreparation(source: sourceKey, urls: urls)
            shelfPrepareTask = Task {
                defer { MangaImages.shared.finishCoverPreparation(source: sourceKey, token: token) }
                await MangaImages.shared.prepareCovers(source: sourceKey, urls: urls)
            }
            shownShelves = (key, result.shelves)
            keptGrids.keep(.init(shelves: result.shelves), for: key, request: request)
        } catch is CancellationError { return }
        catch {
            guard current() else { return }
            // Not this page any more: going back to the page held before must fetch it again, not show
            // this failure as its shelves.
            shelfFailure = (requested, error.mangaMessage)
        }
    }
}

/// A "mixed" explore page: shelves and loose comics, page by page.
private struct MangaMixedPage: View {
    let source: String
    let page: Int
    let keptID: String
    @State private var shelves: [MangaShelf] = []

    var body: some View {
        VStack(alignment: .leading, spacing: MangaCategoryLayout.rowSpacing) {
            ForEach(shelves) { shelf in
                MangaShelfRow(title: shelf.title, comics: shelf.comics, route: Route { AnyView(MangaShelfPage(title: shelf.title, comics: shelf.comics)) })
            }
            MangaComicGrid(mixed: { cursor in
                try await MangaRuntime.shared.explore(source, page: page, cursor: cursor ?? .page(1))
            }, id: keptID, shelves: $shelves, kept: .shared)
        }
    }
}

/// Where a shelf's See All or a tag leads: a search or a category of the source.
struct MangaJumpView: View {
    let source: String
    let jump: MangaJump
    let title: String
    var body: some View {
        switch jump {
        case .search(let keyword): MangaSourceResults(source: source, keyword: keyword)
        case .category(let name, let param): MangaCategoryComicsView(source: source, category: name, param: param, title: title.isEmpty ? name : title)
        }
    }
}

// MARK: - Categories

struct MangaCategoriesView: View {
    let source: String
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if let info {
                    // A part with nothing in it (a loader that found nothing) shows no lone heading.
                    let parts = info.categoryParts.filter { !$0.categories.isEmpty }
                    if !info.rankingOptions.isEmpty {
                        RouteLink { MangaRankingView(source: source) } label: { Label(L10n.text("Ranking"), systemImage: "chart.bar.fill") }
                            .controlButton().padding(.horizontal, Layout.gutter)
                    }
                    if parts.isEmpty, info.rankingOptions.isEmpty {
                        EmptyResults(symbol: "square.grid.2x2", title: L10n.text("No Results"), message: L10n.text("This source lists no categories."))
                    }
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                            if !part.name.isEmpty { SectionHeader(title: info.text(part.name)) }
                            MangaFlow(spacing: 10) {
                                ForEach(Array(part.categories.enumerated()), id: \.offset) { index, name in
                                    let param = part.params.indices.contains(index) ? part.params[index] : nil
                                    RouteLink {
                                        if part.itemType == "search" { MangaSourceResults(source: source, keyword: param ?? name) }
                                        else { MangaCategoryComicsView(source: source, category: name, param: param, title: info.text(name)) }
                                    } label: { Text(info.text(name)).lineLimit(1) }
                                    .mangaPill()
                                }
                            }
                        }
                        .padding(.horizontal, Layout.gutter)
                        .tvFocusSection()
                    }
                } else if let failure {
                    // A source that fails to start says so, instead of a spinner that never ends.
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                 action: L10n.text("Try Again")) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(info.map { $0.text($0.categoryTitle ?? "") }.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.text("Categories"))
        .task { if info == nil { await load() } }
    }

    private func load() async {
        failure = nil
        do { info = try await MangaRuntime.shared.info(source) }
        catch is CancellationError { return }
        catch { failure = error.mangaMessage }
    }
}

/// Option chips of a source (sort order, time range, tags), one row per option. A select holds one
/// value; a multi-select holds several, kept in `values` as the JSON array string Venera passes to
/// `load`, so the runtime arguments stay plain strings either way.
struct MangaOptionRows: View {
    let options: [MangaSourceInfo.Option]
    let info: MangaSourceInfo
    @Binding var values: [String]
    var body: some View {
        #if os(tvOS)
        ForEach(Array(options.enumerated()), id: \.offset) { index, option in
            ChipRow {
                HStack(spacing: 10) {
                    ForEach(option.choices, id: \.value) { choice in
                        Chip(title: info.text(choice.text), selected: isSelected(index, option, choice.value)) {
                            pick(index, option, choice.value)
                        }
                    }
                }
            }
            .padding(.horizontal, Layout.gutter)
            .tvFocusSection()
        }
        #else
        // Selects as a source's category filters on Watch Now: one glass "Sort: Popular" chip per
        // option, each a menu. A multi-select needs toggles, not a menu, so it gets a chip flow.
        if options.contains(where: { !$0.isMultiSelect }) {
            CategoryFilterBar(filters: filters, choices: Dictionary(uniqueKeysWithValues: values.enumerated().map { ("\($0.offset)", $0.element) })) { next in
                for index in options.indices where values.indices.contains(index) && !options[index].isMultiSelect {
                    if let value = next["\(index)"] { values[index] = value }
                }
            }
            .padding(.horizontal, Layout.gutter)
        }
        ForEach(Array(options.enumerated()), id: \.offset) { index, option in
            if option.isMultiSelect {
                VStack(alignment: .leading, spacing: 8) {
                    if !option.label.isEmpty {
                        Text(info.text(option.label)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    MangaFlow(spacing: 10) {
                        ForEach(option.choices, id: \.value) { choice in
                            Chip(title: info.text(choice.text), selected: isSelected(index, option, choice.value)) {
                                pick(index, option, choice.value)
                            }
                        }
                    }
                }
                .padding(.horizontal, Layout.gutter)
            }
        }
        #endif
    }

    private func isSelected(_ index: Int, _ option: MangaSourceInfo.Option, _ value: String) -> Bool {
        guard values.indices.contains(index) else { return false }
        return option.isMultiSelect ? MangaSourceInfo.Option.decodeMulti(values[index]).contains(value) : values[index] == value
    }

    private func pick(_ index: Int, _ option: MangaSourceInfo.Option, _ value: String) {
        guard values.indices.contains(index) else { return }
        if option.isMultiSelect {
            var picked = MangaSourceInfo.Option.decodeMulti(values[index])
            if let at = picked.firstIndex(of: value) { picked.remove(at: at) } else { picked.append(value) }
            // Keep the script's own order, so the same picks always send the same string.
            values[index] = MangaSourceInfo.Option.encodeMulti(option.choices.map(\.value).filter { picked.contains($0) })
        } else {
            values[index] = value
        }
    }

    private var filters: [CategoryFilter] {
        options.enumerated().filter { !$0.element.isMultiSelect }.map { index, option in
            CategoryFilter(key: "\(index)", name: info.text(option.label),
                           options: option.choices.map { CategoryFilter.Option(name: info.text($0.text), value: $0.value) },
                           initial: option.defaultValue ?? option.choices.first?.value)
        }
    }

    static func defaults(_ options: [MangaSourceInfo.Option]) -> [String] { options.map(\.defaultOptionValue) }
}

struct MangaCategoryComicsView: View {
    let source: String
    let category: String
    let param: String?
    let title: String
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    @State private var values: [String] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let info {
                    // Only the options this category shows (`showWhen`/`notShowWhen`): the
                    // rows and the values handed to `load` stay position for position.
                    MangaOptionRows(options: info.visibleCategoryOptions(for: category), info: info, values: $values)
                    MangaComicGrid(load: { cursor in
                        try await MangaRuntime.shared.category(source, name: category, param: param, options: values, cursor: cursor)
                    }, id: ([source, category, param.map { "1" + $0 } ?? "0"] + values).map { "\($0.count):\($0)" }.joined(separator: "|"))
                } else if let failure {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                 action: L10n.text("Try Again")) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(title)
        .task { if info == nil { await load() } }
    }

    private func load() async {
        failure = nil
        do { info = try await MangaRuntime.shared.info(source) }
        catch is CancellationError { return }
        catch { failure = error.mangaMessage }
        if values.isEmpty, let info { values = MangaOptionRows.defaults(info.visibleCategoryOptions(for: category)) }
    }
}

struct MangaRankingView: View {
    let source: String
    @Environment(Store.self) private var store
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    // Optional, not "": a ranking whose first choice's value is the empty string is a real choice,
    // and with "" as both "not chosen yet" and that choice the grid below never appeared.
    @State private var option: String?

    private var rankingPinScope: String { PinnedTabs.scope(kind: "mangaRanking", owner: source) }
    private func pinned(_ choice: (value: String, text: String)) -> Bool { store.pinnedTabs.contains(scope: rankingPinScope, id: choice.value) }
    private func orderedOptions(_ info: MangaSourceInfo) -> [(value: String, text: String)] {
        store.pinnedTabs.arrange(info.rankingOptions, scope: rankingPinScope, id: { $0.value })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let info {
                    #if os(tvOS)
                    ChipRow {
                        HStack(spacing: 10) {
                            ForEach(orderedOptions(info), id: \.value) { choice in
                                Chip(title: info.text(choice.text), selected: choice.value == option, symbol: pinned(choice) ? "pin.fill" : nil) { option = choice.value }
                                    .pinTabMenu(pinned: pinned(choice)) {
                                        store.pinnedTabs.toggle(scope: rankingPinScope, id: choice.value)
                                        if !pinned(choice) { option = choice.value }
                                    }
                            }
                        }
                    }
                    .padding(.horizontal, Layout.gutter)
                    #else
                    SourceStrip(items: orderedOptions(info).map { .init(id: $0.value, name: info.text($0.text), pinned: pinned($0)) },
                                selection: option ?? "", select: { option = $0 },
                                actions: { id in AnyView(PinTabButton(pinned: store.pinnedTabs.contains(scope: rankingPinScope, id: id)) {
                                    store.pinnedTabs.toggle(scope: rankingPinScope, id: id)
                                    if store.pinnedTabs.contains(scope: rankingPinScope, id: id) { option = id }
                                }) })
                        .padding(.horizontal, Layout.gutter)
                    #endif
                    if info.rankingOptions.isEmpty {
                        EmptyResults(symbol: "chart.bar", title: L10n.text("No Results"))
                    } else if let option {
                        MangaComicGrid(load: { cursor in try await MangaRuntime.shared.ranking(source, option: option, cursor: cursor) },
                                       id: [source, option].map { "\($0.count):\($0)" }.joined(separator: "|"))
                    }
                } else if let failure {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                 action: L10n.text("Try Again")) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(L10n.text("Ranking"))
        .task { if info == nil { await load() } }
    }

    private func load() async {
        failure = nil
        do { info = try await MangaRuntime.shared.info(source) }
        catch is CancellationError { return }
        catch { failure = error.mangaMessage }
        if option == nil, let info { option = orderedOptions(info).first?.value }
    }
}

// MARK: - Search

/// A source that failed a search, and why.
struct MangaSearchMiss: Identifiable {
    /// The source's key.
    let id: String
    let name: String
    let message: String
}

#if os(tvOS)
/// Apple TV: the sources that failed a comic search and why. Each opens its settings, where one that wants an account
/// signs in.
private struct MangaSearchMissesView: View {
    let query: String
    let misses: [MangaSearchMiss]
    var body: some View {
        TVSettingsListPage(symbol: "exclamationmark.triangle", title: L10n.text("%lld sources didn't answer", misses.count), subtitle: "“\(query)”") {
            TVSettingsColumns {
                ForEach(misses) { miss in
                    RouteLink { MangaSourceSettingsView(key: miss.id) } label: {
                        HStack(spacing: 18) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ContentText.display(miss.name)).font(.system(size: 29, weight: .medium)).lineLimit(1)
                                Text(miss.message.replacingOccurrences(of: "\n", with: " ")).font(.system(size: 23)).foregroundStyle(.secondary)
                                    .lineLimit(2, reservesSpace: true)
                            }
                            Spacer(minLength: 16)
                            Image(systemName: "chevron.right").font(.system(size: 22, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .glassRow()
                }
            }
        }
    }
}
#endif

/// Searches every installed source and shows one combined list. Each card keeps its source name as its caption, so
/// hits from different sources stay distinguishable; the sources are asked independently, so a slow or failing one
/// never holds back the others.
struct MangaSearchView: View {
    @State private var store = MangaStore.shared
    @AppStorage("mangaSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    @State private var query = ""
    @State private var submitted = ""
    @State private var attempt = 0
    @State private var comics: [MangaComic] = []
    @State private var failures: [MangaSearchMiss] = []
    @State private var searched = 0
    @State private var total = 0
    @State private var loading = false
    @State private var loadedID: String?
    @State private var generation = 0
    /// The search in flight, held so a new word (or clearing the field) cancels it at once instead of
    /// whenever its next source happens to answer.
    @State private var running: Task<Void, Never>?

    #if os(tvOS)
    private let searchSpacing: CGFloat = 36
    #else
    private let searchSpacing = Layout.sectionSpacing
    #endif
    private var searchID: String { "\(submitted)|\(attempt)" }
    private var allFailed: Bool { total > 0 && searched >= total && comics.isEmpty && failures.count == total }

    /// `asked`: words to search for as it opens (a book on someone's profile).
    init(asked: String = "") {
        _query = State(initialValue: asked)
        _submitted = State(initialValue: asked)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: searchSpacing) {
                // The same choices, in the same place, as Search Books (#10039).
                #if os(tvOS)
                HStack(spacing: 24) {
                    dimensionPicker
                    modePicker
                    Spacer(minLength: 24)
                }
                .frame(minHeight: 66)
                .padding(.horizontal, Layout.gutter)
                .tvFocusSection()
                #else
                dimensionPicker.padding(.horizontal, Layout.gutter)
                modePicker.padding(.horizontal, Layout.gutter)
                #endif
                #if os(tvOS)
                let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty {
                    // How the search is going shares the word's line, so the covers come right under it.
                    HStack(spacing: 20) {
                        SearchQueryButton(query: typed) { remember(typed); submit() }
                        Spacer(minLength: 24)
                        if !submitted.isEmpty, !store.sources.isEmpty { searchState }
                    }
                    .frame(minHeight: 66)
                    .padding(.horizontal, Layout.gutter)
                    .tvFocusSection()
                }
                #endif
                if submitted.isEmpty {
                    recentSearches { item in
                        query = item
                        submit(force: true)
                    }
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search Comics"),
                                 message: L10n.text("Searches all %d installed sources.", store.visibleSources.count))
                } else if store.sources.isEmpty {
                    EmptyResults(symbol: "books.vertical", title: L10n.text("No Comic Sources"),
                                 message: L10n.text("Add comic sources under Sources › Comic Sources to read comics here."))
                } else {
                    #if !os(tvOS)
                    if !failures.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(L10n.text("Search failed"), systemImage: "exclamationmark.triangle")
                            Text(failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout).lineLimit(3)
                        .padding(.horizontal, Layout.gutter)
                        .accessibilityIdentifier("manga.search.failures")
                    }
                    #endif
                    if comics.isEmpty {
                        if loading {
                            VStack(spacing: 10) {
                                ProgressView()
                                Text(L10n.text("Searching %@ of %@ sources", "\(searched)", "\(total)"))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity).padding(.top, 60)
                        } else if allFailed {
                            EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"),
                                         message: L10n.text("Search failed"), action: L10n.text("Try Again")) { retry() }
                        } else {
                            EmptyResults(symbol: "books.vertical", title: L10n.text("No Comics"),
                                         message: L10n.text("No results"))
                        }
                    } else {
                        #if !os(tvOS)
                        // How far the search is stays in sight once covers are there (#10304).
                        if loading {
                            HStack(spacing: 8) {
                                ProgressView().appControlSize(.small)
                                Text(L10n.text("Searching %@ of %@ sources", "\(searched)", "\(total)"))
                                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(.horizontal, Layout.gutter)
                            .transition(.opacity)
                            .accessibilityIdentifier("manga.search.progress")
                        }
                        #endif
                        LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                            ForEach(comics, id: \.listID) { comic in
                                MangaComicLink(comic: comic, showsSource: true)
                            }
                        }
                        .padding(.horizontal, Layout.gutter)
                        .accessibilityIdentifier("manga.search.results")
                        if loading {
                            ProgressView().frame(maxWidth: .infinity).padding(24)
                        }
                    }
                }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .catalogSearchable(text: $query, prompt: L10n.text("Comic title or author"))
        .onSearchSubmit { submit(force: true) }
        // Clearing the field usually never submits, so watch the text itself: a trimmed-empty query
        // cancels the search and clears the page at once, not whenever a submit happens to follow.
        .onChange(of: query) { _, text in
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { clearSearch() }
        }
        #if os(tvOS)
        // The tvOS keyboard has no return key that submits: search as the text settles.
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { submit() }
        }
        #endif
        .screenTitle(L10n.text("Search Comics"))
        // A different choice searches again with it, as Search Books does.
        .onChange(of: store.searchDimension) { _, _ in if !submitted.isEmpty { retry() } }
        .onChange(of: store.searchMode) { _, _ in if !submitted.isEmpty { retry() } }
        .task(id: searchID) {
            #if DEBUG
            if let text = UserDefaults.standard.string(forKey: "qaMangaQuery"), submitted.isEmpty {
                query = text; submitted = text
                return
            }
            #endif
            guard !submitted.isEmpty, !store.sources.isEmpty, loadedID != searchID else { return }
            loadedID = searchID
            comics = []; failures = []; searched = 0; total = store.visibleSources.count; loading = true
            // The replaced search is cancelled now, but not drained: generations share one
            // `SearchWidths` lane (`MangaSearchLane`), so the two groups together never hold more
            // runtimes than the width allows (#8116), and each place an old source frees goes to the
            // latest word at once instead of waiting for the slowest old source to answer.
            running?.cancel()
            let keyword = submitted
            let mine = generation
            let task = Task { await search(keyword: keyword, mine: mine) }
            running = task
            await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
        }
    }

    /// A new word starts a search; submitting the same word again (or Try Again) starts a fresh one. The tvOS
    /// settle timer calls this without `force`, so typing the same word does not keep restarting the search.
    private func submit(force: Bool = false) {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            clearSearch()
            return
        }
        if force { remember(key) }
        if key == submitted {
            if force {
                generation += 1
                running?.cancel()
                attempt += 1
            }
        } else {
            generation += 1
            running?.cancel()
            submitted = key; attempt = 0
        }
    }

    #if os(tvOS)
    /// At the end of the word's line: how far the search is, then how many sources failed, which opens their reasons. The
    /// reasons used to stand over the covers under "Search failed", though other sources had answered (QA, 12-22).
    @ViewBuilder private var searchState: some View {
        if loading, !comics.isEmpty {
            HStack(spacing: 14) {
                ProgressView()
                Text(L10n.text("Searching %@ of %@ sources", "\(searched)", "\(total)"))
                    .font(.system(size: 25)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
        } else if !loading, !failures.isEmpty {
            RouteLink { MangaSearchMissesView(query: submitted, misses: failures) } label: {
                Label(L10n.text("%lld sources didn't answer", failures.count), systemImage: "exclamationmark.triangle").lineLimit(1)
            }
            .glassPill()
            .accessibilityIdentifier("manga.search.failures")
        }
    }
    #endif

    /// What the search matches: the title, or the author (#10039), as Search Books offers.
    private var dimensionPicker: some View {
        Picker(L10n.text("Search By"), selection: $store.searchDimension) {
            Text(L10n.text("Title")).tag(CatalogSearchDimension.title)
            Text(L10n.text("Author")).tag(CatalogSearchDimension.author)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
        .accessibilityIdentifier("manga.search.dimension")
    }

    private var modePicker: some View {
        Picker(L10n.text("Search Mode"), selection: $store.searchMode) {
            Text(L10n.text("Fuzzy")).tag(CatalogSearchMode.fuzzy)
            Text(L10n.text("Exact")).tag(CatalogSearchMode.exact)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
        .accessibilityIdentifier("manga.search.mode")
    }

    private var history: [String] { SearchHistory.decode(historyData) }

    /// Notes a search the viewer asked for (Return, or a past one picked), newest first, once each,
    /// twenty deep, as on the video, music and live pages. Incognito searches are not noted (#3021);
    /// the tvOS settle timer submits without `force`, so half-typed words are not noted either.
    private func remember(_ text: String) {
        guard Incognito.remembers(.manga) else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: history))
    }

    /// Past searches, one tap each, above the empty page: a title searched yesterday is searched
    /// again without typing it. Long press forgets one; Clear forgets all.
    @ViewBuilder private func recentSearches(pick: @escaping (String) -> Void) -> some View {
        RecentSearches(history: history, clear: { historyData = Data() },
                       remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: history)) },
                       pick: pick)
            .padding(.horizontal, Layout.gutter)
    }

    private func retry() {
        generation += 1
        running?.cancel()
        attempt += 1
    }

    /// Clearing the field clears the page, as Search This Source does: the old word's results do not
    /// stay under an empty field, and its search stops now. Reached from the text changing (clearing
    /// usually never submits) as well as from an empty submit.
    private func clearSearch() {
        guard !submitted.isEmpty else { return }
        generation += 1
        running?.cancel()
        running = nil
        submitted = ""; attempt = 0
        comics = []; failures = []; searched = 0; total = 0; loading = false; loadedID = nil
    }

    /// A source yields its titles first, then prepares covers before taking another
    /// source. The shared lane bounds both operations across replacement searches.
    private func search(keyword: String, mine: Int) async {
        guard !Task.isCancelled, generation == mine else { return }
        let sources = store.visibleSources
        // The Title/Author and Fuzzy/Exact choices filter each source's answers as they land, as in
        // Search Books; a comic's subtitle is where its author usually is (#10039).
        let matcher = CatalogSearchMatcher(keyword: keyword, dimension: store.searchDimension, mode: store.searchMode)
        defer { if generation == mine { loading = false } }
        let width = SearchWidths.width(.javascript)
        await withTaskGroup(of: (MangaInstalledSource, Result<[MangaComic], MangaSearchFailure>)?.self) { group in
            var next = 0
            var known = Set<MangaComic.ListID>()
            var near: [MangaComic.ListID: Int] = [:]
            for source in sources.prefix(width) {
                group.addTask { await Self.search(source, keyword: keyword, generation: mine, width: width) }
                next += 1
            }
            for await result in group {
                guard !Task.isCancelled, generation == mine else { group.cancelAll(); return }
                if let (source, result) = result {
                    searched += 1
                    if searched >= total { withAnimation(.smooth) { loading = false } }
                    switch result {
                    case .success(let found):
                        let fresh = found.filter { matcher.matches(name: $0.title, author: $0.subtitle) && known.insert($0.listID).inserted }
                        if !fresh.isEmpty {
                            let key = source.key, urls = fresh.map(\.cover)
                            let token = MangaImages.shared.expectCoverPreparation(source: key, urls: urls)
                            group.addTask {
                                defer { MangaImages.shared.finishCoverPreparation(source: key, token: token) }
                                await MangaImages.shared.prepareCovers(source: key, urls: urls, generation: mine, width: width)
                                return nil
                            }
                            // The comic searched for first, whichever source answers first (#10301).
                            for comic in fresh { near[comic.listID] = SearchTitleGroups.distance(title: comic.title, keyword: keyword) }
                            let now = comics + fresh
                            comics = (0...2).flatMap { place in now.filter { near[$0.listID] ?? 2 == place } }
                            continue
                        }
                    case .failure(let failure): failures.append(MangaSearchMiss(id: source.key, name: source.name, message: failure.message))
                    }
                }
                if next < sources.count {
                    let source = sources[next]
                    group.addTask { await Self.search(source, keyword: keyword, generation: mine, width: width) }
                    next += 1
                }
            }
        }
    }

    private nonisolated static func search(_ source: MangaInstalledSource, keyword: String, generation: Int,
                                           width: Int) async -> (MangaInstalledSource, Result<[MangaComic], MangaSearchFailure>) {
        // One place in the shared lane for info and search: that is the runtime
        // the width bounds. A search replaced while queued never takes a place at all.
        guard await MangaSearchLane.shared.acquire(generation: generation, width: width) else {
            return (source, .success([]))
        }
        let result: Result<[MangaComic], MangaSearchFailure>
        if Task.isCancelled {
            result = .success([])
        } else {
            do {
                // One runtime start for both calls: a runtime closed in between to make room would start again.
                let comics = try await MangaRuntime.shared.holding(source.key) { () async throws -> [MangaComic] in
                    let info = try await MangaRuntime.shared.info(source.key)
                    // Replaced while the info was loading: stop before searching or preparing covers
                    // for a word nobody is looking at any more.
                    try Task.checkCancellation()
                    guard info.canSearch else { return [] }
                    let page = try await MangaRuntime.shared.search(source.key, keyword: keyword,
                        options: MangaOptionRows.defaults(info.searchOptions).map(Optional.some), cursor: nil)
                    try Task.checkCancellation()
                    return page.comics
                }
                result = .success(comics)
            } catch is CancellationError {
                result = .success([])
            } catch {
                result = .failure(MangaSearchFailure(message: error.mangaMessage))
            }
        }
        await MangaSearchLane.shared.release()
        return (source, result)
    }
}

/// Searches one chosen source rather than every installed one (#4098). Reached from that source's browse page, so
/// viewers who already know where a title lives don't have to pick it out of the all-sources shelves. Reuses the
/// results view (and its search options) that a shelf's "See All" already opens.
struct MangaSourceSearchView: View {
    let source: String
    @AppStorage("mangaSearchHistory", store: Profiles.shared.currentDefaults) private var historyData = Data()
    @State private var query = ""
    @State private var submitted = ""
    /// The source's search filters, on show before a word is searched and kept from one search to the next.
    @State private var info: MangaSourceInfo?
    @State private var filters: [String] = []

    private var history: [String] { SearchHistory.decode(historyData) }

    /// The same past searches as the all-sources page (one history for comic searching), noted the
    /// same way: Return or a picked word, never in incognito (#3021).
    private func remember(_ text: String) {
        guard Incognito.remembers(.manga) else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: history))
    }

    var body: some View {
        Group {
            if submitted.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        if let info, !info.searchOptions.isEmpty {
                            VStack(alignment: .leading, spacing: Layout.headerSpacing) { MangaOptionRows(options: info.searchOptions, info: info, values: $filters) }
                        }
                        RecentSearches(history: history, clear: { historyData = Data() },
                                       remove: { historyData = SearchHistory.encode(SearchHistory.removing($0, from: history)) }) { item in
                            query = item
                            remember(item)
                            submitted = item
                        }
                        .padding(.horizontal, Layout.gutter)
                        EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search This Source"),
                                     message: L10n.text("Search this source by comic title or author."))
                    }
                    .padding(.vertical, Layout.gutter)
                    .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
                }
            } else {
                MangaSourceResults(source: source, keyword: submitted, values: $filters)
            }
        }
        .task { if info == nil { info = try? await MangaRuntime.shared.info(source); if filters.isEmpty, let info { filters = MangaOptionRows.defaults(info.searchOptions) } } }
        #if os(tvOS)
        .safeAreaInset(edge: .top, alignment: .leading) {
            let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty {
                SearchQueryButton(query: typed) { remember(typed); submitted = typed }
                    .padding(.horizontal, Layout.gutter)
            }
        }
        #endif
        .catalogSearchable(text: $query, prompt: L10n.text("Comic title or author"))
        .onSearchSubmit {
            submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
            remember(submitted)
        }
        // Clearing the field usually never submits: a trimmed-empty query drops the results (and with
        // them their load) at once, instead of leaving the old word's page under an empty field.
        .onChange(of: query) { _, text in
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { submitted = "" }
        }
        #if os(tvOS)
        // The tvOS keyboard has no return key that submits: search as the text settles.
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        #endif
        .screenTitle(L10n.text("Search This Source"))
    }
}

/// One source's search results, with its search options.
struct MangaSourceResults: View {
    let source: String
    let keyword: String
    /// The search page's own filters; a page opened from a tag or a shelf has its own.
    private let shared: Binding<[String]>?
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    @State private var own: [String] = []
    private var values: [String] { get { shared?.wrappedValue ?? own } nonmutating set { if let shared { shared.wrappedValue = newValue } else { own = newValue } } }

    init(source: String, keyword: String, values: Binding<[String]>? = nil) {
        self.source = source; self.keyword = keyword; shared = values
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let info {
                    MangaOptionRows(options: info.searchOptions, info: info, values: shared ?? $own)
                    MangaComicGrid(load: { cursor in
                        try await MangaRuntime.shared.search(source, keyword: keyword, options: values.map(Optional.some), cursor: cursor)
                    }, id: ([source, keyword] + values).map { "\($0.count):\($0)" }.joined(separator: "|"))
                } else if let failure {
                    EmptyResults(symbol: "exclamationmark.triangle", title: L10n.text("Unable to Load"), message: failure,
                                 action: L10n.text("Try Again")) { Task { await load() } }
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding(.vertical, Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(keyword)
        .task { if info == nil { await load() } }
    }

    private func load() async {
        failure = nil
        do { info = try await MangaRuntime.shared.info(source) }
        catch is CancellationError { return }
        catch { failure = error.mangaMessage }
        if values.isEmpty, let info { values = MangaOptionRows.defaults(info.searchOptions) }
    }
}

enum MangaProgressText {
    static func short(_ progress: MangaLibrary.Progress) -> String {
        let page = L10n.text("p. %d", progress.page + 1)
        return progress.chapterTitle.isEmpty ? page : "\(progress.chapterTitle) · \(page)"
    }
    /// New-chapter counts by comic identity, for the covers' badges.
    @MainActor static func newCounts(_ comics: [MangaComic]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for comic in comics {
            let count = MangaStore.shared.newChapters(comic)
            if count > 0 { counts[comic.identity] = count }
        }
        return counts
    }
    /// Chapters left by comic identity, for the covers' other badge (#10023).
    @MainActor static func remainingCounts() -> [String: Int] {
        Dictionary(MangaStore.shared.history.map { ($0.id, $0.remainingChapters) }, uniquingKeysWith: { first, _ in first })
    }
    /// "3 new" under the favorites that have new chapters, by comic.
    @MainActor static func updates(_ comics: [MangaComic]) -> [String: String] {
        var captions: [String: String] = [:]
        for comic in comics {
            let count = MangaStore.shared.newChapters(comic)
            if count > 0 { captions[comic.identity] = L10n.text("%d new", count) }
        }
        return captions
    }
}

/// Wrapping rows of chips; `centered` centres each row (the creators under a centred title).
struct MangaFlow: SwiftUI.Layout {
    var spacing: CGFloat = 8
    var centered = false
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX + (centered ? max(0, (bounds.width - row.width) / 2) : 0)
            for index in row.items {
                let size = Self.size(subviews[index], within: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for index in subviews.indices {
            let size = Self.size(subviews[index], within: width)
            if !current.items.isEmpty, current.width + spacing + size.width > width { rows.append(current); current = ([], 0, 0) }
            current.width += (current.items.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.items.append(index)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
    /// A chip's own size, or as wide as a row when it is longer (a long name truncates instead of running off).
    private static func size(_ subview: LayoutSubview, within width: CGFloat) -> CGSize {
        let size = subview.sizeThatFits(.unspecified)
        guard width.isFinite, size.width > width else { return size }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
}

#if !os(tvOS)
/// The source's name as a capsule that switches to another installed source (they are managed in
/// Settings), as the Novels page's capsule does (#9914).
private struct MangaSourceSwitch: View {
    let name: String
    @State private var store = MangaStore.shared
    @State private var choosing = false
    private static func color(_ key: String) -> Color { Color(hue: MangaBookshelf.build(key, salt: 5), saturation: 0.55, brightness: 0.68) }
    var body: some View {
        #if os(iOS)
        // A list rather than a menu, as the Novels page has (#4020): a menu of many sources cannot be opened on the
        // one in use, and the list can (#10511).
        Button { choosing = true } label: { capsule }
            .buttonStyle(.plain).tint(.primary)
            .layoutPriority(1)
            .accessibilityValue(name)
            .accessibilityLabel(L10n.text("Switch Source"))
            .accessibilityIdentifier("manga.source.switch")
            .sheet(isPresented: $choosing) { MangaSourcePicker() }
        #else
        menu
        #endif
    }

    private var menu: some View {
        Menu {
            Picker(L10n.text("Comic Sources"), selection: Binding(get: { store.currentSource?.key ?? "" }, set: { store.selectedSource = $0 })) {
                ForEach(store.visibleSources) { Text(ContentText.display($0.name)).tag($0.key) }
            }
            .pickerStyle(.inline)
        } label: { capsule }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).tint(.primary)
        .layoutPriority(1)
        .accessibilityValue(name)
        #if os(macOS)
        .help(L10n.text("Switch Source"))
        #endif
        .accessibilityLabel(L10n.text("Switch Source"))
        .accessibilityIdentifier("manga.source.switch")
    }

    private var capsule: some View {
        HStack(spacing: 7) {
            // Sources carry no picture of their own: a round letter in a colour that is always theirs.
            Text(verbatim: String(name.first ?? "?")).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(Self.color(store.currentSource?.key ?? name), in: Circle())
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
        .padding(.leading, 8).padding(.trailing, 14).frame(height: SourceStrip.controlSize)
        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
        .contentShape(Capsule())
    }
}

#if os(iOS)
/// iPhone and iPad's Switch Source: every visible comic source as a row, the one being browsed ticked, opening on it
/// rather than at the top of a long list (#10511).
private struct MangaSourcePicker: View {
    @State private var store = MangaStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    /// The source in use has been on screen since the list opened.
    @State private var currentShown = false

    private var shown: [MangaInstalledSource] {
        store.visibleSources.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let current = store.currentSource?.key
        let target = query.isEmpty ? SourcePickerScroll.target(picked: current, visibleKeys: shown.map(\.key)) : nil
        MusicSheet(title: L10n.text("Comic Sources"), symbol: "books.vertical") {
            ScrollViewReader { proxy in
                List {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(L10n.text("Search Sources"), text: $query)
                                .textFieldStyle(.plain)
                                .autocorrectionDisabled()
                                .submitLabel(.search)
                                .accessibilityIdentifier("manga.source.search")
                        }
                    }
                    Section {
                        ForEach(shown) { source in
                            Button {
                                store.selectedSource = source.key
                                dismiss()
                            } label: {
                                HStack {
                                    Text(ContentText.display(source.name))
                                    Spacer()
                                    if source.key == current { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(source.key)
                            .onAppear { if source.key == current { currentShown = true } }
                        }
                    }
                }
                // As in the video source picker (#9625): ask again until the lazy rows are laid out.
                .task(id: target) {
                    guard let target, !currentShown else { return }
                    for _ in 0..<12 {
                        await Task.yield()
                        proxy.scrollTo(target, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(100))
                        if currentShown || Task.isCancelled { return }
                    }
                }
            }
        }
        // Half height first, as the video source picker opens: switching source was a small window
        // before it became this list (#10511), and a full-screen sheet is more than picking a name
        // needs (#10808). Pull up for the whole list.
        .presentationDetents([.medium, .large])
        // One background at both heights (#11420): without it, the half-height sheet is transparent
        // glass over the comic page and the full-height one turns white, so pulling it up changes
        // the picker's whole look. The grouped background is what its list already sits on, as the
        // Discover detail sheets set theirs.
        .presentationBackground(Color.groupedBackground(colorScheme))
        .presentationDragIndicator(.visible)
    }
}
#endif
#endif

/// One source's search failure in the combined comic search, as the message shown under the results: `Result`
/// needs an `Error`, and a plain `String` isn't one.
private struct MangaSearchFailure: Error {
    let message: String
}

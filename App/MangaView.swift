import SwiftUI
import TVCore

/// The Manga section: what the viewer is reading and saved, then the chosen Venera source's explore pages.
struct MangaView: View {
    @State private var store = MangaStore.shared
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Group {
            if store.sources.isEmpty && store.history.isEmpty && store.favorites.isEmpty && CloudComicLibraries.shared.libraries.isEmpty {
                MangaWelcome()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        if !store.history.isEmpty {
                            let history = Array(store.history.prefix(20))
                            let captions = Dictionary(history.map { ($0.id, MangaProgressText.short($0)) }, uniquingKeysWith: { a, _ in a })
                            MangaShelfRow(title: L10n.text("Continue Reading"), comics: history.map(\.comic), captions: captions,
                                          route: Route { AnyView(MangaLibraryView(kind: .history)) }) { comic in
                                MangaComicLink(comic: comic, caption: captions[comic.identity])
                                    // The same removal the full Continue Reading list offers: long press on iOS/tvOS,
                                    // right click on the Mac. Without it this shelf could only open a comic, never remove one.
                                    .contextMenu {
                                        if let progress = store.history.first(where: { $0.id == comic.identity }) {
                                            Button(L10n.text("Remove from History"), menuIcon: "trash", role: .destructive) {
                                                store.forget(progress)
                                            }
                                        }
                                    }
                            }
                        }
                        if !store.favorites.isEmpty {
                            // Those with new chapters first, saying how many (#1105).
                            let favorites = store.favoritesByUpdates.prefix(30)
                            MangaShelfRow(title: L10n.text("Favorites"), comics: favorites.map(\.comic),
                                          captions: MangaProgressText.updates(favorites.map(\.comic)), showsSource: store.sources.count > 1,
                                          newChapters: MangaProgressText.newCounts(favorites.map(\.comic)),
                                          route: Route { AnyView(MangaLibraryView(kind: .favorites)) })
                        }
                        if !store.bookmarks.isEmpty {
                            // Comics with bookmarked chapters (#3721), each under its latest; its page lists them all.
                            let latest = MangaLibrary.bookmarkedComics(store.bookmarks).prefix(30)
                            MangaShelfRow(title: L10n.text("Bookmarks"), comics: latest.map(\.comic),
                                          captions: Dictionary(latest.map { ($0.comic.identity, $0.chapterTitle) }, uniquingKeysWith: { a, _ in a }),
                                          route: Route { AnyView(MangaLibraryView(kind: .bookmarks)) })
                        }
                        #if !os(tvOS)
                        // Comics with chapters cached to read offline (#3700).
                        MangaCachedShelf()
                        #endif
                        // Folders of Cloud Files kept as comic libraries.
                        CloudComicLibrariesShelf()
                        if store.sources.isEmpty && CloudComicLibraries.shared.libraries.isEmpty {
                            EmptyResults(symbol: "books.vertical", title: L10n.text("No Comic Sources"),
                                         message: L10n.text("Add comic sources under Sources › Comic Sources to read comics here."))
                        } else if !store.sources.isEmpty {
                            #if os(tvOS)
                            MangaSourceBar()
                            #endif
                            if let source = store.currentSource {
                                MangaSourceBrowse(source: source.key, revision: source.revision)
                            }
                        }
                    }
                    .padding(.vertical, Layout.gutter)
                    // Leading: with nothing wider under it, the source's heading was centred on the page (#3851).
                    .frame(maxWidth: Layout.maxWidth, alignment: .leading).frame(maxWidth: .infinity)
                }
            }
        }
        .background { Backdrop() }
        .modifier(MangaNoticeBanner())
        .tabTitle(L10n.text("Manga"))
        #if !os(tvOS)
        .toolbar {
            ToolbarItemGroup {
                if !store.sources.isEmpty {
                    RouteLink { MangaSearchView() } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel(L10n.text("Search"))
                }
            }
        }
        #endif
        .onAppear { store.checkUpdates() }
        #if DEBUG
        .task { await MangaQA.start(openRoute: openRoute) }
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

/// The installed sources as chips; the chosen one fills the page under it.
private struct MangaSourceBar: View {
    @State private var store = MangaStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            SectionHeader(title: L10n.text("Comic Sources")).padding(.horizontal, Layout.gutter)
            ChipRow {
                HStack(spacing: 10) {
                    #if os(tvOS)
                    // First, where it is seen: after the sources it was off the screen with several installed (#1276).
                    RouteLink { MangaSearchView() } label: { Label(L10n.text("Search"), systemImage: "magnifyingglass") }.mangaPill()
                    #endif
                    ForEach(store.sources) { source in
                        Chip(title: source.name, selected: source.key == store.currentSource?.key) { store.selectedSource = source.key }
                    }
                }
            }
            .padding(.horizontal, Layout.gutter)
        }
        .tvFocusSection()
    }
}

/// One source's explore pages (shelves or a grid), with its categories and ranking a tap away.
struct MangaSourceBrowse: View {
    let source: String
    let revision: String
    @Environment(Store.self) private var store
    @Environment(\.openRoute) private var openRoute
    @State private var loadedInfo: MangaSourceInfo?
    @State private var infoRequest = UUID()
    @State private var failure: String?
    @State private var page = 0
    @State private var shelves: [MangaShelf] = []
    @State private var shelfRequest: UUID?
    /// The cover-header batch behind the shelves shown, cancelled when they are replaced.
    @State private var shelfPrepareTask: Task<Void, Never>?
    private var loadingShelves: Bool { shelfRequest != nil }
    /// The explore page the shelves hold, so coming back to this tab does not fetch them again (#4711).
    @State private var loadedPage: Int?
    @State private var shelfFailure: (page: Int, message: String)?
    /// The source (and its revision) the state above belongs to. This view keeps one identity across
    /// sources — it holds the switch menu, and tearing its host down while the menu dismisses froze
    /// the page — so a new source resets the state instead of rebuilding the view.
    private struct SourceID: Hashable {
        let key: String
        let revision: String
    }
    private var sourceID: SourceID { SourceID(key: source, revision: revision) }
    @State private var loadedSource: SourceID?
    private var info: MangaSourceInfo? { loadedSource == sourceID ? loadedInfo : nil }

    private var explorePinScope: String { PinnedTabs.scope(kind: "mangaExplore", owner: source) }
    /// The explore pages as (position, page) pairs — `page` selects and loads by the source's own index, which is
    /// fixed by the source's config and so is the pin's identity too — with the pinned ones first.
    private func orderedExplore(_ info: MangaSourceInfo) -> [EnumeratedSequence<[MangaSourceInfo.ExplorePage]>.Element] {
        store.pinnedTabs.arrange(Array(info.explore.enumerated()), scope: explorePinScope, id: { "\($0.offset)" })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.headerSpacing) {
            #if os(tvOS)
            if let info { header(info) }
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
            loadedInfo = nil; failure = nil; page = 0
            shelfPrepareTask?.cancel(); shelfPrepareTask = nil
            shelves = []; shelfRequest = nil; loadedPage = nil; shelfFailure = nil
            await load()
        }
    }

    private func load() async {
        guard !Task.isCancelled, loadedSource == sourceID else { return }
        let request = UUID()
        infoRequest = request
        failure = nil
        do {
            let loaded = try await MangaRuntime.shared.info(source)
            guard !Task.isCancelled, infoRequest == request, loadedSource == sourceID else { return }
            loadedInfo = loaded
        } catch is CancellationError { return }
        catch {
            guard !Task.isCancelled, infoRequest == request, loadedSource == sourceID else { return }
            failure = error.mangaMessage
        }
        if page == 0, let info, let pin = store.pinnedTabs.firstPinned(Array(info.explore.enumerated()), scope: explorePinScope, id: { "\($0.offset)" }) {
            page = pin.offset
        }
    }

    #if !os(tvOS)
    /// As the Music page's source bar: a heading, then the source's name as a glass capsule (its chevron opens the
    /// categories), the round switch beside it for another source, and Search This Source at the end. A source with
    /// several explore pages lists them under it. Until the source answers it has its installed name and the switch.
    private var phoneHeader: some View {
        let hasCategories = info.map { !$0.categoryParts.isEmpty || !$0.rankingOptions.isEmpty } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Browse Comics")).font(.system(size: DiscoverLayout.heading, weight: .semibold)).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Button {
                    if hasCategories { openRoute?(Route { AnyView(MangaCategoriesView(source: source)) }) }
                } label: {
                    HStack(spacing: 6) {
                        Text(ContentText.display(info?.name ?? MangaStore.shared.name(of: source))).lineLimit(1)
                        if hasCategories { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: SourceStrip.controlSize)
                    .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .accessibilityIdentifier("manga.source.open")
                MangaSourceSwitch()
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
                SourceStrip(items: orderedExplore(info).map { .init(id: "\($0.offset)", name: info.text($0.element.title),
                                                                   pinned: store.pinnedTabs.contains(scope: explorePinScope, id: "\($0.offset)")) },
                            selection: "\(page)", select: { page = Int($0) ?? 0 },
                            actions: { id in AnyView(PinTabButton(pinned: store.pinnedTabs.contains(scope: explorePinScope, id: id)) {
                                store.pinnedTabs.toggle(scope: explorePinScope, id: id)
                                if store.pinnedTabs.contains(scope: explorePinScope, id: id) { page = Int(id) ?? 0 }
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

    @ViewBuilder private func header(_ info: MangaSourceInfo) -> some View {
        let hasCategories = !info.categoryParts.isEmpty || !info.rankingOptions.isEmpty
        ChipRow {
            HStack(spacing: 10) {
                if info.explore.count > 1 {
                    ForEach(orderedExplore(info), id: \.offset) { index, item in
                        let pinned = store.pinnedTabs.contains(scope: explorePinScope, id: "\(index)")
                        Chip(title: info.text(item.title), selected: index == page, symbol: pinned ? "pin.fill" : nil) { page = index }
                            .pinTabMenu(pinned: pinned) {
                                store.pinnedTabs.toggle(scope: explorePinScope, id: "\(index)")
                                if !pinned { page = index }
                            }
                    }
                }
                // Search this source alone, not every installed one (#4098).
                RouteLink { MangaSourceSearchView(source: source) } label: {
                    Label(L10n.text("Search This Source"), systemImage: "magnifyingglass")
                }
                .mangaPill()
                if hasCategories {
                    RouteLink { MangaCategoriesView(source: source) } label: {
                        Label(info.text(info.categoryTitle ?? "").isEmpty ? L10n.text("Categories") : info.text(info.categoryTitle ?? ""), systemImage: "square.grid.2x2")
                    }
                    .mangaPill()
                }
            }
        }
        .padding(.horizontal, Layout.gutter)
        .tvFocusSection()
    }

    @ViewBuilder private func content(_ info: MangaSourceInfo) -> some View {
        if info.explore.isEmpty {
            EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search This Source"),
                         message: L10n.text("This source has no explore page. Search it, or open its categories."))
        } else {
            let item = info.explore[min(page, info.explore.count - 1)]
            switch item.type {
            case "multiPartPage", "singlePageWithMultiPart":
                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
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
                .task(id: page) { await loadShelves() }
            case "mixed":
                MangaMixedPage(source: source, page: page).id(sourceID).id(page)
            default:
                MangaComicGrid(load: { cursor in try await MangaRuntime.shared.explore(source, page: page, cursor: cursor).page }, id: "\(source)-\(page)").id(sourceID).id(page)
            }
        }
    }

    private func loadShelves() async {
        // The task runs again on every appearance; the page already held needs no refetch (#4711).
        // A failed load records nothing, so Try Again still retries.
        guard !Task.isCancelled, loadedSource == sourceID else { return }
        let requested = page, request = UUID()
        shelfFailure = nil
        if loadedPage == requested {
            shelfRequest = nil
            return
        }
        shelfPrepareTask?.cancel(); shelfPrepareTask = nil
        shelfRequest = request
        func current() -> Bool {
            !Task.isCancelled && shelfRequest == request && loadedSource == sourceID && page == requested
        }
        defer { if current() { shelfRequest = nil } }
        do {
            let result = try await MangaRuntime.shared.explore(source, page: requested, cursor: nil)
            guard current() else { return }
            // The shelves show now; their cover headers (one serial call per cover on a Tachiyomi
            // source) are asked for behind them. The batch is promised before the titles publish, so a
            // visible cover waits for it instead of racing it.
            let urls = result.shelves.flatMap { $0.comics.map(\.cover) }
            let key = source
            let token = MangaImages.shared.expectCoverPreparation(source: key, urls: urls)
            shelfPrepareTask = Task {
                await MangaImages.shared.prepareCovers(source: key, urls: urls)
                MangaImages.shared.finishCoverPreparation(source: key, token: token)
            }
            shelves = result.shelves
            loadedPage = requested
        } catch is CancellationError { return }
        catch {
            guard current() else { return }
            // Not this page any more: going back to the page held before must fetch it again, not show
            // this failure as its shelves.
            shelves = []; shelfFailure = (requested, error.mangaMessage); loadedPage = nil
        }
    }
}

/// A "mixed" explore page: shelves and loose comics, page by page.
private struct MangaMixedPage: View {
    let source: String
    let page: Int
    @State private var shelves: [MangaShelf] = []
    var body: some View {
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(shelves) { shelf in
                MangaShelfRow(title: shelf.title, comics: shelf.comics, route: Route { AnyView(MangaShelfPage(title: shelf.title, comics: shelf.comics)) })
            }
            MangaComicGrid(load: { cursor in
                let result = try await MangaRuntime.shared.explore(source, page: page, cursor: cursor ?? .page(1))
                if cursor == nil { await MainActor.run { shelves = result.shelves } }
                return result.page
            }, id: "\(source)-mixed-\(page)")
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
                    MangaOptionRows(options: info.categoryOptions, info: info, values: $values)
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
        if values.isEmpty, let info { values = MangaOptionRows.defaults(info.categoryOptions) }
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
    @State private var failures: [(name: String, message: String)] = []
    @State private var searched = 0
    @State private var total = 0
    @State private var loading = false
    @State private var loadedID: String?
    @State private var generation = 0
    /// The search in flight, held so a new word (or clearing the field) cancels it at once instead of
    /// whenever its next source happens to answer.
    @State private var running: Task<Void, Never>?

    private var searchID: String { "\(submitted)|\(attempt)" }
    private var allFailed: Bool { total > 0 && searched >= total && comics.isEmpty && failures.count == total }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                #if os(tvOS)
                let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty {
                    SearchQueryButton(query: typed) { remember(typed); submit() }
                        .padding(.horizontal, Layout.gutter)
                }
                #endif
                if submitted.isEmpty {
                    recentSearches { item in
                        query = item
                        submit(force: true)
                    }
                    EmptyResults(symbol: "magnifyingglass", title: L10n.text("Search Comics"),
                                 message: L10n.text("Searches all %d installed sources.", store.sources.count))
                } else if store.sources.isEmpty {
                    EmptyResults(symbol: "books.vertical", title: L10n.text("No Comic Sources"),
                                 message: L10n.text("Add comic sources under Sources › Comic Sources to read comics here."))
                } else {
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
                        LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                            ForEach(comics, id: \.identity) { comic in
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
        .task(id: searchID) {
            #if DEBUG
            if let text = UserDefaults.standard.string(forKey: "qaMangaQuery"), submitted.isEmpty {
                query = text; submitted = text
                return
            }
            #endif
            guard !submitted.isEmpty, !store.sources.isEmpty, loadedID != searchID else { return }
            loadedID = searchID
            comics = []; failures = []; searched = 0; total = store.sources.count; loading = true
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

    private var history: [String] { SearchHistory.decode(historyData) }

    /// Notes a search the viewer asked for (Return, or a past one picked), newest first, once each,
    /// twenty deep, as on the video, music and live pages. Incognito searches are not noted (#3021);
    /// the tvOS settle timer submits without `force`, so half-typed words are not noted either.
    private func remember(_ text: String) {
        guard Incognito.remembers else { return }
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

    /// One lane's work in the combined search: asking a source, or preparing a shown source's cover
    /// headers. Both count against the search width, so preparation never escapes the limit the
    /// searches themselves keep to.
    private enum SearchJob {
        case searched(MangaInstalledSource, Result<[MangaComic], MangaSearchFailure>)
        case prepared(String, UUID)
    }

    /// Asks each source on its own and publishes its titles as soon as they arrive. One source's failure
    /// is kept as a message but never stops the others; the cards carry `sourceKey`, so one combined grid
    /// still says where a hit came from. Returning from a detail page does not search again unless the
    /// words or the retry counter changed. Sources are asked as many at a time as Global Search's
    /// JavaScript lane allows (`SearchWidths`): each one starts its own script runtime, and asking ~150
    /// at once ran an iPad out of memory (#8116). A shown source's cover headers are prepared behind its
    /// titles in a lane of that same width — visible covers wait for the batch, so no placeholder is
    /// fetched ahead of it — and a replaced search cancels its preparations with its searches.
    private func search(keyword: String, mine: Int) async {
        guard !Task.isCancelled, generation == mine else { return }
        let sources = store.sources
        comics = []; failures = []; searched = 0; total = sources.count; loading = true
        defer { if generation == mine { loading = false } }
        let width = max(1, SearchWidths.width(.javascript))
        // Batches promised to shown covers, finished as they end. Whatever is left when this search is
        // replaced is finished then, so no cover waits on a search that is gone.
        var promised: [(String, UUID)] = []
        defer { for (key, token) in promised { MangaImages.shared.finishCoverPreparation(source: key, token: token) } }
        await withTaskGroup(of: SearchJob.self) { group in
            var next = 0
            var running = 0
            var preparing: [(key: String, urls: [String], token: UUID)] = []
            while next < sources.count || !preparing.isEmpty || running > 0 {
                // A shown source's covers first: its titles are already on screen waiting for them.
                while running < width, !preparing.isEmpty || next < sources.count {
                    running += 1
                    if !preparing.isEmpty {
                        let job = preparing.removeFirst()
                        group.addTask {
                            if await MangaSearchLane.shared.acquire(generation: mine, width: width) {
                                await MangaImages.shared.prepareCovers(source: job.key, urls: job.urls)
                                await MangaSearchLane.shared.release()
                            }
                            return .prepared(job.key, job.token)
                        }
                    } else {
                        let source = sources[next]
                        next += 1
                        group.addTask {
                            let (source, result) = await Self.search(source, keyword: keyword, generation: mine, width: width)
                            return .searched(source, result)
                        }
                    }
                }
                guard running > 0, let job = await group.next() else { break }
                running -= 1
                if Task.isCancelled || generation != mine {
                    for (key, token) in promised { MangaImages.shared.finishCoverPreparation(source: key, token: token) }
                    promised = []
                    group.cancelAll()
                    return
                }
                switch job {
                case .prepared(let key, let token):
                    MangaImages.shared.finishCoverPreparation(source: key, token: token)
                    promised.removeAll { $0.1 == token }
                case .searched(let source, let result):
                    searched += 1
                    if searched >= total { loading = false }
                    switch result {
                    case .success(let found):
                        // Promised before the titles publish, so a visible cover waits for the batch
                        // instead of racing it.
                        if !found.isEmpty {
                            let token = MangaImages.shared.expectCoverPreparation(source: source.key, urls: found.map(\.cover))
                            promised.append((source.key, token))
                            preparing.append((source.key, found.map(\.cover), token))
                        }
                        let known = Set(comics.map(\.identity))
                        comics.append(contentsOf: found.filter { !known.contains($0.identity) })
                    case .failure(let failure): failures.append((source.name, failure.message))
                    }
                }
            }
        }
    }

    private nonisolated static func search(_ source: MangaInstalledSource, keyword: String, generation: Int,
                                           width: Int) async -> (MangaInstalledSource, Result<[MangaComic], MangaSearchFailure>) {
        // One place in the shared lane for the whole ask, info and covers included: that is the runtime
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

/// The all-sources comic search's width, shared by every generation of it. A new word used to either run
/// beside the old word's full lane (twice the runtimes the width exists to bound, #8116) or wait for the
/// slowest old source to drain; instead both generations queue here for the same places, the latest
/// generation first, so each place an old source frees serves the new word at once. Cancelling while
/// queued removes the ask before it starts; an ask already running keeps its place until it answers or
/// honours cancellation, which is what bounds the total.
private actor MangaSearchLane {
    static let shared = MangaSearchLane()

    private struct Waiter {
        let id: UUID
        let generation: Int
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var capacity = 1
    private var highestGeneration = Int.min
    private var running = 0
    private var waiters: [Waiter] = []

    /// Takes a place, waiting behind any newer generation already queued. False when cancelled while
    /// waiting (or before starting), in which case no place was taken and none is owed back.
    func acquire(generation: Int, width: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        // The latest generation's width is the lane's: an older ask arriving late must not widen or
        // narrow the lane back to the setting its own search started under. An idle lane forgets the
        // count, so a fresh page (its generation starts over) still picks up a changed width setting.
        if running == 0, waiters.isEmpty { highestGeneration = Int.min }
        if generation >= highestGeneration {
            highestGeneration = generation
            capacity = max(1, width)
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters.append(Waiter(id: id, generation: generation, continuation: continuation))
                promote()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func release() {
        running -= 1
        promote()
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
        promote()
    }

    /// Fills every free place from the queue, latest generation first and first-come within it.
    private func promote() {
        while running < capacity, !waiters.isEmpty {
            var index = 0
            for candidate in waiters.indices where waiters[candidate].generation > waiters[index].generation {
                index = candidate
            }
            let waiter = waiters.remove(at: index)
            running += 1
            waiter.continuation.resume(returning: true)
        }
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

    private var history: [String] { SearchHistory.decode(historyData) }

    /// The same past searches as the all-sources page (one history for comic searching), noted the
    /// same way: Return or a picked word, never in incognito (#3021).
    private func remember(_ text: String) {
        guard Incognito.remembers else { return }
        historyData = SearchHistory.encode(SearchHistory.adding(text, to: history))
    }

    var body: some View {
        Group {
            if submitted.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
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
                MangaSourceResults(source: source, keyword: submitted)
            }
        }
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
    @State private var info: MangaSourceInfo?
    @State private var failure: String?
    @State private var values: [String] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.headerSpacing) {
                if let info {
                    MangaOptionRows(options: info.searchOptions, info: info, values: $values)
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

// MARK: - Library

struct MangaLibraryView: View {
    enum Kind { case favorites, history, bookmarks }
    let kind: Kind
    @State private var store = MangaStore.shared
    var body: some View {
        ScrollView {
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                switch kind {
                case .favorites:
                    ForEach(store.favoritesByUpdates) { favorite in
                        MangaComicLink(comic: favorite.comic, caption: MangaProgressText.updates([favorite.comic])[favorite.id], showsSource: true,
                                       newChapters: store.newChapters(favorite.comic))
                            .contextMenu { Button(L10n.text("Remove from Favorites"), systemImage: "heart.slash", role: .destructive) { store.toggleFavorite(favorite.comic) } }
                    }
                case .history:
                    ForEach(store.history) { progress in
                        MangaComicLink(comic: progress.comic, caption: MangaProgressText.short(progress))
                            .contextMenu { Button(L10n.text("Remove from History"), menuIcon: "trash", role: .destructive) { store.forget(progress) } }
                    }
                case .bookmarks:
                    ForEach(MangaLibrary.bookmarkedComics(store.bookmarks)) { bookmark in
                        MangaComicLink(comic: bookmark.comic, caption: bookmark.chapterTitle)
                    }
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .background { Backdrop() }
        .screenTitle(title)
        #if !os(tvOS)
        .toolbar {
            if kind == .history, !store.history.isEmpty {
                Button(L10n.text("Clear"), role: .destructive) { store.clearHistory() }
            }
            if kind == .favorites, !store.favorites.isEmpty {
                // Ask every favorite's source now, past the six-hour wait: new chapters shouldn't
                // have to wait for the next automatic round to be badged.
                Button { store.checkUpdates(force: true) } label: {
                    if store.checkingUpdates { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(store.checkingUpdates)
                .accessibilityLabel(L10n.text("Check for Updates…"))
            }
        }
        #endif
        .onAppear { if kind == .favorites { store.checkUpdates() } }
    }
}

extension MangaLibraryView {
    var title: String {
        switch kind {
        case .favorites: L10n.text("Favorites")
        case .history: L10n.text("Continue Reading")
        case .bookmarks: L10n.text("Bookmarks")
        }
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
/// The switch beside the source, as Watch Now's: another installed source (they are managed in Settings).
private struct MangaSourceSwitch: View {
    @State private var store = MangaStore.shared
    var body: some View {
        Menu {
            Picker(L10n.text("Comic Sources"), selection: Binding(get: { store.currentSource?.key ?? "" }, set: { store.selectedSource = $0 })) {
                ForEach(store.sources) { Text(ContentText.display($0.name)).tag($0.key) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.left.arrow.right").font(.subheadline.weight(.semibold))
                .frame(width: SourceStrip.controlSize, height: SourceStrip.controlSize)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).tint(.primary)
        .fixedSize()
        #if os(macOS)
        .help(L10n.text("Switch Source"))
        #endif
        .accessibilityLabel(L10n.text("Switch Source"))
        .accessibilityIdentifier("manga.source.switch")
    }
}
#endif

/// One source's search failure in the combined comic search, as the message shown under the results: `Result`
/// needs an `Error`, and a plain `String` isn't one.
private struct MangaSearchFailure: Error {
    let message: String
}

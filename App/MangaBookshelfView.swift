import SwiftUI
import TVCore

/// The Manga page's Library: every comic the viewer keeps, on the bookshelf style they chose.
struct MangaBookshelfView: View {
    @State private var store = MangaStore.shared
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    @Environment(\.openRoute) private var openRoute
    let browse: () -> Void
    #if os(iOS)
    /// Read on from a layout's shelf, where the reader grows out of the book.
    @State private var reading: MangaReading?
    @State private var bookZoom = CoverZoom()
    @Environment(\.coverZoomSpace) private var covers
    #endif

    private var entries: [MangaBookshelf.Entry] {
        #if os(tvOS)
        let cached: [MangaComic] = []
        #else
        let library = ComicDownloadLibrary.shared
        let whole = Set(library.completed.map(\.comic))
        let cached = library.comics.filter { whole.contains($0.id) }.map(\.comic)
        #endif
        return MangaBookshelf.entries(category: category, favorites: store.favorites, history: store.history, bookmarks: store.bookmarks, cached: cached,
                                      updates: store.updates, sort: sort, showsFavorites: showsFavorites, showsHistory: showsHistory)
    }

    var body: some View {
        #if os(iOS)
        LayoutShelf(page: .comics, volumes: LayoutBoard.draws(.comics) ? entries.map(layoutVolume) : [], filter: category == .all ? nil : category.title,
                    does: ["browse": browse, "all": { category = .all }, "refresh": { Task { await store.refreshShelf() } }], book: bookZoom, away: reading != nil) { shelf }
            .fullScreenCover(item: $reading) { MangaReaderView(reading: $0).interactiveDismissDisabled().grows(from: bookZoom).environment(\.coverZoomSpace, covers) }
        #else
        shelf
        #endif
    }
    #if os(iOS)
    private func layoutVolume(_ entry: MangaBookshelf.Entry) -> PageData.Volume {
        let volume = entry.volume, comic = entry.comic
        return .init(id: entry.id, name: ContentText.display(volume.title), author: ContentText.display(volume.detail), poster: URL(string: comic.cover), comic: comic.sourceKey, read: volume.read, total: volume.total, progress: volume.fraction,
                     fresh: volume.newChapters, started: volume.started, place: entry.progress.map(MangaProgressText.short) ?? "",
                     open: { LayoutBoard.handOver { openRoute?(Route { AnyView(MangaDetailView(comic: comic)) }) } }, resume: { readOn(comic) })
    }
    /// Straight into the reader when its chapters are there within a moment. Else the comic's page goes on waiting, or says why not.
    private func readOn(_ comic: MangaComic) {
        let page = { @MainActor in LayoutBoard.handOver { openRoute?(Route { AnyView(MangaDetailView(comic: comic, continuesReading: true)) }) } }
        Task {
            let late = LayoutBoard.late(page)
            let details = try? await MangaRuntime.shared.details(comic.sourceKey, id: comic.id, fresh: false)
            late.cancel()
            guard await !late.value, reading == nil else { return }
            guard let details, !details.chapters.isEmpty else { return page() }
            store.saw(details.chapters.count, of: comic)
            reading = MangaReading(details, of: comic)
        }
    }
    #endif
    private var shelf: some View {
        let entries = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), shelf = self.entries.map(\.volume)
        return BookshelfStage(volumes: shelf, style: style, filter: category == .all ? nil : category.title, clear: { category = .all },
                       refresh: {
                           // The check the toolbar's Check for Updates starts, waited for so the spinner stays while it runs.
                           await store.refreshShelf()
                       },
                       read: { open($0, entries, reads: true) }, details: { open($0, entries, reads: false) }) { volume, label in
            if let entry = entries[volume.id] { RouteLink { MangaDetailView(comic: entry.comic, continuesReading: entry.progress != nil) } label: { label } }
        } menu: { volume in
            if let entry = entries[volume.id] { MangaShelfMenu(entry: entry) }
        } empty: {
            EmptyResults(symbol: category.symbol, title: L10n.text("No Comics"),
                         message: category == .all ? L10n.text("Comics you read or favorite stand on this shelf.") : L10n.text("No comics in “%@”.", category.title),
                         action: category == .all ? L10n.text("Browse Comics") : L10n.text("Show All"), actionSymbol: category == .all ? "safari" : "books.vertical") {
                if category == .all { browse() } else { category = .all }
            }
        } foot: {
            if category == .all, !store.cloudLibraries.libraries.isEmpty {
                // Folders of Cloud Files kept as comic libraries.
                CloudComicLibrariesShelf(libraries: store.cloudLibraries).padding(.top, 28)
            }
        }
    }

    private func open(_ volume: ShelfVolume, _ entries: [String: MangaBookshelf.Entry], reads: Bool) {
        guard let comic = entries[volume.id]?.comic else { return }
        openRoute?(Route { AnyView(MangaDetailView(comic: comic, continuesReading: reads)) })
    }
}

extension MangaBookshelf.Entry {
    @MainActor var volume: ShelfVolume {
        ShelfVolume(id: id, title: comic.title, detail: comic.subtitle.isEmpty ? MangaStore.shared.name(of: comic.sourceKey) : comic.subtitle,
                    cover: .comic(source: comic.sourceKey, url: comic.cover), newChapters: newChapters, read: count?.read, total: count?.total,
                    fraction: fraction, started: progress != nil)
    }
}

#if !os(tvOS)
/// The shelf as a grid to choose from (#10742), as the bookshelf's Select Books page is for novels: every
/// favorite, comic being read and bookmarked comic stands here whatever category or row the shelf itself
/// is showing, a card ticks instead of opening while choosing, and the bar takes the ticked ones off
/// together. Cached-only comics are not here: nothing of theirs is on the shelf to remove, and their
/// chapters are the Cached Comics page's to delete.
struct MangaShelfSelectView: View {
    @State private var store = MangaStore.shared
    @State private var picks = ReadingPicks()
    @State private var started = false
    /// Caching the picked comics whole (#11446): the question, the queueing, and what it came to.
    @State private var confirmsCache = false
    @State private var caching = false
    @State private var cacheNotice: String?
    /// A full shelf is long: a search finds a comic by its title or author, as typed or by pinyin.
    @State private var query = ""
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead

    private var entries: [MangaBookshelf.Entry] {
        MangaBookshelf.entries(category: .all, favorites: store.favorites, history: store.history, bookmarks: store.bookmarks,
                               cached: [], updates: store.updates, sort: sort, showsFavorites: true, showsHistory: true)
    }
    private var shown: [MangaBookshelf.Entry] {
        var shown = picks.filter(entries, key: { $0.comic.sourceKey }, updated: { $0.progress?.updated ?? $0.added ?? .distantPast })
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return shown }
        SourceNameMatch.warm(shown.flatMap { [$0.comic.title, $0.comic.subtitle] })
        shown = shown.filter { SourceNameMatch.matches(typed, $0.comic.title) || SourceNameMatch.matches(typed, $0.comic.subtitle) }
        return shown
    }
    private var sources: [String] { ReadingHistoryFilter.sourceKeys(entries) { $0.comic.sourceKey } }

    var body: some View {
        let shown = shown
        ScrollView {
            ReadingFilterTags(picks: picks, name: store.name(of:)).padding(.top, Layout.gutter)
                .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            if entries.isEmpty {
                EmptyResults(symbol: "books.vertical", title: L10n.text("No Comics"),
                             message: L10n.text("Comics you read or favorite stand on this shelf.")).padding(.top, 60)
            } else if shown.isEmpty, !query.isEmpty {
                EmptyResults.search(query)
            } else if shown.isEmpty, picks.filters {
                EmptyResults(symbol: "line.3.horizontal.decrease", title: L10n.text("No Matches"), action: L10n.text("Show All"),
                             actionSymbol: "xmark") { withAnimation(ContinuousMotion.rows) { picks.showAll() } }
            }
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(shown) { entry in
                    MangaComicLink(comic: entry.comic, caption: entry.progress.map(MangaProgressText.short),
                                   newChapters: entry.newChapters, remainingChapters: entry.progress?.remainingChapters ?? 0)
                        .contextMenu { MangaShelfMenu(entry: entry) }
                        .modifier(ReadingTick(picks: picks, id: entry.id, title: entry.comic.title))
                        #if os(iOS)
                        .background { if picks.editing { ShelfSwipeSelection.coverFrame(entry.id) } }
                        #endif
                }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
            #if os(iOS)
            .modifier(ShelfSwipeSelection(picks: picks, shown: shown.map(\.id)))
            #endif
        }
        .browseSearchable(text: $query, prompt: L10n.text("Comic title or author"))
        .background { Backdrop() }
        .screenTitle(L10n.text("Bookshelf"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                HStack(spacing: 14) {
                    ReadingFilterButton(picks: picks, sources: sources, name: store.name(of:))
                    if picks.editing {
                        Button(L10n.text("Done")) { picks.finish() }.accessibilityIdentifier("manga.shelf.done")
                    } else {
                        Button(L10n.text("Edit")) { picks.editing = true }.accessibilityIdentifier("manga.shelf.edit")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if picks.editing {
                ReadingSelectionBar(picks: picks, shown: shown.map(\.id), action: L10n.text("Remove %lld comics", picks.selected.count),
                                    question: L10n.text("Remove %lld comics from the Bookshelf? Their favorites, reading history and bookmarks go too; cached chapters stay.", picks.selected.count),
                                    confirm: L10n.text("Remove from Bookshelf"), caching: caching, cache: { confirmsCache = true }) {
                    withAnimation(ContinuousMotion.rows) { store.removeFromShelf(picks.selected) }
                    picks.finish()
                }
                .confirmationDialog(L10n.text("Cache all chapters of %lld comics?", picks.selected.count), isPresented: $confirmsCache, titleVisibility: .visible) {
                    Button(L10n.text("Cache")) {
                        let picked = entries.filter { picks.selected.contains($0.id) }
                        Task { await cacheWhole(picked) }
                    }
                    .accessibilityIdentifier("manga.shelf.cacheConfirm")
                    Button(L10n.text("Cancel"), role: .cancel) {}
                } message: {
                    Text(L10n.text("Every chapter of the comics you picked is queued for caching. Chapters already cached are skipped."))
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: picks.editing)
        // On the page, not the bar: when all went well the bar is gone by then.
        .alert(L10n.text("Cache"), isPresented: Binding(get: { cacheNotice != nil }, set: { if !$0 { cacheNotice = nil } })) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(cacheNotice ?? "")
        }
        .onAppear { if !started { started = true; picks.editing = true } }
        // Not while a search is typed: comics are ticked over several searches.
        .onChange(of: shown.map(\.id)) { _, ids in if query.isEmpty, !picks.selected.isEmpty { picks.keep(ids) } }
        .onChange(of: sources) { _, keys in picks.keepSource(among: keys) }
    }

    /// Queues every chapter of each picked comic (#11446), one comic at a time so a shelf of them does not
    /// ask every source at once. A comic whose chapter list can't be had is counted and named in the notice
    /// at the end, never silently dropped; chapters already cached are skipped by the download library.
    private func cacheWhole(_ picked: [MangaBookshelf.Entry]) async {
        guard !caching else { return }
        caching = true
        defer { caching = false }
        var queued = 0, failed = 0
        for entry in picked {
            let comic = entry.comic
            guard ComicDownloadSupport.allows(comic) else { failed += 1; continue }
            do {
                let details = try await MangaRuntime.shared.details(comic.sourceKey, id: comic.id)
                ComicDownloadLibrary.shared.download(details.chapters, of: details.comic.merged(comic), in: details.chapters)
                queued += 1
            } catch {
                failed += 1
            }
        }
        var lines: [String] = []
        if queued > 0 { lines.append(L10n.text("%lld comics queued for caching.", queued)) }
        if failed > 0 { lines.append(L10n.text("%lld comics could not be queued for caching. Check their sources and try again.", failed)) }
        cacheNotice = lines.joined(separator: "\n")
        if failed == 0 { picks.finish() }
    }
}
#endif

// MARK: - The shelf's controls

/// Which books stand on the shelf.
struct MangaShelfCategoryPicker: View {
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    var body: some View {
        Picker(L10n.text("Category"), selection: $category) {
            ForEach(MangaBookshelf.Category.allCases.filter(offered)) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
    private func offered(_ item: MangaBookshelf.Category) -> Bool {
        switch item {
        case .favorites, .new: return showsFavorites
        case .reading: return showsHistory
        case .cached:
            #if os(tvOS)
            return false
            #else
            return true
            #endif
        default: return true
        }
    }
}

struct MangaShelfSortPicker: View {
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    var body: some View {
        Picker(L10n.text("Sort By"), selection: $sort) {
            ForEach(MangaLibrary.FavoriteSort.shelfOrder, id: \.self) { Label($0.shelfTitle, menuIcon: $0.shelfSymbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

struct MangaShelfStylePicker: View {
    @StoredSetting private var style: MangaShelfStyle
    init(key: String = MangaShelfStyle.key) { _style = StoredSetting(wrappedValue: .covers, key) }
    var body: some View {
        Picker(L10n.text("Bookshelf Style"), selection: $style) {
            ForEach(MangaShelfStyle.allCases) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

#if os(tvOS)
/// Apple TV has no toolbar: the category, the order and the style stand over the shelf.
struct MangaShelfControlsTV: View {
    @State private var store = MangaStore.shared
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    var body: some View {
        HStack(spacing: 20) {
            Menu { MangaShelfCategoryPicker() } label: { Label(category.title, systemImage: category.symbol) }.menuStyle(.button).glassPill()
            Menu { MangaShelfStylePicker() } label: { Label(style.title, systemImage: style.symbol) }.menuStyle(.button).glassPill()
            Menu { MangaShelfSortPicker() } label: { Label(sort.shelfTitle, systemImage: "arrow.up.arrow.down") }.menuStyle(.button).glassPill()
            Button { store.checkUpdates(force: true) } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel(L10n.text("Check for Updates…"))
                .glassPill().disabled(store.checkingUpdates || store.favorites.isEmpty)
        }
        .fixedSize()
    }
}
#endif

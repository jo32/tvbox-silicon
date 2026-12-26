import SwiftUI
import TVCore

/// The Manga page's Library: every comic the viewer keeps, on the bookshelf style they chose.
struct MangaBookshelfView: View {
    @State private var store = MangaStore.shared
    @StoredSetting(MangaShelfStyle.key) private var style = MangaShelfStyle.covers
    @StoredSetting(MangaGridDensity.key) private var density = MangaGridDensity.standard
    @StoredSetting(MangaBookshelf.Category.key) private var category = MangaBookshelf.Category.all
    @StoredSetting(MangaLibrary.FavoriteSort.shelfKey) private var sort = MangaLibrary.FavoriteSort.recentlyRead
    @StoredSetting(MangaPageRows.historyKey) private var showsHistory = true
    @StoredSetting(MangaPageRows.favoritesKey) private var showsFavorites = true
    @Environment(\.openRoute) private var openRoute
    let browse: () -> Void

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
        let entries = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), shelf = self.entries.map(\.volume)
        BookshelfStage(volumes: shelf, style: style, density: density, filter: category == .all ? nil : category.title, clear: { category = .all },
                       read: { open($0, entries, reads: true) }, details: { open($0, entries, reads: false) }) { volume, label in
            if let entry = entries[volume.id] { RouteLink { MangaDetailView(comic: entry.comic) } label: { label } }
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

struct MangaShelfDensityPicker: View {
    @StoredSetting(MangaGridDensity.key) private var density = MangaGridDensity.standard
    var body: some View {
        Picker(L10n.text("Density"), selection: $density) {
            ForEach(MangaGridDensity.allCases, id: \.self) { Text($0.title).tag($0) }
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

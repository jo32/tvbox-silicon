import SwiftUI
import TVCore

enum NovelShelfKeys {
    static let style = "novel.shelfStyle", category = "novel.shelfCategory", sort = "novel.shelfSort", featured = "novel.featuredStyle"
}

/// The Novels page's Bookshelf, on the style chosen. A tap reads on, as it always has; on the spine shelf the book comes
/// into the hand first.
struct NovelBookshelfView: View {
    @Binding var reading: NovelReading?
    let browse: () -> Void
    #if os(iOS)
    @State private var bookZoom = CoverZoom()
    @Environment(\.openedCover) private var openedCover
    #endif
    @State private var store = NovelStore.shared
    @StoredSetting(NovelShelfKeys.style) private var style = MangaShelfStyle.covers
    @StoredSetting(NovelShelfKeys.category) private var category = NovelBookshelf.Category.all
    @StoredSetting(NovelShelfKeys.sort) private var sort = NovelLibrary.ShelfSort.recent
    @StoredSetting(NovelBookshelf.hidesAudiobooksKey) private var hidesAudiobooks = false
    @Environment(\.openRoute) private var openRoute
    @Environment(Store.self) private var appStore

    var body: some View {
        // A category that is no longer offered (the last imported book went) shows everything again.
        let kept = NovelBookshelf.kept(store.shelf, hidingAudiobooks: hidesAudiobooks)
        let category = NovelBookshelf.offered(kept).contains(category) ? category : .all
        let shelf = NovelBookshelf.entries(kept, category: category, sort: sort)
        #if os(iOS)
        LayoutShelf(page: .books, volumes: LayoutBoard.draws(.books) ? shelf.map(layoutVolume) : [], filter: category == .all ? nil : category.title,
                    does: ["browse": browse, "all": { self.category = .all }, "refresh": { Task { await store.refreshShelf() } }], book: bookZoom, away: reading != nil) { stage(shelf, category) }
        #else
        stage(shelf, category)
        #endif
    }
    #if os(iOS)
    private func layoutVolume(_ entry: NovelLibrary.ShelfBook) -> PageData.Volume {
        let volume = entry.volume, request = entry.displayBook.coverRequest
        return .init(id: entry.id, name: ContentText.display(volume.title), author: ContentText.display(volume.detail), poster: request?.url, headers: request?.headers ?? [:], read: volume.read, total: volume.total, progress: volume.fraction,
                     fresh: volume.newChapters, started: volume.started, place: ContentText.display(volume.chapter), audio: volume.isAudio, open: { LayoutBoard.handOver { showDetails(entry) } },
                     resume: { openedCover?.zoom = bookZoom; readOn(entry) })
    }
    /// As a comic's shelf does; an audiobook plays, and has no page to wait on.
    private func readOn(_ entry: NovelLibrary.ShelfBook) {
        let page = { @MainActor in LayoutBoard.handOver { showDetails(entry, reads: true) } }
        Task {
            let late = entry.book.isAudio ? nil : LayoutBoard.late(page)
            var missing = false
            let next = await NovelShelf.open(entry, in: appStore, details: { missing = true })
            late?.cancel()
            if await late?.value == true { return }
            if missing { page() } else if let next, reading == nil { reading = next }
        }
    }
    #endif
    private func stage(_ shelf: [NovelLibrary.ShelfBook], _ category: NovelBookshelf.Category) -> some View {
        let entries = Dictionary(shelf.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return BookshelfStage(volumes: shelf.map(\.volume), style: style, filter: category == .all ? nil : category.title, clear: { self.category = .all }, refresh: { await store.refreshShelf() }) { volume in
            guard let entry = entries[volume.id] else { return }
            guard let next = await NovelShelf.open(entry, in: appStore, details: { showDetails(entry) }), reading == nil else { return }
            #if os(macOS)
            openRoute?(Route { AnyView(NovelReaderView(reading: next)) })
            #else
            reading = next
            #endif
        } details: { volume in
            if let entry = entries[volume.id] { showDetails(entry) }
        } link: { volume, label in
            if let entry = entries[volume.id] {
                NovelShelfBookButton(entry: entry, reading: $reading) { label }.accessibilityIdentifier("novel.shelf.book." + entry.id)
            }
        } menu: { volume in
            if let entry = entries[volume.id] { NovelShelfBookMenu(entry: entry) }
        } empty: {
            EmptyResults(symbol: category.symbol, title: L10n.text("No Books"),
                         message: category == .all ? L10n.text("Books you add stand on this shelf.") : L10n.text("No books in “%@”.", category.title),
                         action: category == .all ? L10n.text("Browse Books") : L10n.text("Show All"), actionSymbol: category == .all ? "safari" : "books.vertical") {
                if category == .all { browse() } else { self.category = .all }
            }
        } foot: { EmptyView() }
    }

    private func showDetails(_ entry: NovelLibrary.ShelfBook, reads: Bool = false) { openRoute?(Route { AnyView(NovelDetailView(book: entry.book, continuesReading: reads)) }) }
}

extension NovelLibrary.ShelfBook {
    var volume: ShelfVolume {
        // What Cover Flow says under the middle cover: the chapter being read (or the latest before starting), how far
        // it is read and what it is about.
        let chapter: String
        if started {
            chapter = chapterTitle.isEmpty ? L10n.text("Chapter %lld", chapterIndex + 1) : chapterTitle
        } else {
            chapter = book.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let blurb = book.intro.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        return ShelfVolume(id: id, title: book.name, detail: book.author, cover: .book(displayBook), newChapters: newChapters, read: count?.read, total: count?.total,
                           fraction: fraction, started: started, isAudio: book.isAudio, chapter: chapter, blurb: blurb, percent: percent)
    }
}

extension NovelBookshelf.Category {
    var title: String {
        switch self {
        case .all: L10n.text("All")
        case .reading: L10n.text("Reading")
        case .new: L10n.text("New Chapters")
        case .bookmarks: L10n.text("Bookmarks")
        case .books: L10n.text("Books")
        case .audiobooks: L10n.text("Audiobooks")
        case .imported: L10n.text("Imported Books")
        }
    }
    var symbol: String {
        switch self {
        case .all: "books.vertical"
        case .reading: "book"
        case .new: "sparkles"
        case .bookmarks: "bookmark"
        case .books: "book.closed"
        case .audiobooks: "headphones"
        case .imported: "square.and.arrow.down"
        }
    }
}

extension NovelLibrary.ShelfSort {
    var title: String {
        switch self {
        case .recent: L10n.text("Recently Read")
        case .title: L10n.text("Title")
        case .author: L10n.text("Author")
        case .added: L10n.text("Recently Added")
        }
    }
    var symbol: String {
        switch self {
        case .recent: "clock"
        case .title: "textformat"
        case .author: "person"
        case .added: "calendar"
        }
    }
}

struct NovelShelfCategoryPicker: View {
    @State private var store = NovelStore.shared
    @StoredSetting(NovelShelfKeys.category) private var category = NovelBookshelf.Category.all
    @StoredSetting(NovelBookshelf.hidesAudiobooksKey) private var hidesAudiobooks = false
    var body: some View {
        Picker(L10n.text("Category"), selection: $category) {
            ForEach(NovelBookshelf.offered(NovelBookshelf.kept(store.shelf, hidingAudiobooks: hidesAudiobooks))) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

struct NovelShelfSortPicker: View {
    @StoredSetting(NovelShelfKeys.sort) private var sort = NovelLibrary.ShelfSort.recent
    var body: some View {
        Picker(L10n.text("Sort By"), selection: $sort) {
            ForEach(NovelLibrary.ShelfSort.allCases, id: \.self) { Label($0.title, menuIcon: $0.symbol).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

#if os(tvOS)
/// Apple TV has no toolbar: the category, the style and the order stand over the shelf.
struct NovelShelfControlsTV: View {
    @StoredSetting(NovelShelfKeys.category) private var category = NovelBookshelf.Category.all
    @StoredSetting(NovelShelfKeys.style) private var style = MangaShelfStyle.covers
    @StoredSetting(NovelShelfKeys.sort) private var sort = NovelLibrary.ShelfSort.recent
    var body: some View {
        HStack(spacing: 20) {
            RouteLink { NovelShelfView() } label: { Image(systemName: "text.magnifyingglass") }.glassPill()
                .accessibilityLabel(L10n.text("Search Bookshelf"))
            Menu { NovelShelfCategoryPicker() } label: { Label(category.title, systemImage: category.symbol) }.menuStyle(.button).glassPill()
            Menu { MangaShelfStylePicker(key: NovelShelfKeys.style) } label: { Label(style.title, systemImage: style.symbol) }.menuStyle(.button).glassPill()
            Menu { NovelShelfSortPicker() } label: { Label(sort.title, systemImage: "arrow.up.arrow.down") }.menuStyle(.button).glassPill()
        }
        .fixedSize()
    }
}
#endif

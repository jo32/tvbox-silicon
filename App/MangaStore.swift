import SwiftUI
import TVCore

/// The Manga section's state: installed Venera sources, the shelf (favorites, reading history) and reader settings.
///
/// The sources, the shelf and the choices about them (the source Browse shows, each comic's reading direction) are the
/// open profile's, like its videos (#7714, #7700): `open(_:defaults:)` swaps them when the profile changes. How pages
/// show (reading direction for new comics, brightness, zoom, spreads...) stays the device's, as the player's settings do.
@MainActor @Observable final class MangaStore {
    static let shared = MangaStore()

    private(set) var sources: [MangaInstalledSource] = MangaSources.shared.installed
    private(set) var repositories: [URL] = MangaSources.shared.repositories
    /// Where the open profile keeps its comics; the main profile's until the store opens another (`open`).
    @ObservationIgnored private(set) var storage = MangaProfileStorage.main
    /// The open profile's defaults, for its choices: the main defaults for the main profile.
    @ObservationIgnored private var profileDefaults = UserDefaults.standard
    /// Where the shelf below is saved: rows of the open profile's `UserDatabase` (the main one's copied once from its
    /// JSON files).
    @ObservationIgnored private var shelfStore = MangaShelfStore(database: MangaProfileStorage.main.database, legacyRoot: MangaProfileStorage.main.root)
    /// Bumps when another profile opens, so a check for new chapters begun in the last one doesn't save into this one.
    @ObservationIgnored private var generation = 0
    /// The same bump, observed: pages holding the last profile's lists (the explore cache) drop them on it.
    private(set) var profileGeneration = 0
    private(set) var favorites: [MangaLibrary.Favorite] = []
    private(set) var history: [MangaLibrary.Progress] = []
    /// New chapters of the favorites (#1105).
    private(set) var updates = MangaUpdates()
    private(set) var checkingUpdates = false
    /// Shown on the page that started it: a message from a source (UI.showMessage).
    var notice: String?
    /// Until when a site makes requests wait (拷贝漫画's "too many requests").
    var throttledUntil: Date?
    /// The source the Browse page shows: the profile's, as its sources are.
    var selectedSource: String? {
        didSet { profileDefaults.set(selectedSource, forKey: "manga.source") }
    }
    var readerMode: MangaReaderMode {
        didSet { UserDefaults.standard.set(readerMode.rawValue, forKey: "manga.readerMode") }
    }
    var autoAdvancePagesPerMinute = MangaStore.initialAutoAdvancePagesPerMinute {
        didSet { UserDefaults.standard.set(autoAdvancePagesPerMinute, forKey: "manga.autoAdvancePagesPerMinute") }
    }
    /// Paged reading on a portrait screen shows a double-page spread as its two halves, one after the other.
    var splitsSpreads = UserDefaults.standard.object(forKey: "manga.splitSpreads") as? Bool ?? true {
        didSet { UserDefaults.standard.set(splitsSpreads, forKey: "manga.splitSpreads") }
    }
    /// Paged reading in a landscape view (an iPad turned, a wide Mac window) shows two facing pages at a time (#3844).
    var pagesSideBySide = UserDefaults.standard.object(forKey: "manga.twoPages") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pagesSideBySide, forKey: "manga.twoPages") }
    }
    /// Two pages at a time: the first page (the cover) stands alone, so the printed spreads after it pair. Off for a
    /// chapter with no cover page, whose pairs come out a page off.
    var coverAlone = UserDefaults.standard.object(forKey: "manga.coverAlone") as? Bool ?? true {
        didSet { UserDefaults.standard.set(coverAlone, forKey: "manga.coverAlone") }
    }
    /// Pages lose their blank paper margins, so the picture fills the screen.
    var trimsMargins = UserDefaults.standard.object(forKey: "manga.trimMargins") as? Bool ?? true {
        didSet { UserDefaults.standard.set(trimsMargins, forKey: "manga.trimMargins") }
    }

    /// Screen brightness for comic pages, 0.5 (dimmer) to 2.0 (brighter), 1.0 unchanged. Applied as a colour
    /// multiplier on the page layer only, so the reader's controls stay at their normal brightness.
    var pageBrightness = min(2, max(0.5, UserDefaults.standard.object(forKey: "manga.pageBrightness") as? Double ?? 1)) {
        didSet { UserDefaults.standard.set(pageBrightness, forKey: "manga.pageBrightness") }
    }
    /// Warmth for comic pages, -1 (cooler/bluer) to 1 (warmer/amber), 0 unchanged.
    var pageWarmth = min(1, max(-1, UserDefaults.standard.object(forKey: "manga.pageWarmth") as? Double ?? 0)) {
        didSet { UserDefaults.standard.set(pageWarmth, forKey: "manga.pageWarmth") }
    }

    /// What a double tap zooms to: the viewer's choice once made, else the platform's own (`builtIn`).
    func doubleTapZoom(builtIn: Double) -> Double {
        UserDefaults.standard.object(forKey: "manga.pageZoomFactor") == nil ? builtIn : pageZoomFactor
    }
    /// Page Adjustments' Reset: the reader as it is by default.
    func resetPageAdjustments() {
        pageBrightness = 1; pageWarmth = 0; prefetchAhead = 0; pageZoomFactor = 2.5
        for key in ["manga.pageBrightness", "manga.pageWarmth", "manga.prefetchAhead", "manga.pageZoomFactor"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    /// Magnification a double-tap zooms a page to, clamped to the pinch limit of 4.
    var pageZoomFactor = min(4, max(1.5, UserDefaults.standard.object(forKey: "manga.pageZoomFactor") as? Double ?? 2.5)) {
        didSet { UserDefaults.standard.set(pageZoomFactor, forKey: "manga.pageZoomFactor") }
    }
    /// How many following pages to prefetch. 0 keeps the built-in default (4 paged, 6 scrolled); a larger value
    /// loads further ahead for slow sources at the cost of more requests and memory.
    var prefetchAhead = min(12, max(0, UserDefaults.standard.object(forKey: "manga.prefetchAhead") as? Int ?? 0)) {
        didSet { UserDefaults.standard.set(prefetchAhead, forKey: "manga.prefetchAhead") }
    }
    /// Whether opening a chapter also queues the next one in the chapter cache (#6366), so reading on doesn't
    /// wait for the source. Off by default: it spends data and storage on a chapter that may not be read.
    var precacheNextChapter = UserDefaults.standard.object(forKey: "manga.precacheNextChapter") as? Bool ?? false {
        didSet { UserDefaults.standard.set(precacheNextChapter, forKey: "manga.precacheNextChapter") }
    }
    /// Comics whose reading direction differs from the default, by comic: the profile's, since it names what it reads.
    private var modes: [String: String] = UserDefaults.standard.dictionary(forKey: "manga.readerModes") as? [String: String] ?? [:]

    private static var initialAutoAdvancePagesPerMinute: Double {
        if let stored = UserDefaults.standard.object(forKey: "manga.autoAdvancePagesPerMinute") as? Double {
            return min(20, max(2, stored))
        }
        switch UserDefaults.standard.string(forKey: "manga.autoAdvanceSpeed") {
        case "slow": return 2.5
        case "fast": return 10
        case "medium": return 5
        default: return 8
        }
    }

    private init() {
        selectedSource = UserDefaults.standard.string(forKey: "manga.source")
        #if os(tvOS)
        readerMode = MangaReaderMode(rawValue: UserDefaults.standard.string(forKey: "manga.readerMode") ?? "") ?? .rightToLeft
        #else
        readerMode = MangaReaderMode(rawValue: UserDefaults.standard.string(forKey: "manga.readerMode") ?? "") ?? .vertical
        #endif
        let shelf = shelfStore.load()
        favorites = shelf.favorites; history = shelf.history; bookmarks = shelf.bookmarks; readChapters = shelf.read; updates = shelf.updates
        NotificationCenter.default.addObserver(forName: MangaRuntime.throttleNotification, object: nil, queue: .main) { note in
            let seconds = note.userInfo?["seconds"] as? Double ?? 0
            MainActor.assumeIsolated { MangaStore.shared.throttledUntil = Date().addingTimeInterval(seconds) }
        }
        NotificationCenter.default.addObserver(forName: MangaRuntime.noticeNotification, object: nil, queue: .main) { note in
            let text = note.userInfo?["text"] as? String
            MainActor.assumeIsolated { MangaStore.shared.notice = text }
        }
        // Sources another device installed or removed (iCloud sync).
        NotificationCenter.default.addObserver(forName: MangaSources.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MangaStore.shared.reloadSources() }
        }
        if selectedSource == nil || !sources.contains(where: { $0.key == selectedSource }) { selectedSource = sources.first?.key }
    }

    var currentSource: MangaInstalledSource? { sources.first { $0.key == selectedSource } ?? sources.first }

    // MARK: Profiles (#7714, #7700)

    /// Shows another profile's comics from now on: its sources and source lists, its shelf, and its choices about them.
    /// Called as the profile opens, before iCloud sync listens again, so the main profile's sync only ever sees its own.
    func open(_ next: MangaProfileStorage, defaults: UserDefaults) {
        guard next != storage else { return }
        storage = next
        profileDefaults = defaults
        generation += 1
        profileGeneration += 1
        checkingUpdates = false
        notice = nil
        shelfStore = MangaShelfStore(database: next.database, legacyRoot: next.root)
        let shelf = shelfStore.load()
        favorites = shelf.favorites; history = shelf.history; bookmarks = shelf.bookmarks; readChapters = shelf.read; updates = shelf.updates
        modes = defaults.dictionary(forKey: "manga.readerModes") as? [String: String] ?? [:]
        MangaSources.shared.open(root: next.root)
        selectedSource = defaults.string(forKey: "manga.source")
        reloadSources()
        Diagnostics.shared.record(.info, "manga", "opened profile comics sources=\(sources.count) favorites=\(favorites.count) history=\(history.count)")
    }

    /// A profile's comics for a backup: this store's for the open profile, else what it saved.
    func backup(of other: MangaProfileStorage) -> ProfileComics {
        guard other == storage else { return MangaProfileLibrary(other).snapshot() }
        return ProfileComics.snapshot(shelf: MangaShelfState(favorites: favorites, history: history), sources: MangaSources.shared)
    }

    /// The comic sources of a profile, for a backup to read or restore: the open profile's are `MangaSources.shared`.
    func sources(of other: MangaProfileStorage) -> MangaSources {
        other == storage ? .shared : MangaSources(root: other.root)
    }

    /// A backup's comics into a profile: its shelf with `.comics` picked, its sources with `.comicSources`. The open
    /// profile's through this store, so they show at once (and the main profile's go up to iCloud).
    func restore(_ comics: ProfileComics, into other: MangaProfileStorage, mode: BackupMode, parts: Set<BackupPart>,
                 report: inout BackupReport) async {
        if parts.contains(.comics) {
            if other == storage { restoreShelf(favorites: comics.favorites, history: comics.history, mode: mode) }
            else { MangaProfileLibrary(other).restoreShelf(comics, mode: mode) }
        }
        if parts.contains(.comicSources) {
            await BackupSources.restoreComics(comics, into: sources(of: other), mode: mode, report: &report)
            if other == storage { reloadSources() }
        }
    }

    func reloadSources() {
        let installed = MangaSources.shared.installed, listed = MangaSources.shared.repositories
        if sources != installed { sources = installed }
        if repositories != listed { repositories = listed }
        if selectedSource == nil || !sources.contains(where: { $0.key == selectedSource }) { selectedSource = sources.first?.key }
    }

    func name(of key: String) -> String {
        // Comics read from Cloud Files have no source of their own to name.
        if ComicFiles.handles(key) { return L10n.text("Cloud Files") }
        return sources.first { $0.key == key }?.name ?? key
    }

    // MARK: Shelf

    func isFavorite(_ comic: MangaComic) -> Bool { favorites.contains { $0.id == comic.identity } }
    func toggleFavorite(_ comic: MangaComic) {
        if isFavorite(comic) { favorites.removeAll { $0.id == comic.identity } }
        else { favorites.insert(MangaLibrary.Favorite(comic: comic), at: 0) }
        shelfStore.save(favorites: favorites)
        NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
    }

    func progress(_ comic: MangaComic) -> MangaLibrary.Progress? { history.first { $0.id == comic.identity } }
    func record(_ progress: MangaLibrary.Progress) {
        // Incognito (#3021): where reading stopped isn't kept, and the comic doesn't join Continue Reading.
        guard Incognito.remembers else { return }
        history.removeAll { $0.id == progress.id }
        history.insert(progress, at: 0)
        if history.count > MangaLibrary.historyLimit {
            history.removeLast(history.count - MangaLibrary.historyLimit)
            // Read marks go with the comics that fell out of the history, unless they're favorites.
            if readChapters.keep(only: Set(history.map(\.id) + favorites.map(\.id))) { shelfStore.save(read: readChapters) }
        }
        shelfStore.save(history: history)
        // A favorite's cover and title follow what the source last showed.
        if let index = favorites.firstIndex(where: { $0.id == progress.id }), favorites[index].comic != progress.comic {
            favorites[index].comic = progress.comic
            shelfStore.save(favorites: favorites)
            NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
        }
        NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        // The reader lists the chapters: what came out is seen.
        saw(progress.chapterCount, of: progress.comic)
    }
    func forget(_ progress: MangaLibrary.Progress) {
        history.removeAll { $0.id == progress.id }
        shelfStore.save(history: history)
        NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        // Removing a comic from the history removes what was read of it too.
        if readChapters.forget(progress.id) { shelfStore.save(read: readChapters) }
    }
    func clearHistory() {
        history = []
        shelfStore.save(history: history)
        NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        // Clearing Continue Reading is about the list, not about favorites: their chapters' read
        // marks stay, as they do when history trims itself. Wiping every mark was unrecoverable
        // and nothing in the Clear button said it would happen.
        if readChapters.keep(only: Set(favorites.map(\.id))) { shelfStore.save(read: readChapters) }
    }

    // MARK: iCloud sync (#2983)

    /// Posted when the viewer changes the favorites or Continue Reading, so iCloud sync uploads it.
    static let favoritesChanged = Notification.Name("MangaFavoritesChanged")
    static let historyChanged = Notification.Name("MangaHistoryChanged")

    /// Favorites another device added or removed.
    func adoptFavorites(_ items: [CloudSyncItem<MangaLibrary.Favorite>]) {
        let next = MangaLibrary.adopt(items, into: favorites)
        guard next != favorites else { return }
        favorites = next
        shelfStore.save(favorites: favorites)
        updates.keep(Set(favorites.map(\.id)))
        shelfStore.save(updates: updates)
    }

    /// Where reading stopped on other devices. A comic dropped from Continue Reading there drops its read marks here, as
    /// `forget` does.
    func adoptHistory(_ items: [CloudSyncItem<MangaLibrary.Progress>]) {
        let next = MangaLibrary.adopt(items, into: history)
        guard next != history else { return }
        history = next
        shelfStore.save(history: history)
        if readChapters.keep(only: Set(history.map(\.id) + favorites.map(\.id))) { shelfStore.save(read: readChapters) }
    }

    /// The favorites and Continue Reading a backup restored. Unlike synced ones they go up to iCloud as changes made here.
    func restoreShelf(favorites backupFavorites: [MangaLibrary.Favorite], history backupHistory: [MangaLibrary.Progress], mode: BackupMode) {
        var shelf = MangaShelfState(favorites: favorites, history: history, bookmarks: bookmarks, read: readChapters, updates: updates)
        let changed = shelf.restore(favorites: backupFavorites, history: backupHistory, mode: mode)
        if changed.favorites {
            favorites = shelf.favorites
            shelfStore.save(favorites: favorites)
            updates = shelf.updates
            shelfStore.save(updates: updates)
            NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
        }
        if changed.history {
            history = shelf.history
            shelfStore.save(history: history)
            NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        }
        if shelf.read != readChapters { readChapters = shelf.read; shelfStore.save(read: readChapters) }
    }

    /// Chapters finished, by comic: read to the end, or marked by hand.
    private(set) var readChapters = MangaLibrary.ReadChapters()

    func isChapterRead(_ chapter: MangaChapter, of comic: MangaComic) -> Bool { readChapters.isRead(chapter.id, of: comic.identity) }
    func markChapterRead(_ chapter: MangaChapter, of comic: MangaComic) { markChapterRead(id: chapter.id, of: comic) }
    func markChapterRead(id: String, of comic: MangaComic) {
        guard !id.isEmpty, !readChapters.isRead(id, of: comic.identity) else { return }
        readChapters.mark(id, of: comic.identity)
        shelfStore.save(read: readChapters)
    }
    func unmarkChapterRead(_ chapter: MangaChapter, of comic: MangaComic) {
        guard readChapters.isRead(chapter.id, of: comic.identity) else { return }
        readChapters.unmark(chapter.id, of: comic.identity)
        shelfStore.save(read: readChapters)
    }
    func toggleChapterRead(_ chapter: MangaChapter, of comic: MangaComic) {
        if isChapterRead(chapter, of: comic) { unmarkChapterRead(chapter, of: comic) } else { markChapterRead(chapter, of: comic) }
    }

    /// Mark as Read Up to Here (#3720): `chapter` and those before it in `list` (its group, in reading order). Continue
    /// then goes on after it, unless reading had already got further: and a comic read elsewhere joins Continue Reading,
    /// which also keeps the marks from going with comics that are neither there nor favorites.
    func markChaptersRead(upTo chapter: MangaChapter, in list: [MangaChapter], chapters: [MangaChapter], of comic: MangaComic) {
        if readChapters.mark(upTo: chapter.id, in: list.map(\.id), of: comic.identity) { shelfStore.save(read: readChapters) }
        guard let marked = chapters.firstIndex(of: chapter) else { return }
        let current = progress(comic).flatMap { progress in chapters.firstIndex { $0.id == progress.chapterID } }
        let next = marked + 1
        guard next < chapters.count, current.map({ $0 <= marked }) ?? true else { return }
        record(MangaLibrary.Progress(comic: comic, chapterID: chapters[next].id, chapterTitle: chapters[next].title, chapterIndex: next,
                                     chapterCount: chapters.count, page: 0, pageCount: 0))
    }

    // MARK: Bookmarked chapters (#3721)

    /// Chapters kept to come back to, the latest first. Kept on this device only for now.
    private(set) var bookmarks: [MangaLibrary.Bookmark] = []

    func bookmarks(of comic: MangaComic) -> [MangaLibrary.Bookmark] { bookmarks.filter { $0.comic.identity == comic.identity } }
    func isBookmarked(_ chapterID: String?, of comic: MangaComic) -> Bool {
        guard let chapterID else { return false }
        return bookmarks.contains { $0.chapterID == chapterID && $0.comic.identity == comic.identity }
    }
    func toggleBookmark(_ chapter: MangaChapter, at index: Int, of comic: MangaComic) {
        guard !chapter.id.isEmpty else { return }
        MangaLibrary.toggle(MangaLibrary.Bookmark(comic: comic, chapterID: chapter.id, chapterTitle: chapter.title, chapterIndex: index), in: &bookmarks)
        shelfStore.save(bookmarks: bookmarks)
    }
    func removeBookmark(_ bookmark: MangaLibrary.Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        shelfStore.save(bookmarks: bookmarks)
    }

    func mode(for comic: MangaComic) -> MangaReaderMode { modes[comic.identity].flatMap(MangaReaderMode.init(rawValue:)) ?? readerMode }
    func setMode(_ mode: MangaReaderMode, for comic: MangaComic) {
        // The last mode chosen is the default a new comic opens in (#4565), not only this comic's.
        readerMode = mode
        modes[comic.identity] = mode.rawValue
        profileDefaults.set(modes, forKey: "manga.readerModes")
    }

    // MARK: New chapters (#1105)

    /// Chapters a favorite gained since the viewer last saw its list.
    func newChapters(_ comic: MangaComic) -> Int { updates.newChapters(comic.identity) }

    /// The favorites, those with new chapters first.
    var favoritesByUpdates: [MangaLibrary.Favorite] {
        let new = favorites.filter { updates.newChapters($0.id) > 0 }
        return new.isEmpty ? favorites : new + favorites.filter { updates.newChapters($0.id) == 0 }
    }

    /// The viewer saw the comic's `count` chapters: on its page, or in the reader.
    func saw(_ count: Int, of comic: MangaComic) {
        guard isFavorite(comic), count > 0, updates.seen[comic.identity] != count || (updates.latest[comic.identity] ?? 0) < count else { return }
        updates.saw(count, of: comic.identity)
        shelfStore.save(updates: updates)
    }

    /// Asks each favorite's source for its chapters, one comic after another, at most every six hours. Started when
    /// the Manga page shows; it carries on if the viewer leaves, so a check that began isn't wasted.
    /// `force`: the viewer asked (the Favorites page's refresh), so the six-hour wait doesn't apply and
    /// every favorite is asked, not one rotating batch of forty.
    func checkUpdates(force: Bool = false) {
        guard !checkingUpdates, force || updates.due(), !favorites.isEmpty else { return }
        if let throttledUntil, throttledUntil > Date() { return }
        checkingUpdates = true
        let installed = Set(sources.map(\.key))
        let all = favorites.map(\.comic).filter { installed.contains($0.sourceKey) }
        // Rotate through the favorites 40 at a time: always taking the first 40 (newest first)
        // meant older favorites were never checked for new chapters at all.
        let start = all.isEmpty ? 0 : (updates.nextCheck ?? 0) % all.count
        let comics = force ? all : (0..<min(40, all.count)).map { all[(start + $0) % all.count] }
        let started = generation
        Task(priority: .utility) {
            var answered = 0
            for comic in comics {
                guard let details = try? await MangaRuntime.shared.details(comic.sourceKey, id: comic.id, fresh: true) else { continue }
                // Another profile opened meanwhile: what was found is the last one's, which its next check finds again.
                guard generation == started else { return }
                answered += 1
                updates.found(details.chapters.count, for: comic.identity)
            }
            guard generation == started else { return }
            // A round where nothing answered (offline, sources down) is not a check: recording it
            // suppressed the retry for six hours.
            if answered > 0 {
                updates.checked = Date()
                updates.nextCheck = start + comics.count
            }
            updates.keep(Set(favorites.map(\.id)))
            shelfStore.save(updates: updates)
            checkingUpdates = false
        }
    }

    // MARK: Sources

    func install(_ address: URL) async throws {
        try await MangaSources.shared.install(from: address)
        reloadSources()
    }
    func install(_ entry: MangaRepositoryEntry) async throws {
        try await MangaSources.shared.install(from: entry.address, entry: entry)
        reloadSources()
    }
    func remove(_ key: String) async {
        await MangaSources.shared.remove(key)
        reloadSources()
    }
    func addRepository(_ url: URL, name: String? = nil) { MangaSources.shared.addRepository(url, name: name); reloadSources() }
    func removeRepository(_ url: URL) { MangaSources.shared.removeRepository(url); reloadSources() }
    func move(_ offsets: IndexSet, _ destination: Int) { MangaSources.shared.move(fromOffsets: offsets, toOffset: destination); reloadSources() }
}

enum MangaReaderMode: String, CaseIterable, Identifiable {
    /// Pages one under another, scrolled continuously (webtoons, and most Chinese comics).
    case vertical
    /// One page at a time, turned to the right (Western comics, manhua).
    case leftToRight
    /// One page at a time, turned to the left (Japanese manga).
    case rightToLeft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vertical: L10n.text("Vertical Scroll")
        case .leftToRight: L10n.text("Left to Right")
        case .rightToLeft: L10n.text("Right to Left")
        }
    }
    var symbol: String {
        switch self {
        case .vertical: "arrow.down.to.line.compact"
        case .leftToRight: "arrow.right.to.line.compact"
        case .rightToLeft: "arrow.left.to.line.compact"
        }
    }
    var paged: Bool { self != .vertical }
}

/// Covers from a source, requested as the source asks (MangaImages), decoded once and kept in memory.
@MainActor final class MangaCoverCache {
    static let shared = MangaCoverCache()
    private let cache = NSCache<NSString, CGImageBox>()
    final class CGImageBox { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    init() { cache.countLimit = 300; cache.totalCostLimit = 80 << 20 }
    func image(_ key: String) -> CGImage? { cache.object(forKey: key as NSString)?.image }
    func store(_ image: CGImage, _ key: String) { cache.setObject(CGImageBox(image), forKey: key as NSString, cost: image.bytesPerRow * image.height) }
}

struct MangaCover: View {
    let source: String
    let url: String
    @State private var image: CGImage?
    @State private var failed = false
    private var key: String { source + "\n" + url }
    var body: some View {
        #if os(tvOS)
        // One image cropped to the frame and never clipped, as PosterImage draws Watch Now's and Discover's covers: the
        // card button lifts the first image in its label and draws the glass rim around it. A clipped stack never grew.
        GeometryReader { proxy in
            Image(decorative: PosterImage.cover(image, proxy.size), scale: 1).resizable()
                .overlay {
                    if image == nil { Image(systemName: failed ? "photo" : "book.closed").font(.title2).foregroundStyle(.white.opacity(0.5)) }
                }
                .preference(key: CardCoverHeightKey.self, value: proxy.size.height)
        }
        .task(id: key) { await load() }
        #else
        ZStack {
            Rectangle().fill(Color(white: 0.2))
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: failed ? "photo" : "book.closed").font(.title2).foregroundStyle(.white.opacity(0.5))
            }
        }
        .clipped()
        .task(id: key) { await load() }
        #endif
    }

    private func load() async {
            if let cached = MangaCoverCache.shared.image(key) { image = cached; return }
            image = nil; failed = false
            guard !url.isEmpty else { failed = true; return }
            do {
                // Titles show before cover headers are ready, but this cover's first uncached request
                // waits for its source's preparation, so no placeholder is fetched or cached ahead of
                // the address the source rewrites it to.
                let data = try await MangaImages.shared.data(source: source, url: url, kind: .cover)
                let decoded = await Task.detached(priority: .userInitiated) { MangaImages.bitmap(data, width: 480) }.value
                guard !Task.isCancelled else { return }
                if let decoded { MangaCoverCache.shared.store(decoded, key); image = decoded } else { failed = true }
            } catch { if !Task.isCancelled { failed = true } }
    }
}

/// A cover with its title under it, for grids and shelves.
struct MangaCard: View {
    let comic: MangaComic
    var caption: String? = nil
    var showsSource = false
    /// New chapters since the viewer last looked, badged on the cover's corner: the "%d new" caption
    /// under the title is easy to walk past on a shelf of covers.
    var newChapters = 0
    var body: some View {
        #if os(tvOS)
        // Watch Now's and Discover's card (WatchNowTVCover): a 2:3 cover the focus lift grows, and one line of title and
        // one of detail under it that move down with it.
        let detail = caption ?? (showsSource ? MangaStore.shared.name(of: comic.sourceKey) : comic.subtitle)
        VStack(spacing: 5) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { MangaCover(source: comic.sourceKey, url: comic.cover) }
                .overlay(alignment: .topTrailing) { newBadge }
            VStack(spacing: 0) {
                Text(comic.title).font(.system(size: 26))
                Text(detail.isEmpty ? " " : detail).font(.system(size: 22, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1).cardCaption()
        }
        .accessibilityElement(children: .combine)
        #else
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { MangaCover(source: comic.sourceKey, url: comic.cover) }
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) { newBadge }
            VStack(alignment: .leading, spacing: 2) {
                Text(comic.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                let detail = caption ?? (showsSource ? MangaStore.shared.name(of: comic.sourceKey) : comic.subtitle)
                Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .cardCaption()
        }
        .accessibilityElement(children: .combine)
        #endif
    }
}

extension MangaCard {
    @ViewBuilder private var newBadge: some View {
        if newChapters > 0 {
            Text(L10n.text("%d new", newChapters))
                .font(.caption2.weight(.bold)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.red, in: Capsule())
                .padding(6)
                .accessibilityLabel(L10n.text("%d new", newChapters))
        }
    }
}

/// Opens a comic's page.
struct MangaComicLink: View {
    let comic: MangaComic
    var caption: String? = nil
    var showsSource = false
    var newChapters = 0
    var body: some View {
        RouteLink { MangaDetailView(comic: comic) } label: { MangaCard(comic: comic, caption: caption, showsSource: showsSource, newChapters: newChapters) }
            .cardButton()
    }
}

enum MangaLayout {
    #if os(tvOS)
    static let cardWidth: CGFloat = 220
    static let columns = [GridItem(.adaptive(minimum: 220, maximum: 260), spacing: 40, alignment: .top)]
    #elseif os(macOS)
    static let cardWidth: CGFloat = 150
    static let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 18, alignment: .top)]
    #else
    static let cardWidth: CGFloat = 112
    static let columns = [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 12, alignment: .top)]
    #endif
}

/// A titled row of covers that scrolls sideways. On iPhone and the Mac its heading is Watch Now's: the whole line opens
/// the full list (`route`), with a chevron; on Apple TV a See All button does.
struct MangaShelfRow<Content: View>: View {
    let title: String
    let comics: [MangaComic]
    var captions: [String: String] = [:]
    var showsSource = false
    /// New-chapter counts by comic identity, badged on the covers (the Favorites shelf).
    var newChapters: [String: Int] = [:]
    var route: Route? = nil
    let link: (MangaComic) -> Content
    @Environment(\.openRoute) private var openRoute

    #if os(tvOS)
    private let gutter = Layout.gutter
    #else
    private let gutter = DiscoverLayout.gutter
    #endif

    var body: some View {
        #if os(tvOS)
        // Watch Now's rail: its heading, covers that lift, and See All waiting at the start of the row.
        WatchNowTVRail(title: title, seeAll: route.map { WatchNowTVSeeAll(height: WatchNowTVCover.height, route: $0) }, gutter: gutter) {
            ForEach(comics, id: \.identity) { comic in
                link(comic)
                    .frame(width: MangaLayout.cardWidth)
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            WatchNowPhoneHeading(title: title, route: route)
            row
        }
        #endif
    }

    private var row: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                ForEach(comics, id: \.identity) { comic in
                    link(comic)
                        .frame(width: MangaLayout.cardWidth)
                }
            }
            .padding(.horizontal, gutter)
            #if os(tvOS)
            .padding(.vertical, 24)
            #endif
        }
        .scrollClipDisabled()
    }
}

/// Shelves that only open comics keep the default link; others can add their own content (a removal menu, say).
extension MangaShelfRow where Content == MangaComicLink {
    init(title: String, comics: [MangaComic], captions: [String: String] = [:], showsSource: Bool = false,
         newChapters: [String: Int] = [:], route: Route? = nil) {
        self.title = title
        self.comics = comics
        self.captions = captions
        self.showsSource = showsSource
        self.newChapters = newChapters
        self.route = route
        self.link = { comic in MangaComicLink(comic: comic, caption: captions[comic.identity], showsSource: showsSource,
                                               newChapters: newChapters[comic.identity] ?? 0) }
    }
}

/// A shelf that leads nowhere else: its comics as a grid.
struct MangaShelfPage: View {
    let title: String
    let comics: [MangaComic]
    /// Saved comics pile up: a search finds one by its title or author, as typed or by pinyin (#7271).
    @State private var query = ""
    private var shown: [MangaComic] {
        let typed = SourceNameMatch.Query(query)
        guard !typed.isEmpty else { return comics }
        SourceNameMatch.warm(comics.flatMap { [$0.title, $0.subtitle] })
        return comics.filter { SourceNameMatch.matches(typed, $0.title) || SourceNameMatch.matches(typed, $0.subtitle) }
    }
    var body: some View {
        let shown = shown
        ScrollView {
            if shown.isEmpty && !query.isEmpty { EmptyResults.search(query) }
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(shown, id: \.identity) { MangaComicLink(comic: $0) }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .catalogSearchable(text: $query, prompt: L10n.text("Comic title or author"))
        .background { Backdrop() }
        .screenTitle(title)
    }
}

/// Explore state kept by the parent across tab and source switches: shelf pages, grid pages
/// (comics, next cursor, finished) and mixed pages (both), keyed by the page's id. The pages
/// themselves are rebuilt by `.id`, which used to throw away every page already fetched and start
/// again from page 1 on coming back.
///
/// One budget for all of it: at most `itemBudget` comics in total (and `entryBudget` entries),
/// evicting whole entries oldest first — a grid paged deep is dropped entire, never truncated,
/// so a restored grid's cursor always matches its comics. Entries expire with Explore's
/// ten-minute TTL (`MangaRuntime.exploreKept`), counted from the last write. `invalidate()`
/// starts a new generation (another profile opened): entries go, and a load begun before it
/// cannot write its answer back. A write that would shrink a grid is a stale load finishing
/// late and is refused the same way. Entries carrying a loopback proxy address (a Python
/// spider's `/py-proxy`, a plugin proxy) are not kept at all: the port belongs to a session
/// that may be retired while the entry lives, and asking again hands out the current one.
@MainActor @Observable
final class MangaGridKept {
    struct State {
        var comics: [MangaComic] = []
        var next: MangaCursor?
        var finished = false
    }
    private struct Entry {
        var state: State?
        var shelves: [MangaShelf]?
        var storedAt = Date()
        var items: Int { (state?.comics.count ?? 0) + (shelves?.reduce(0) { $0 + $1.comics.count } ?? 0) }
    }
    private static let itemBudget = 2_000
    private static let entryBudget = 24
    private static let ttl: TimeInterval = 10 * 60
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    /// Bumped by `invalidate()`; writes carry the generation their load began in.
    private(set) var generation = 0

    func invalidate() {
        generation += 1
        entries = [:]
        order = []
    }

    // Reads do not mutate (the shelf page reads in its body): an expired entry answers as a
    // miss and is pruned on the next write.
    func state(for id: String) -> State? {
        guard let entry = entries[id], !expired(entry) else { return nil }
        return entry.state
    }
    func shelves(for id: String) -> [MangaShelf]? {
        guard let entry = entries[id], !expired(entry) else { return nil }
        return entry.shelves
    }

    func keep(_ state: State, for id: String, generation: Int) {
        guard generation == self.generation else { return }
        guard !Self.carriesProxy(state.comics), !Self.carriesProxy(state.next) else { drop(id); return }
        var entry = liveEntry(for: id)
        // A load from a rebuilt grid finishing after a newer one paged further: its shorter
        // list and older cursor would lose the pages between, so it does not land.
        if let kept = entry.state, kept.comics.count > state.comics.count { return }
        entry.state = state
        store(entry, for: id)
    }

    func keepShelves(_ shelves: [MangaShelf], for id: String, generation: Int) {
        guard generation == self.generation else { return }
        guard !shelves.contains(where: { Self.carriesProxy($0.comics) }) else { drop(id); return }
        var entry = liveEntry(for: id)
        entry.shelves = shelves
        store(entry, for: id)
    }

    private func expired(_ entry: Entry) -> Bool { Date().timeIntervalSince(entry.storedAt) >= Self.ttl }

    private func liveEntry(for id: String) -> Entry {
        guard let entry = entries[id], !expired(entry) else { return Entry() }
        return entry
    }

    private func drop(_ id: String) {
        entries[id] = nil
        order.removeAll { $0 == id }
    }

    private func store(_ entry: Entry, for id: String) {
        // Over the whole budget on its own: not retained, rather than evicting everything
        // else for one page (the page on screen keeps its own state either way).
        guard entry.items <= Self.itemBudget else { drop(id); return }
        var entry = entry
        entry.storedAt = Date()
        entries[id] = entry
        order.removeAll { $0 == id }
        order.append(id)
        // Prune expired, then evict whole entries oldest first until both budgets hold.
        for key in order where entries[key].map(expired) == true { drop(key) }
        while order.count > Self.entryBudget || order.reduce(0, { $0 + (entries[$1]?.items ?? 0) }) > Self.itemBudget {
            drop(order[0])
        }
    }

    /// A loopback proxy address in a comic's id or cover, or in the cursor that pages on.
    private static func carriesProxy(_ comics: [MangaComic]) -> Bool {
        comics.contains { carriesProxy($0.id) || carriesProxy($0.cover) }
    }
    private static func carriesProxy(_ cursor: MangaCursor?) -> Bool {
        if case .token(let token) = cursor { return carriesProxy(token) }
        return false
    }
    private static func carriesProxy(_ url: String) -> Bool {
        url.contains("/py-proxy") || url.contains("://127.0.0.1") || url.contains("://localhost") || url.contains("://[::1]")
    }
}

/// An endless grid of comics: a search, a category, a ranking or an explore list, a page at a time.
struct MangaComicGrid: View {
    let load: (MangaCursor?) async throws -> MangaPage
    var id: String
    /// Where the loaded pages survive this view being rebuilt (explore tab/source switches).
    var kept: MangaGridKept? = nil
    @State private var comics: [MangaComic] = []
    @State private var next: MangaCursor?
    @State private var finished = false
    @State private var loading = false
    @State private var failure: String?
    /// Which list a load belongs to: changing the filter while a slow page is still loading used to
    /// have the new list's load refused by the `loading` guard, and the old load's cancellation then
    /// landed on the new list as a failure.
    @State private var generation = 0
    /// The cover-header batches behind the pages shown, cancelled when the list is replaced: their
    /// covers are gone, and asking the source for them would only queue ahead of the new list's.
    @State private var prepareTasks: [UUID: Task<Void, Never>] = [:]
    @State private var loadingGeneration: Int?
    /// The list the grid holds: coming back from a comic runs the task again, and resetting then emptied the list
    /// and loaded page 1, so the page jumped back to the top (#4276).
    @State private var loadedID: String?

    var body: some View {
        VStack(spacing: 0) {
            LazyVGrid(columns: MangaLayout.columns, alignment: .leading, spacing: Layout.gridRowSpacing) {
                ForEach(comics, id: \.identity) { comic in
                    MangaComicLink(comic: comic)
                        .onAppear { if comic.identity == comics.last?.identity { Task { await more() } } }
                }
            }
            .padding(.horizontal, Layout.gutter)
            if comics.isEmpty, loading, failure == nil { ProgressView().padding(.top, 60) }
            footer
        }
        .task(id: id) {
            if loadedID == id, !comics.isEmpty || finished { return }
            loadedID = id
            // Restored whole — comics, cursor and finished together — so paging continues
            // from where it left off instead of restarting at the first page.
            if let kept, let state = kept.state(for: id), !state.comics.isEmpty || state.finished {
                comics = state.comics; next = state.next; finished = state.finished
                return
            }
            await reset()
        }
        .onDisappear { cancelPreparations() }
    }

    @ViewBuilder private var footer: some View {
        if let failure {
            EmptyResults(symbol: "exclamationmark.triangle", title: comics.isEmpty ? L10n.text("Unable to Load") : L10n.text("Unable to Load More"),
                         message: failure, action: L10n.text("Try Again")) { Task { await more() } }
        } else if comics.isEmpty, finished {
            EmptyResults(symbol: "books.vertical", title: L10n.text("No Comics"))
        } else if loading, !comics.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(24)
        } else if !finished, !comics.isEmpty {
            // Apple TV has no scrolling past the end to trigger the next page: a button does it. Not under an empty
            // grid: the first page is loading (each list's own load runs now, whatever the last one was doing).
            Button(L10n.text("Load More")) { Task { await more() } }.controlButton().frame(maxWidth: .infinity).padding(24)
        }
    }

    private func cancelPreparations() {
        for task in prepareTasks.values { task.cancel() }
        prepareTasks.removeAll()
    }

    private func reset() async {
        generation += 1
        cancelPreparations()
        comics = []; next = nil; finished = false; failure = nil
        await more()
    }

    private func more() async {
        let gen = generation
        let keptGeneration = kept?.generation ?? 0
        guard loadingGeneration != gen, !finished else { return }
        loadingGeneration = gen
        loading = true; failure = nil
        defer {
            if loadingGeneration == gen { loadingGeneration = nil }
            if gen == generation { loading = false }
        }
        do {
            let page = try await load(comics.isEmpty ? nil : next)
            guard gen == generation, !Task.isCancelled else { return }
            var known = Set(comics.map(\.identity))
            let fresh = page.comics.filter { known.insert($0.identity).inserted }
            for (key, items) in Dictionary(grouping: fresh, by: \.sourceKey) {
                let urls = items.map(\.cover)
                let token = MangaImages.shared.expectCoverPreparation(source: key, urls: urls)
                prepareTasks[token] = Task {
                    defer {
                        MangaImages.shared.finishCoverPreparation(source: key, token: token)
                        prepareTasks[token] = nil
                    }
                    await MangaImages.shared.prepareCovers(source: key, urls: urls)
                }
            }
            comics += fresh
            next = page.next
            // A page of nothing new ends paging too: some sources answer every page past the last with the same
            // comics and a cursor, and following it would load forever.
            finished = page.next == nil || fresh.isEmpty
            kept?.keep(MangaGridKept.State(comics: comics, next: next, finished: finished), for: id, generation: keptGeneration)
        } catch is CancellationError {
        } catch {
            guard gen == generation, !Task.isCancelled else { return }
            failure = error.mangaMessage
        }
    }
}

/// A source's message, shown briefly at the bottom of the page.
struct MangaNoticeBanner: ViewModifier {
    @State private var store = MangaStore.shared
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice = store.notice {
                Text(notice).font(.callout).multilineTextAlignment(.center).lineLimit(4)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .glassSurface(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(4))
                        withAnimation { store.notice = nil }
                    }
            }
        }
        .animation(.smooth, value: store.notice)
    }
}

extension View {
    /// A capsule button for tags and quick links: the glass chip on Apple TV, a glass capsule elsewhere.
    @ViewBuilder func mangaPill() -> some View {
        #if os(tvOS)
        glassPill()
        #else
        buttonStyle(MangaPillStyle())
        #endif
    }
}

#if !os(tvOS)
/// A Liquid Glass capsule, as Watch Now's source and filter chips.
private struct MangaPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline).lineLimit(1)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12).frame(minHeight: 32)
            .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
#endif

extension Error {
    /// What a comic source's failure tells the reader: the site's "too many requests" answer (拷贝漫画's 210) in words.
    var mangaMessage: String {
        if let problem = self as? MangaSiteProblem { return problem.message }
        let text = localizedDescription
        if text.contains("status code: 210") || text.contains("Status Code 210") { return L10n.text("The site is limiting requests right now. Wait a minute, then try again.") }
        let lower = text.lowercased()
        if lower.contains("not logged in") || lower.contains("login required") || lower.contains("please login") || lower.contains("please log in")
            || ["未登录", "请登录", "未登入", "請登入", "需要登录"].contains(where: text.contains) {
            return L10n.text("This source needs you to sign in. Sign in under Sources › Comic Sources.") + "\n" + L10n.text("The source said: %@", text)
        }
        // A certificate or TLS failure says only "an SSL error has occurred": say what the reader can try (#6256).
        if let urlError = self as? URLError,
           [.secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
            .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
            .clientCertificateRejected, .clientCertificateRequired].contains(urlError.code) {
            return L10n.text("Could not establish a secure connection to this source. Check your network or proxy and try again; if this is a jsDelivr repository address, try another mirror domain.")
                + "\n" + L10n.text("The source said: %@", text)
        }
        return text
    }
}

/// While a site makes requests wait (拷贝漫画's 210), how long is left, under a page's spinner.
struct MangaWaitNote: View {
    @State private var store = MangaStore.shared
    var body: some View {
        if let until = store.throttledUntil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(until.timeIntervalSince(context.date).rounded(.up))
                if left > 0 {
                    Text(L10n.text("The site asked to slow down. Continuing in %d s…", left))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).monospacedDigit()
                }
            }
        }
    }
}

extension MangaSiteProblem {
    /// What happened, in words, then what the source itself said.
    var message: String {
        let reason: String = switch kind {
        case .regionBlocked: L10n.text("%@ blocks visitors from your region (HTTP %lld). The app can't get around this; try another source.", host, status)
        case .browserCheck: L10n.text("%@ asks for a browser check (HTTP %lld) that the app can't pass. Pick another domain in this source's settings, or try another source.", host, status)
        case .rateLimited: L10n.text("%@ is limiting requests right now (HTTP %lld). Wait a minute, then try again.", host, status)
        case .signInNeeded: L10n.text("%@ needs you to sign in (HTTP %lld). Sign in under Sources › Comic Sources.", host, status)
        case .notFound: L10n.text("%@ couldn't find this page (HTTP %lld). The source may be out of date; check for an update under Sources › Comic Sources.", host, status)
        case .serverError: L10n.text("%@ is having problems (HTTP %lld). Try again later.", host, status)
        case .refused: L10n.text("%@ refused the request (HTTP %lld).", host, status)
        case .unreachable: L10n.text("Couldn't reach %@. The site may be down or blocked on your network.", host)
        }
        return detail.isEmpty ? reason : reason + "\n" + L10n.text("The source said: %@", detail)
    }
}

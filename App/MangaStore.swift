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
    /// Sources the viewer hid (#7182): still installed and listed under Comic Sources, but left out of
    /// searching and browsing until shown again. The open profile's, as its sources are.
    private(set) var hiddenSourceKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "manga.hiddenSources") ?? [])
    /// The sources searching and browsing ask: the installed ones not hidden.
    var visibleSources: [MangaInstalledSource] { sources.filter { !hiddenSourceKeys.contains($0.key) } }
    func setHidden(_ hidden: Bool, _ keys: [String]) {
        if hidden { hiddenSourceKeys.formUnion(keys) } else { hiddenSourceKeys.subtract(keys) }
        profileDefaults.set(Array(hiddenSourceKeys).sorted(), forKey: "manga.hiddenSources")
        if let selectedSource, hiddenSourceKeys.contains(selectedSource) {
            self.selectedSource = visibleSources.first?.key
        }
    }
    /// Hides the source being browsed, from its own page (#10896): looked at, found wanting, gone, without going
    /// back to search for it among the installed sources. Browsing moves to the next visible source, as
    /// `setHidden` already does; the notice says where it can be shown again.
    func hideBrowsedSource(_ key: String) {
        setHidden(true, [key])
        notice = L10n.text("Hidden “%@”. Show it again under Comic Sources › Check Comic Sources.", name(of: key))
    }
    /// What a comic search matches: the title, or the author in the subtitle, as book search offers (#10039).
    var searchDimension: CatalogSearchDimension = CatalogSearchDimension(rawValue: UserDefaults.standard.string(forKey: "manga.searchDimension") ?? "") ?? .title {
        didSet { UserDefaults.standard.set(searchDimension.rawValue, forKey: "manga.searchDimension") }
    }
    /// How closely a comic search filters source answers, as book search offers (#10039).
    var searchMode: CatalogSearchMode = CatalogSearchMode(rawValue: UserDefaults.standard.string(forKey: "manga.searchMode") ?? "") ?? .fuzzy {
        didSet { UserDefaults.standard.set(searchMode.rawValue, forKey: "manga.searchMode") }
    }
    private(set) var cloudLibraries = CloudComicLibraries()
    private(set) var repositories: [URL] = MangaSources.shared.repositories
    /// Where the open profile keeps its comics; the main profile's until the store opens another (`open`).
    @ObservationIgnored private(set) var storage = MangaProfileStorage.main
    /// The open profile's defaults, for its choices: the main defaults for the main profile.
    @ObservationIgnored private var profileDefaults = UserDefaults.standard
    /// Where the shelf below is saved: rows of the open profile's `UserDatabase` (the main one's copied once from its
    /// JSON files).
    @ObservationIgnored private var shelfStore = MangaShelfStore(database: MangaProfileStorage.main.database, legacyRoot: MangaProfileStorage.main.root)
    /// Bumps when another profile opens, so a check for new chapters begun in the last one doesn't save into this one.
    private(set) var generation = 0
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    private(set) var favorites: [MangaLibrary.Favorite] = [] { didSet { favoriteIDs = Set(favorites.map(\.id)) } }
    /// Every cover on a source's page asks whether it is saved.
    private(set) var favoriteIDs: Set<String> = []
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
        didSet {
            UserDefaults.standard.set(readerMode.rawValue, forKey: "manga.readerMode")
            if readerMode.paged { scrollsRightToLeft = readerMode == .rightToLeft }
        }
    }
    /// Which way Horizontal Scroll runs: as the pages last turned, so a reader of Japanese comics keeps their direction.
    var scrollsRightToLeft: Bool {
        didSet { UserDefaults.standard.set(scrollsRightToLeft, forKey: "manga.scrollsRightToLeft") }
    }
    /// How a paged screen turns: the slide the reader already had, UIKit's paper curl, or an overlay (#8408). Kept
    /// across comics and launches; the vertical reader keeps its own scrolling whatever this says.
    var turnStyle: MangaTurnStyle {
        didSet { UserDefaults.standard.set(turnStyle.rawValue, forKey: "manga.turnStyle") }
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
    /// Whether the comic reader shows the Translate Page button in its top bar (#8622).
    var showsTranslateButton = UserDefaults.standard.object(forKey: "manga.showsTranslateButton") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsTranslateButton, forKey: "manga.showsTranslateButton") }
    }
    /// Whether the vertical reader shows the scroll scrubber at the right edge (#10192). On by default, as
    /// before; readers who hold the column while reading can turn it off so it doesn't cover the page.
    var showsScrollScrubber = UserDefaults.standard.object(forKey: "manga.showsScrollScrubber") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsScrollScrubber, forKey: "manga.showsScrollScrubber") }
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
        let mode = MangaReaderMode(rawValue: UserDefaults.standard.string(forKey: "manga.readerMode") ?? "") ?? .rightToLeft
        #else
        let mode = MangaReaderMode(rawValue: UserDefaults.standard.string(forKey: "manga.readerMode") ?? "") ?? .vertical
        #endif
        readerMode = mode
        scrollsRightToLeft = UserDefaults.standard.object(forKey: "manga.scrollsRightToLeft") as? Bool ?? (mode == .rightToLeft)
        turnStyle = MangaTurnStyle(rawValue: UserDefaults.standard.string(forKey: "manga.turnStyle") ?? "") ?? .slide
        let shelf = shelfStore.load()
        favorites = shelf.favorites; history = shelf.history; bookmarks = shelf.bookmarks; readChapters = shelf.read; updates = shelf.updates
        favoriteIDs = Set(shelf.favorites.map(\.id))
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

    var currentSource: MangaInstalledSource? { visibleSources.first { $0.key == selectedSource } ?? visibleSources.first }

    // MARK: Profiles (#7714, #7700)

    /// Shows another profile's comics from now on: its sources and source lists, its shelf, and its choices about them.
    /// Called as the profile opens, before iCloud sync listens again, so the main profile's sync only ever sees its own.
    func open(_ next: MangaProfileStorage, defaults: UserDefaults) {
        guard next != storage else { return }
        storage = next
        profileDefaults = defaults
        cloudLibraries = CloudComicLibraries(defaults: defaults)
        updateTask?.cancel()
        updateTask = nil
        generation += 1
        MangaGridKept.shared.invalidate()
        checkingUpdates = false
        notice = nil
        shelfStore = MangaShelfStore(database: next.database, legacyRoot: next.root)
        let shelf = shelfStore.load()
        favorites = shelf.favorites; history = shelf.history; bookmarks = shelf.bookmarks; readChapters = shelf.read; updates = shelf.updates
        modes = defaults.dictionary(forKey: "manga.readerModes") as? [String: String] ?? [:]
        MangaSources.shared.open(root: next.root)
        hiddenSourceKeys = Set(defaults.stringArray(forKey: "manga.hiddenSources") ?? [])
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
                 report: inout BackupReport, progress: RestoreProgress? = nil, after earlier: Int = 0) async {
        if parts.contains(.comics) {
            if other == storage { restoreShelf(favorites: comics.favorites, history: comics.history, mode: mode) }
            else { MangaProfileLibrary(other).restoreShelf(comics, mode: mode) }
        }
        if parts.contains(.comicSources) {
            await BackupSources.restoreComics(comics, into: sources(of: other), mode: mode, report: &report, progress: progress, after: earlier)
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

    func isFavorite(_ comic: MangaComic) -> Bool { favoriteIDs.contains(comic.identity) }
    func toggleFavorite(_ comic: MangaComic) {
        if isFavorite(comic) { favorites.removeAll { $0.id == comic.identity } }
        else { favorites.insert(MangaLibrary.Favorite(comic: comic), at: 0) }
        shelfStore.save(favorites: favorites)
        NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
    }

    func progress(_ comic: MangaComic) -> MangaLibrary.Progress? { history.first { $0.id == comic.identity } }
    func record(_ progress: MangaLibrary.Progress) {
        // Incognito (#3021): where reading stopped isn't kept, and the comic doesn't join Continue Reading.
        guard Incognito.remembers(.manga) else { return }
        // A Komga server keeps the page too, so its other readers resume there.
        MangaRuntime.shared.reportProgress(progress.comic.sourceKey, chapter: progress.chapterID,
                                           page: progress.page, pageCount: progress.pageCount)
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
        ReadingReporter.shared.read(.init(progress.comic), part: progress.chapterID ?? "", chapter: progress.chapterIndex, of: progress.chapterCount)
        let finished = progress.pageCount > 0 && progress.page >= progress.pageCount - 1
        BangumiSync.shared.read(.init(progress.comic), part: progress.chapterID ?? "", finished: finished) { .init(title: progress.chapterTitle, finished: finished) }
        // The reader lists the chapters: what came out is seen.
        saw(progress.chapterCount, of: progress.comic)
    }
    func forget(_ progress: MangaLibrary.Progress) {
        YearLogStore.shared.forget(ReadingCommunity.Book(progress.comic))
        history.removeAll { $0.id == progress.id }
        shelfStore.save(history: history)
        NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        // Removing a comic from the history removes what was read of it too.
        if readChapters.forget(progress.id) { shelfStore.save(read: readChapters) }
    }
    /// Removing several at once from the history page's selection: each comic goes the way
    /// `forget` takes it, with the save and the sync notice sent once for the batch.
    func forgetAll(_ progresses: [MangaLibrary.Progress]) {
        guard !progresses.isEmpty else { return }
        let ids = Set(progresses.map(\.id))
        for progress in progresses { YearLogStore.shared.forget(ReadingCommunity.Book(progress.comic)) }
        history.removeAll { ids.contains($0.id) }
        shelfStore.save(history: history)
        NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        var readChanged = false
        for id in ids { readChanged = readChapters.forget(id) || readChanged }
        if readChanged { shelfStore.save(read: readChapters) }
    }
    /// Taking several comics off the shelf at once (#10742): each goes the way removing it by hand
    /// would — favorite, history and bookmarks together — with the saves and sync notices sent once
    /// for the batch. Cached chapters stay, so a cached comic can still stand under Cached.
    func removeFromShelf(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for progress in history where ids.contains(progress.id) { YearLogStore.shared.forget(ReadingCommunity.Book(progress.comic)) }
        var shelf = MangaShelfState(favorites: favorites, history: history, bookmarks: bookmarks, read: readChapters, updates: updates)
        let changed = shelf.remove(ids)
        guard changed.favorites || changed.history || changed.bookmarks else { return }
        if changed.favorites {
            favorites = shelf.favorites
            shelfStore.save(favorites: favorites)
            NotificationCenter.default.post(name: Self.favoritesChanged, object: nil)
        }
        if changed.history {
            history = shelf.history
            shelfStore.save(history: history)
            NotificationCenter.default.post(name: Self.historyChanged, object: nil)
        }
        if changed.bookmarks {
            bookmarks = shelf.bookmarks
            shelfStore.save(bookmarks: bookmarks)
        }
        if shelf.read != readChapters { readChapters = shelf.read; shelfStore.save(read: readChapters) }
        if shelf.updates != updates { updates = shelf.updates; shelfStore.save(updates: updates) }
    }
    func clearHistory() {
        YearLogStore.shared.forgetAll(.comic)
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
    func markChaptersRead(upTo chapter: MangaChapter, in list: [MangaChapter], chapters: [MangaChapter], groupEnds: [Int], of comic: MangaComic) {
        if readChapters.mark(upTo: chapter.id, in: list.map(\.id), of: comic.identity) { shelfStore.save(read: readChapters) }
        guard let marked = chapters.firstIndex(of: chapter) else { return }
        let current = progress(comic).flatMap { progress in chapters.firstIndex { $0.id == progress.chapterID } }
        let next = marked + 1
        guard next < chapters.count, current.map({ $0 <= marked }) ?? true else { return }
        record(MangaLibrary.Progress(comic: comic, chapterID: chapters[next].id, chapterTitle: chapters[next].title, chapterIndex: next,
                                     chapterCount: chapters.count, page: 0, pageCount: 0,
                                     chaptersLeft: MangaLibrary.Progress.chaptersLeft(after: next, groupEnds: groupEnds)))
    }

    /// Mark as Read on the bookshelf (#10513): every chapter of the comic is marked read, and reading progress moves to
    /// the last chapter, finished, so Continue Reading has nothing left. Does nothing when the chapter list can't be had.
    func markComicRead(_ comic: MangaComic) async {
        guard let details = try? await MangaRuntime.shared.details(comic.sourceKey, id: comic.id) else { return }
        let chapters = details.chapters
        guard let last = chapters.last else { return }
        let order = chapters.map(\.id)
        var changed = readChapters.mark(upTo: last.id, in: order, of: comic.identity)
        // Groups can be listed out of the flat order; mark every chapter whatever its place.
        for id in order where !id.isEmpty && !readChapters.isRead(id, of: comic.identity) {
            readChapters.mark(id, of: comic.identity)
            changed = true
        }
        if changed { shelfStore.save(read: readChapters) }
        let index = chapters.count - 1
        record(MangaLibrary.Progress(comic: comic, chapterID: last.id, chapterTitle: last.title, chapterIndex: index,
                                     chapterCount: chapters.count, page: 0, pageCount: 1, chaptersLeft: 0))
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

    func mode(for comic: MangaComic) -> MangaReaderMode {
        if let saved = modes[comic.identity] { return MangaReaderMode(rawValue: saved) ?? readerMode }
        // Saved under the pre-escaping key, unless that key is another shelf comic's current key.
        let legacy = comic.legacyIdentity
        if legacy != comic.identity,
           !(favorites.contains { $0.id == legacy } || history.contains { $0.id == legacy }) {
            return modes[legacy].flatMap(MangaReaderMode.init(rawValue:)) ?? readerMode
        }
        return readerMode
    }
    func setMode(_ mode: MangaReaderMode, for comic: MangaComic) {
        // The last mode chosen is the default a new comic opens in (#4565), not only this comic's.
        readerMode = mode
        modes[comic.identity] = mode.rawValue
        // The pre-escaping key goes, unless it is another shelf comic's current key.
        if comic.legacyIdentity != comic.identity,
           !(favorites.contains { $0.id == comic.legacyIdentity } || history.contains { $0.id == comic.legacyIdentity }) {
            modes[comic.legacyIdentity] = nil
        }
        profileDefaults.set(modes, forKey: "manga.readerModes")
    }

    // MARK: New chapters (#1105)

    /// Chapters a favorite gained since the viewer last saw its list.
    func newChapters(_ comic: MangaComic) -> Int { updates.newChapters(comic.identity) }
    #if DEBUG
    func qaNewChapters(_ count: Int, total: Int, of comic: MangaComic) {
        updates.found(total - count, for: comic.identity); updates.found(total, for: comic.identity)
    }
    #endif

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

    /// Pulling the bookshelf down (#10561, #10562): a forced check, waited for so the spinner stays while it runs.
    /// A check already running is waited for instead of started again.
    func refreshShelf() async {
        if !checkingUpdates { checkUpdates(force: true) }
        // The check carries on when the pull is over early (the page left): what it found so far isn't wasted.
        guard checkingUpdates, let task = updateTask else { return }
        await task.value
    }

    /// The same check for `ShelfNotifications`, waited for, and stopped when the caller is.
    func checkUpdatesForAlerts(grew: @escaping (MangaComic, _ newChapters: Int, _ count: Int) -> Void) async {
        guard !checkingUpdates else { return }
        checkUpdates(grew: grew)
        guard checkingUpdates, let task = updateTask else { return }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Asks each favorite's source for its chapters, one comic after another, at most every six hours. Started when
    /// the Manga page shows; it carries on if the viewer leaves, so a check that began isn't wasted.
    /// `force`: the viewer asked (the Favorites page's refresh), so the six-hour wait doesn't apply and
    /// every favorite is asked, not one rotating batch of forty.
    /// `grew` hears of each comic with chapters neither the last check nor the viewer had seen.
    func checkUpdates(force: Bool = false, grew: @escaping (MangaComic, _ newChapters: Int, _ count: Int) -> Void = { _, _, _ in }) {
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
        updateTask = Task(priority: .utility) {
            var asked = 0
            let answered = await MangaUpdates.check(comics, current: { generation == started }) { comic in
                asked += 1
                return try await MangaRuntime.shared.onlineDetails(comic.sourceKey, id: comic.id, fresh: true).chapters.count
            } found: { comic, count in
                // Chapters beyond both what the last check found and what the viewer has seen
                // are new since then (#8139); a first count is not news (`MangaUpdates.found`).
                let known = max(updates.latest[comic.identity] ?? 0, updates.seen[comic.identity] ?? 0)
                let seen = updates.seen[comic.identity]
                updates.found(count, for: comic.identity)
                if let seen, count > known { grew(comic, count - seen, count) }
            }
            guard generation == started else { return }
            if Task.isCancelled {
                // A background check the system cut short: what it found stays, and the next goes on from there.
                updates.nextCheck = start + max(0, asked - 1)
                shelfStore.save(updates: updates)
                checkingUpdates = false
                return
            }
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

    func install(_ address: URL, profile: URL? = nil) async throws {
        try await MangaSources.shared.install(from: address, profile: profile)
        reloadSources()
    }
    func install(_ entry: MangaRepositoryEntry, profile: URL? = nil) async throws {
        try await MangaSources.shared.install(from: entry.address, entry: entry, profile: profile)
        reloadSources()
    }
    func remove(_ key: String, profile: URL? = nil) async {
        await MangaSources.shared.remove(key, profile: profile)
        reloadSources()
    }
    func addRepository(_ url: URL, name: String? = nil) { MangaSources.shared.addRepository(url, name: name); reloadSources() }
    func removeRepository(_ url: URL) { MangaSources.shared.removeRepository(url); reloadSources() }
    func move(_ offsets: IndexSet, _ destination: Int) { MangaSources.shared.move(fromOffsets: offsets, toOffset: destination); reloadSources() }
}

enum MangaReaderMode: String, CaseIterable, Identifiable {
    /// Pages one under another, scrolled continuously (webtoons, and most Chinese comics).
    case vertical
    /// Pages side by side, scrolled continuously (#5322), the way the paged reader last turned.
    case horizontal
    /// One page at a time, turned to the right (Western comics, manhua).
    case leftToRight
    /// One page at a time, turned to the left (Japanese manga).
    case rightToLeft
    /// A page whole, then its panels one by one.
    case panels
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vertical: L10n.text("Vertical Scroll")
        case .horizontal: L10n.text("Horizontal Scroll")
        case .leftToRight: L10n.text("Left to Right")
        case .rightToLeft: L10n.text("Right to Left")
        case .panels: L10n.text("Panel by Panel")
        }
    }
    var symbol: String {
        switch self {
        case .vertical: "arrow.down.to.line.compact"
        case .horizontal: "arrow.left.and.right"
        case .leftToRight: "arrow.right.to.line.compact"
        case .rightToLeft: "arrow.left.to.line.compact"
        case .panels: "square.grid.2x2"
        }
    }
    var paged: Bool { self == .leftToRight || self == .rightToLeft }
    /// Shows a page at a time, so the pages around it are decoded ahead.
    var singlePage: Bool { paged || self == .panels }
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
    /// For the cover drawn when there is no picture.
    let title: String
    var author = ""
    /// On a spine: no words in the drawn cover.
    var small = false
    /// The drawn cover while the picture loads too: on a shelf, where every book has its look.
    var atOnce = false
    @State private var loaded: CGImage?
    @State private var missing: String?
    #if os(macOS)
    @Environment(\.coverPicture) private var coverPicture
    #endif
    /// Covers that didn't come, and when: a book turned out on its shelf is another view of one just asked for, and
    /// neither waits for it again nor asks again within a minute.
    @MainActor private static var misses: [String: Date] = [:]
    private var key: String { source + "\n" + url }
    private var draws: Bool { atOnce || url.isEmpty || missing == key || Self.misses[key] != nil }
    /// At hand already: in the first frame, not after one of the stand-in.
    private var image: CGImage? { loaded ?? MangaCoverCache.shared.image(key) }
    var body: some View {
        #if os(tvOS)
        // One image cropped to the frame and never clipped, as PosterImage draws Watch Now's and Discover's covers: the
        // card button lifts the first image in its label and draws the glass rim around it. A clipped stack never grew.
        TVCoverImage(image: image ?? (draws ? DrawnCover.picture(title: title, author: small ? "" : author, wordless: small) : nil), symbol: "book.closed")
        .task(id: key) { await load() }
        #else
        #if os(macOS)
        let _ = coverPicture?.picture = image
        #endif
        ZStack {
            if let image {
                Rectangle().fill(Color(white: 0.2))
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if draws {
                DrawnCover(title: title, author: author, wordless: small)
            } else {
                Rectangle().fill(Color(white: 0.2))
                Image(systemName: "book.closed").font(.title2).foregroundStyle(.white.opacity(0.5))
            }
        }
        .clipped()
        .task(id: key) { await load() }
        #endif
    }

    private func load() async {
        if let cached = MangaCoverCache.shared.image(key) { loaded = cached; return }
        loaded = nil
        guard !url.isEmpty else { return }
        if let at = Self.misses[key], Date().timeIntervalSince(at) < 60 { missing = key; return }
        // Once more a little later: at launch a source may still be starting.
        for wait in [0.0, 4] {
            if wait > 0 { do { try await Task.sleep(for: .seconds(wait)) } catch { return } }
            // Titles show before cover headers are ready, but this cover's first uncached request
            // waits for its source's preparation, so no placeholder is fetched or cached ahead of
            // the address the source rewrites it to.
            let found = await Self.image(source: source, url: url)
            guard !Task.isCancelled else { return }
            if let found {
                Self.misses[key] = nil
                if draws { withAnimation(.easeOut(duration: 0.25)) { loaded = found; missing = nil } } else { loaded = found }
                return
            }
            missing = key
            if wait > 0 { Self.misses[key] = Date() }
        }
    }
}

extension MangaCover {
    /// The cover as the lists show it, kept after the first time; nil when it can't be had.
    static func image(source: String, url: String) async -> CGImage? {
        let key = source + "\n" + url
        if let cached = MangaCoverCache.shared.image(key) { return cached }
        guard !url.isEmpty, let data = try? await MangaImages.shared.data(source: source, url: url, kind: .cover) else { return nil }
        guard let decoded = await Task.detached(priority: .userInitiated, operation: { MangaImages.bitmap(data, width: 480) }).value else { return nil }
        MangaCoverCache.shared.store(decoded, key)
        return decoded
    }
    /// The cover for a large place, not kept.
    static func sharp(source: String, url: String, width: CGFloat) async -> CGImage? {
        guard !url.isEmpty, let data = try? await MangaImages.shared.data(source: source, url: url, kind: .cover) else { return nil }
        return await MangaDecodeGate.shared.decode(foreground: true) { MangaImages.bitmap(data, width: width) }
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
    /// Chapters left after the one being read (#10023), badged on the opposite corner from `newChapters`,
    /// so a cover can say both. Zero where no progress is known.
    var remainingChapters = 0
    /// A cover met while browsing says it is in the library already.
    var marksSaved = false
    var body: some View {
        #if os(tvOS)
        // Watch Now's and Discover's card (WatchNowTVCover): a 2:3 cover the focus lift grows, and one line of title and
        // one of detail under it that move down with it.
        let detail = caption ?? (showsSource ? MangaStore.shared.name(of: comic.sourceKey) : comic.subtitle)
        VStack(spacing: 5) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { MangaCover(source: comic.sourceKey, url: comic.cover, title: comic.title, author: comic.subtitle) }
                .coverOverlay(alignment: .topTrailing) { trailingBadge }
                .coverOverlay(alignment: .topLeading) { if newChapters > 0 { MangaRibbon() } }
                .bangumiScore(.init(comic))
            TVCoverCaption(title: comic.title, detail: detail)
        }
        .accessibilityElement(children: .combine)
        // The badges are painted into the cover, so their counts are said here.
        .accessibilityValue([remainingChapters > 0 ? L10n.text("%d chapters left", remainingChapters) : nil,
                             newChapters > 0 ? L10n.text("%d new", newChapters) : nil]
            .compactMap { $0 }.joined(separator: ", "))
        #else
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { MangaCover(source: comic.sourceKey, url: comic.cover, title: comic.title, author: comic.subtitle) }
                .overlay(alignment: .topLeading) { if newChapters > 0 { MangaRibbon() } }
                .posterClip(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) { trailingBadge }
                .bangumiScore(.init(comic))
                .zoomCover(cornerRadius: 10)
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
    @ViewBuilder private var remainingBadge: some View {
        if remainingChapters > 0 {
            Text(L10n.text("%d chapters left", remainingChapters))
                .font(.caption2.weight(.bold)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(6)
                .accessibilityLabel(L10n.text("%d chapters left", remainingChapters))
        }
    }

    /// Chapters left when that is known, else that the comic is saved.
    @ViewBuilder private var trailingBadge: some View {
        if remainingChapters > 0 { remainingBadge } else if marksSaved, MangaStore.shared.isFavorite(comic) { MangaSavedMark() }
    }
}

/// Opens a comic's page, or goes straight back into the reader where the shelf or the history asks (#11150).
struct MangaComicLink: View {
    let comic: MangaComic
    var continuesReading = false
    var caption: String? = nil
    var showsSource = false
    var newChapters = 0
    var remainingChapters = 0
    /// Off among the favorites themselves.
    var marksSaved = true
    var body: some View {
        RouteLink { MangaDetailView(comic: comic, continuesReading: continuesReading) } label: {
            MangaCard(comic: comic, caption: caption, showsSource: showsSource, newChapters: newChapters,
                      remainingChapters: remainingChapters, marksSaved: marksSaved)
        }
            .cardButton()
    }
}

#if os(tvOS)
/// The words under a comic's or a book's cover on Apple TV: up to two lines of title, so a series' ending shows, then a
/// line of detail right under it. Always as tall as two lines, so every row of covers keeps its baseline.
struct TVCoverCaption: View {
    let title: String
    let detail: String
    var quiet: Color = .white.opacity(0.6)
    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 26)).lineLimit(2)
            Text(detail.isEmpty ? " " : detail).font(.system(size: 22, weight: .medium)).foregroundStyle(quiet).lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 94, maxHeight: 94, alignment: .top)
        .cardCaption()
    }
}
#endif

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
    /// Chapters left by comic identity, badged as well (#10023).
    var remainingChapters: [String: Int] = [:]
    var route: Route? = nil
    let link: (MangaComic) -> Content
    @Environment(\.openRoute) private var openRoute

    #if os(tvOS)
    var gutter = Layout.gutter
    #else
    var gutter = DiscoverLayout.gutter
    #endif

    var body: some View {
        #if os(tvOS)
        // Watch Now's rail: its heading, covers that lift, and See All waiting at the start of the row.
        WatchNowTVRail(title: title, seeAll: route.map { WatchNowTVSeeAll(height: WatchNowTVCover.height, route: $0) }, gutter: gutter) {
            ForEach(comics, id: \.listID) { comic in
                link(comic)
                    .frame(width: MangaLayout.cardWidth)
            }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            WatchNowPhoneHeading(title: title, route: route, gutter: gutter)
            row
        }
        #endif
    }

    private var row: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Layout.cardSpacing) {
                ForEach(comics, id: \.listID) { comic in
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
         newChapters: [String: Int] = [:], remainingChapters: [String: Int] = [:], route: Route? = nil, gutter: CGFloat? = nil) {
        self.title = title
        self.comics = comics
        self.captions = captions
        self.showsSource = showsSource
        self.newChapters = newChapters
        self.remainingChapters = remainingChapters
        self.route = route
        if let gutter { self.gutter = gutter }
        self.link = { comic in MangaComicLink(comic: comic, caption: captions[comic.identity], showsSource: showsSource,
                                               newChapters: newChapters[comic.identity] ?? 0,
                                               remainingChapters: remainingChapters[comic.identity] ?? 0) }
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
                ForEach(shown, id: \.listID) { MangaComicLink(comic: $0) }
            }
            .padding(Layout.gutter)
            .frame(maxWidth: Layout.maxWidth).frame(maxWidth: .infinity)
        }
        .browseSearchable(text: $query, prompt: L10n.text("Comic title or author"))
        .background { Backdrop() }
        .screenTitle(title)
    }
}

/// An endless grid of comics: a search, a category, a ranking or an explore list, a page at a time.
struct MangaComicGrid: View {
    private let load: (MangaCursor?) async throws -> (shelves: [MangaShelf], page: MangaPage)
    let id: String
    private let kept: MangaGridKept?
    private let mixedShelves: Binding<[MangaShelf]>?

    init(load: @escaping (MangaCursor?) async throws -> MangaPage, id: String, kept: MangaGridKept? = nil) {
        self.load = { ([], try await load($0)) }
        self.id = id
        self.kept = kept
        mixedShelves = nil
    }

    init(mixed: @escaping (MangaCursor?) async throws -> (shelves: [MangaShelf], page: MangaPage),
         id: String, shelves: Binding<[MangaShelf]>, kept: MangaGridKept) {
        load = mixed
        self.id = id
        self.kept = kept
        mixedShelves = shelves
    }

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
                ForEach(comics, id: \.listID) { comic in
                    MangaComicLink(comic: comic)
                        .onAppear { if comic.listID == comics.last?.listID { Task { await more() } } }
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
                mixedShelves?.wrappedValue = state.shelves
                comics = state.comics; next = state.next; finished = state.finished
                return
            }
            await reset()
        }
        .onDisappear {
            // A Load More task can outlive this grid and start another cover batch.
            generation += 1
            loading = false
            cancelPreparations()
        }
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
        guard loadingGeneration != gen, !finished, loadedID == id else { return }
        let request = UUID()
        kept?.begin(id, request: request)
        func current() -> Bool {
            gen == generation && !Task.isCancelled && loadedID == id && kept?.current(id, request: request) != false
        }
        loadingGeneration = gen
        loading = true; failure = nil
        defer {
            kept?.end(id, request: request)
            if loadingGeneration == gen { loadingGeneration = nil }
            if gen == generation { loading = false }
        }
        do {
            let first = comics.isEmpty
            let (shelves, page) = try await load(first ? nil : next)
            guard current() else { return }
            var known = Set(comics.map(\.listID))
            let fresh = page.comics.filter { known.insert($0.listID).inserted }
            for (key, items) in Dictionary(grouping: fresh + (first ? shelves.flatMap(\.comics) : []), by: \.sourceKey) {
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
            if first { mixedShelves?.wrappedValue = shelves }
            comics += fresh
            next = page.next
            // A page of nothing new ends paging too: some sources answer every page past the last with the same
            // comics and a cursor, and following it would load forever.
            finished = page.next == nil || fresh.isEmpty
            kept?.keep(.init(comics: comics, next: next, finished: finished, shelves: mixedShelves?.wrappedValue ?? []),
                       for: id, request: request)
        } catch is CancellationError {
        } catch {
            guard current() else { return }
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

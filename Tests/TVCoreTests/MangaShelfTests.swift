import Foundation
import Testing
@testable import TVCore

/// The comic shelf moved from five JSON files into rows of a `UserDatabase` (`MangaShelfStore`).
private final class ShelfFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "mangashelf-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var legacy: URL { url.appending(path: "Manga", directoryHint: .isDirectory) }
    var database: URL { UserDatabase.url(folder: url) }
    func file(_ name: MangaShelfStore.File) -> URL { legacy.appending(path: name.rawValue) }
    func bytes(_ name: MangaShelfStore.File) -> Data? { try? Data(contentsOf: file(name)) }

    @MainActor func store(database: Bool = true) -> MangaShelfStore { MangaShelfStore(database: database ? self.database : nil, legacyRoot: legacy) }

    /// The JSON files as build 82 wrote them.
    func plant(_ shelf: MangaShelfState) throws {
        let encoder = JSONEncoder()
        try encoder.encode(shelf.favorites).write(to: file(.favorites))
        try encoder.encode(shelf.history).write(to: file(.history))
        try encoder.encode(shelf.bookmarks).write(to: file(.bookmarks))
        try encoder.encode(shelf.read).write(to: file(.read))
        try encoder.encode(shelf.updates).write(to: file(.updates))
    }
}

private func sampleShelf(comics: Int = 12) -> MangaShelfState {
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    var shelf = MangaShelfState()
    shelf.history = (0..<comics).map { syncProgress($0, chapter: $0 + 3, at: base.addingTimeInterval(Double(-$0 * 60))) }
    shelf.favorites = stride(from: 0, to: comics, by: 2).map { MangaLibrary.Favorite(comic: syncComic($0), added: base.addingTimeInterval(Double(-$0))) }
    shelf.bookmarks = (0..<3).map { MangaLibrary.Bookmark(comic: syncComic($0), chapterID: "c\($0)", chapterTitle: "Chapter \($0)", chapterIndex: $0, added: base.addingTimeInterval(Double(-$0))) }
    for index in 0..<comics { for chapter in 0..<(index + 1) { shelf.read.mark("chapter-\(chapter)", of: syncComic(index).identity) } }
    for favorite in shelf.favorites { shelf.updates.found(20, for: favorite.id); shelf.updates.found(23, for: favorite.id) }
    shelf.updates.saw(25, of: syncComic(2).identity)
    shelf.updates.checked = Date(timeIntervalSince1970: 1_800_000_123)
    return shelf
}

private func count(_ database: URL, _ sql: String) throws -> Int {
    try #require(UserDatabase.open(database)).read { try $0.scalar(sql) } ?? 0
}

/// The (id, ord) of a list's rows.
private func ords(_ database: URL, list: String) throws -> [String: Int] {
    let rows = try #require(UserDatabase.open(database)).read { db in
        try db.query("SELECT id, ord FROM items WHERE list = ?", [.text(list)]) { ($0.string(0) ?? "", $0.int(1)) }
    }
    return Dictionary(rows, uniquingKeysWith: { first, _ in first })
}

@Test @MainActor func comicShelfIsCopiedFromItsJSONFilesOnceAndTheFilesAreLeftAsTheyWere() throws {
    let folder = ShelfFolder()
    let shelf = sampleShelf()
    try folder.plant(shelf)
    let before = MangaShelfStore.File.allCases.map(folder.bytes)

    let store = folder.store()
    #expect(store.load() == shelf)
    #expect(store.usesDatabase)
    #expect(MangaShelfStore.File.allCases.map(folder.bytes) == before)
    #expect(try count(folder.database, "SELECT count(*) FROM imported WHERE store LIKE 'manga%'") == 5)

    // An older build writes the JSON again: the rows stay what was copied, nothing is copied twice.
    var older = shelf
    older.history.removeAll()
    older.favorites.removeAll()
    older.read = .init()
    try folder.plant(older)
    #expect(folder.store().load() == shelf)
    #expect(try count(folder.database, "SELECT count(*) FROM items WHERE list = 'mangaHistory'") == shelf.history.count)
}

@Test @MainActor func comicShelfSavesRoundTripThroughTheDatabase() throws {
    let folder = ShelfFolder()
    let store = folder.store()
    #expect(store.load() == MangaShelfState())
    let shelf = sampleShelf()
    store.save(favorites: shelf.favorites)
    store.save(history: shelf.history)
    store.save(bookmarks: shelf.bookmarks)
    store.save(read: shelf.read)
    store.save(updates: shelf.updates)
    store.flush()
    #expect(folder.store().load() == shelf)
    // Nothing went to the JSON files.
    #expect(MangaShelfStore.File.allCases.allSatisfy { folder.bytes($0) == nil })

    // Changes: a read mark taken away, a comic's marks forgotten, a check with no date, a favorite removed.
    var next = shelf
    next.read.unmark("chapter-0", of: syncComic(3).identity)
    next.read.forget(syncComic(5).identity)
    next.read.mark("chapter-99", of: syncComic(1).identity)
    next.updates.keep(Set(next.favorites.dropFirst().map(\.id)))
    next.updates.checked = nil
    next.favorites.removeFirst()
    next.bookmarks.removeLast()
    store.save(read: next.read)
    store.save(updates: next.updates)
    store.save(favorites: next.favorites)
    store.save(bookmarks: next.bookmarks)
    store.flush()
    #expect(folder.store().load() == next)
}

@Test @MainActor func comicHistoryKeepsItsOrderAndCapAndAPageTurnWritesOneRow() throws {
    let folder = ShelfFolder()
    let store = folder.store()
    _ = store.load()
    var history = sampleShelf(comics: MangaLibrary.historyLimit).history
    store.save(history: history)
    store.flush()
    let full = try ords(folder.database, list: "mangaHistory")
    #expect(full.count == MangaLibrary.historyLimit)

    // Reading the first comic (a page turn): only its row changes.
    history[0].page += 1
    history[0].updated = history[0].updated.addingTimeInterval(2)
    store.save(history: history)
    store.flush()
    #expect(try ords(folder.database, list: "mangaHistory") == full)

    // Opening a comic further down: it moves to the front, the others keep their place numbers.
    var moved = history.remove(at: 150)
    moved.page = 3
    history.insert(moved, at: 0)
    store.save(history: history)
    store.flush()
    let after = try ords(folder.database, list: "mangaHistory")
    #expect(after.filter { $0.key != moved.id } == full.filter { $0.key != moved.id })
    #expect(after[moved.id]! < full.values.min()!)

    // A new comic over the cap: the last one goes (MangaStore trims to `historyLimit`).
    history.insert(syncProgress(9999, chapter: 1, at: Date()), at: 0)
    let dropped = history.removeLast()
    store.save(history: history)
    store.flush()
    #expect(try ords(folder.database, list: "mangaHistory")[dropped.id] == nil)
    #expect(folder.store().load().history == history)
}

@Test @MainActor func aReadMarkWritesItsOwnRow() throws {
    let folder = ShelfFolder()
    let store = folder.store()
    _ = store.load()
    var read = sampleShelf().read
    store.save(read: read)
    store.flush()
    let marks = read.read.values.reduce(0) { $0 + $1.count }
    #expect(try count(folder.database, "SELECT count(*) FROM comic_read") == marks)
    read.mark("new", of: syncComic(4).identity)
    store.save(read: read)
    store.flush()
    #expect(try count(folder.database, "SELECT count(*) FROM comic_read") == marks + 1)
    let kept = read.keep(only: [syncComic(4).identity])
    #expect(kept)
    store.save(read: read)
    store.flush()
    #expect(try count(folder.database, "SELECT count(*) FROM comic_read") == 6)
    #expect(folder.store().load().read == read)
}

/// The shelf is the app's: each `UserDatabase` file keeps its own, next to the profile data in it.
@Test @MainActor func comicShelvesInTwoFilesStayApartAndBesideContinueWatching() async throws {
    let one = ShelfFolder(), two = ShelfFolder()
    let history = PlaybackHistory(file: one.url.appending(path: "playback-history-v1.json"), database: one.database,
                                  cache: MediaCache(root: one.url.appending(path: "cache")))
    history.record(PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "s", sourceName: "S", videoID: "v",
                                          videoName: "V", episodeID: "1", episodeName: "1", episodeFlag: "line"), position: 60, duration: 1200)
    #expect(await history.flushPersistence())

    let first = one.store(), second = two.store()
    _ = first.load(); _ = second.load()
    let shelf = sampleShelf()
    first.save(history: shelf.history)
    first.save(favorites: shelf.favorites)
    first.flush()
    #expect(two.store().load() == MangaShelfState())
    #expect(one.store().load().history == shelf.history)
    #expect(PlaybackHistory(file: one.url.appending(path: "playback-history-v1.json"), database: one.database,
                            cache: MediaCache(root: one.url.appending(path: "cache"))).entries.map(\.context.videoID) == ["v"])
}

/// iCloud sync and backups read the shelf `MangaStore` holds: the same whether it came from the JSON files or the rows.
@Test @MainActor func syncAndBackupSeeTheSameShelfBeforeAndAfterTheMove() throws {
    let json = ShelfFolder(), rows = ShelfFolder()
    let shelf = sampleShelf(comics: 40)
    try json.plant(shelf)
    try rows.plant(shelf)
    let before = json.store(database: false).load()
    let migrated = rows.store()
    let after = migrated.load()
    #expect(migrated.usesDatabase)

    #expect(MangaLibrary.syncValues(before.favorites) == MangaLibrary.syncValues(after.favorites))
    #expect(MangaLibrary.syncValues(before.history) == MangaLibrary.syncValues(after.history))
    let remote = [CloudSyncItem(id: syncComic(1).identity, value: syncProgress(1, chapter: 90, at: Date(timeIntervalSince1970: 1_900_000_000)), stamp: Date())]
    #expect(MangaLibrary.adopt(remote, into: before.history) == MangaLibrary.adopt(remote, into: after.history))

    var document = BackupDocument(device: "test", appVersion: "1")
    document.comicFavorites = BackupShelves.comics(after.favorites)
    document.comicHistory = BackupShelves.comics(after.history)
    var old = BackupDocument(device: "test", appVersion: "1")
    old.comicFavorites = BackupShelves.comics(before.favorites)
    old.comicHistory = BackupShelves.comics(before.history)
    #expect(document.comicFavorites == old.comicFavorites && document.comicHistory == old.comicHistory)
    let restored = try JSONDecoder().decode(BackupDocument.self, from: JSONEncoder().encode(document))
    for mode in [BackupMode.merge, .replace] {
        #expect(BackupShelves.comics(after.history, restored.comicHistory, mode: mode) == BackupShelves.comics(before.history, old.comicHistory, mode: mode))
        #expect(BackupShelves.comics(after.favorites, restored.comicFavorites, mode: mode) == BackupShelves.comics(before.favorites, old.comicFavorites, mode: mode))
    }
    // A restore saved through the store reads back the same.
    let merged = BackupShelves.comics(after.history, restored.comicHistory, mode: .merge)
    migrated.save(history: merged)
    migrated.flush()
    #expect(rows.store().load().history == merged)
}

@Test @MainActor func aDamagedDatabaseLeavesTheShelfOnItsJSONFiles() throws {
    let folder = ShelfFolder()
    let shelf = sampleShelf()
    try folder.plant(shelf)
    let damaged = Data("not a database, just bytes".utf8) + Data(repeating: 7, count: 4096)
    try damaged.write(to: folder.database)

    let store = folder.store()
    #expect(store.load() == shelf)
    #expect(!store.usesDatabase)
    var history = shelf.history
    history.removeFirst()
    store.save(history: history)
    #expect(try JSONDecoder().decode([MangaLibrary.Progress].self, from: Data(contentsOf: folder.file(.history))) == history)
    // The damaged file is never deleted: it is the viewer's data.
    #expect(try Data(contentsOf: folder.database) == damaged)
}

@Test @MainActor func aFailedWriteIsWrittenWholeNextTime() throws {
    let folder = ShelfFolder()
    let store = folder.store()
    _ = store.load()
    var read = sampleShelf().read
    let database = try #require(UserDatabase.open(folder.database))
    _ = try database.read { try $0.execute("CREATE TRIGGER refuse BEFORE INSERT ON comic_read WHEN NEW.chapter = 'x' BEGIN SELECT RAISE(ABORT, 'refused'); END") }
    read.mark("x", of: syncComic(0).identity)
    store.save(read: read)
    store.flush()
    #expect(try count(folder.database, "SELECT count(*) FROM comic_read") == 0)
    _ = try database.read { try $0.execute("DROP TRIGGER refuse") }
    read.unmark("x", of: syncComic(0).identity)
    store.save(read: read)
    store.flush()
    #expect(folder.store().load().read == read)
}

/// On Apple TV the system may clear Caches, database and all: the next save writes the whole shelf into a new file.
@Test @MainActor func aDeletedDatabaseIsWrittenWholeAgain() throws {
    let folder = ShelfFolder()
    let shelf = sampleShelf()
    try folder.plant(shelf)
    let store = folder.store()
    #expect(store.load() == shelf)
    store.flush()
    Database.remove(folder.database)
    var history = shelf.history
    history[0].page = 30
    store.save(history: history)
    store.flush()
    var expected = shelf
    expected.history = history
    #expect(folder.store().load() == expected)
}

/// What one save costs while reading, with a full shelf: the JSON files (build 82) against the rows. Off unless
/// `USERDATA_BENCH` is set (`TEST_RUNNER_USERDATA_BENCH=1` for a simulator run); prints its numbers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil)) @MainActor
func comicShelfSaveCost() throws {
    func cpu() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
    func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
    func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    let saves = 120
    for useDatabase in [false, true] {
        let folder = ShelfFolder()
        // A full Continue Reading (300 comics), 150 favorites, 60 chapters read in each comic.
        var shelf = MangaShelfState()
        shelf.history = (0..<MangaLibrary.historyLimit).map { syncProgress($0, chapter: 10, at: Date(timeIntervalSince1970: Double(1_800_000_000 - $0))) }
        shelf.favorites = (0..<150).map { MangaLibrary.Favorite(comic: syncComic($0)) }
        for index in 0..<MangaLibrary.historyLimit { for chapter in 0..<60 { shelf.read.mark("8f2d3c1e-4b5a-\(chapter)", of: syncComic(index).identity) } }
        try folder.plant(shelf)
        let memory = footprint(), loadStart = Date()
        let store = folder.store(database: useDatabase)
        var history = store.load().history
        let loading = Date().timeIntervalSince(loadStart)
        var read = shelf.read
        store.flush()
        let wal = URL(fileURLWithPath: folder.database.path + "-wal")
        let walBefore = size(wal), dbBefore = size(folder.database)
        var jsonBytes = 0, mainThread = 0.0
        let start = cpu(), clock = Date()
        for step in 1...saves {
            // MangaReaderView.save: the comic being read moves to the front with its new page; every 20th save a chapter ends.
            var progress = history.remove(at: step % 3 == 0 ? 0 : 1)
            progress.page = step
            progress.updated = Date(timeIntervalSince1970: Double(1_900_000_000 + step))
            history.insert(progress, at: 0)
            let call = Date()
            store.save(history: history)
            if step % 20 == 0 { read.mark("next-\(step)", of: progress.id); store.save(read: read) }
            mainThread += Date().timeIntervalSince(call)
            store.flush()
            if !useDatabase { jsonBytes += size(folder.file(.history)) + (step % 20 == 0 ? size(folder.file(.read)) : 0) }
        }
        let spent = cpu() - start, wall = Date().timeIntervalSince(clock)
        let reloadStart = Date()
        _ = folder.store(database: useDatabase).load()
        let reload = Date().timeIntervalSince(reloadStart)
        let written = useDatabase ? size(wal) - walBefore + max(0, size(folder.database) - dbBefore) : jsonBytes
        print("USERDATA_BENCH comics \(useDatabase ? "database" : "json"): \(written / saves) bytes/save, \(String(format: "%.3f", spent / Double(saves) * 1000)) ms CPU/save, \(String(format: "%.3f", mainThread / Double(saves) * 1000)) ms on the caller/save, \(String(format: "%.3f", wall / Double(saves) * 1000)) ms wall/save; history.json \(size(folder.file(.history))) B, read.json \(size(folder.file(.read))) B, db \(size(folder.database)) B; load \(String(format: "%.1f", loading * 1000)) ms (first, with the copy), next launch \(String(format: "%.1f", reload * 1000)) ms, footprint \(memory / 1024) KB -> \(footprint() / 1024) KB")
    }
}

@MainActor @Test func mangaExploreKeepsMixedPagesTogetherAndRejectsObsoleteWrites() {
    let cache = MangaGridKept(), id = "s|page"
    let old = UUID(), latest = UUID()
    let comic = MangaComic(id: "1", sourceKey: "s", title: "A")
    let shelf = MangaShelf(title: "Shelf", comics: [comic])
    cache.begin(id, request: old)
    cache.begin(id, request: latest)
    cache.keep(.init(comics: [comic], next: .page(2), finished: false, shelves: [shelf]), for: id, request: latest)
    cache.keep(.init(comics: [comic], shelves: []), for: id, request: old)
    #expect(cache.state(for: id)?.next == .page(2))
    #expect(cache.state(for: id)?.shelves.first?.title == "Shelf")
    let proxy = MangaComic(id: "http://127.0.0.1:42/py-proxy", sourceKey: "s", title: "B")
    cache.keep(.init(comics: [proxy], shelves: [shelf]), for: id, request: latest)
    #expect(cache.state(for: id) == nil)
    cache.keep(.init(comics: Array(repeating: comic, count: 2000), shelves: [shelf]), for: id, request: latest)
    #expect(cache.state(for: id) == nil)
    cache.invalidate("s")
    #expect(cache.generation("s") == 1)
    cache.keep(.init(shelves: [shelf]), for: id, request: latest)
    #expect(cache.state(for: id) == nil)
    cache.begin(id, request: latest)
    cache.invalidate()
    #expect(!cache.current(id, request: latest))
}

@Test func mangaListIDsKeepBothSidesOfTheSeparator() {
    let a = MangaComic(id: "c", sourceKey: "a@b", title: "One")
    let b = MangaComic(id: "b@c", sourceKey: "a", title: "Two")
    #expect(a.identity == b.identity)
    #expect(Set([a, b, a].map(\.listID)).count == 2)
}

/// Searching Favorites, Continue Reading and Bookmarks (#4720) keeps a comic when every word typed
/// is in its title, subtitle or a tag, whatever the case or width; an empty search keeps all.
@Test func mangaComicSearchMatchesTitleSubtitleAndTags() {
    let comic = MangaComic(id: "1", sourceKey: "s", title: "One Piece", subtitle: "Eiichiro Oda", tags: ["Shonen", "Pirates"])
    #expect(comic.matches(""))
    #expect(comic.matches("one"))
    #expect(comic.matches("PIECE oda"))
    #expect(comic.matches("shonen"))
    #expect(!comic.matches("one naruto"))
    #expect(!comic.matches("bleach"))
}

/// Searching the shelf across Simplified and Traditional Chinese: a title kept as the source
/// spelled it is found by the other script, in the title, the author and a tag alike, while a
/// different title in either script still stays out.
@Test func mangaComicSearchMatchesAcrossChineseScripts() {
    let traditional = MangaComic(id: "1", sourceKey: "s", title: "鬼滅之刃", subtitle: "吾峠呼世晴", tags: ["熱血"])
    #expect(traditional.matches("鬼灭之刃"))
    #expect(traditional.matches("鬼滅"))
    #expect(traditional.matches("热血"))
    #expect(!traditional.matches("进击的巨人"))
    let simplified = MangaComic(id: "2", sourceKey: "s", title: "进击的巨人")
    #expect(simplified.matches("進擊的巨人"))
    #expect(!simplified.matches("鬼滅之刃"))
}

/// Search Comics offers Search Books' Title/Author and Fuzzy/Exact choices (#10039), filtering each
/// source's answers with the shared matcher: a comic's subtitle stands as its author. Fuzzy by title
/// keeps whatever a source answered; the other three keep only what matches the chosen field.
@Test func mangaSearchFiltersAnswersLikeBookSearch() {
    let comics = [
        MangaComic(id: "1", sourceKey: "s", title: "One Piece", subtitle: "Eiichiro Oda"),
        MangaComic(id: "2", sourceKey: "s", title: "Oda Nobunaga", subtitle: "Someone Else"),
        MangaComic(id: "3", sourceKey: "s", title: "Bleach", subtitle: "Tite Kubo"),
    ]
    func kept(_ dimension: CatalogSearchDimension, _ mode: CatalogSearchMode, _ keyword: String) -> [String] {
        let matcher = CatalogSearchMatcher(keyword: keyword, dimension: dimension, mode: mode)
        return comics.filter { matcher.matches(name: $0.title, author: $0.subtitle) }.map(\.id)
    }
    #expect(kept(.title, .fuzzy, "oda") == ["1", "2", "3"])
    #expect(kept(.author, .fuzzy, "oda") == ["1"])
    #expect(kept(.title, .exact, "oda") == ["2"])
    #expect(kept(.author, .exact, "ODA") == ["1"])
    #expect(kept(.author, .exact, "one piece").isEmpty)
}

/// Favorites sort (#4720): updates keeps the order passed in, title and recently-added reorder.
@Test func mangaFavoritesSortByTitleAndAdded() {
    func favorite(_ title: String, daysAgo: Double) -> MangaLibrary.Favorite {
        MangaLibrary.Favorite(comic: MangaComic(id: title, sourceKey: "s", title: title),
                              added: Date(timeIntervalSinceNow: -daysAgo * 86_400))
    }
    let favorites = [favorite("Bleach", daysAgo: 1), favorite("Akira", daysAgo: 9), favorite("Naruto", daysAgo: 5)]
    #expect(MangaLibrary.sorted(favorites, by: .updates).map(\.comic.title) == ["Bleach", "Akira", "Naruto"])
    #expect(MangaLibrary.sorted(favorites, by: .title).map(\.comic.title) == ["Akira", "Bleach", "Naruto"])
    #expect(MangaLibrary.sorted(favorites, by: .added).map(\.comic.title) == ["Bleach", "Naruto", "Akira"])
}

/// Favorites by last read (#6857): the comic read most recently first, as the novel bookshelf's
/// Recently Read; one never read sorts after them, newest added first among the unread.
@Test func mangaFavoritesSortByRecentlyRead() {
    func favorite(_ title: String, daysAgo: Double) -> MangaLibrary.Favorite {
        MangaLibrary.Favorite(comic: MangaComic(id: title, sourceKey: "s", title: title),
                              added: Date(timeIntervalSinceNow: -daysAgo * 86_400))
    }
    let favorites = [favorite("Bleach", daysAgo: 1), favorite("Akira", daysAgo: 9), favorite("Naruto", daysAgo: 5)]
    let lastRead = ["Akira": Date(timeIntervalSinceNow: -3_600), "Naruto": Date(timeIntervalSinceNow: -86_400)]
    // Identity is source + id; build the map the page builds, from progress identities.
    let byIdentity = Dictionary(uniqueKeysWithValues: favorites.compactMap { favorite in
        lastRead[favorite.comic.title].map { (favorite.id, $0) }
    })
    #expect(MangaLibrary.sorted(favorites, by: .recentlyRead, lastRead: byIdentity).map(\.comic.title)
            == ["Akira", "Naruto", "Bleach"])
    #expect(MangaLibrary.sorted(favorites, by: .recentlyRead).map(\.comic.title)
            == ["Bleach", "Naruto", "Akira"])
}

/// The cover's chapters-left badge (#10023) counts the chapters after the one being read, and shows
/// nothing for the last chapter or a list whose groups aren't known. Another group's chapters don't count.
@Test func mangaProgressCountsChaptersLeftAfterTheOneBeingRead() throws {
    func progress(index: Int, ends: [Int]) -> MangaLibrary.Progress {
        MangaLibrary.Progress(comic: MangaComic(id: "1", sourceKey: "s", title: "One Piece"), chapterID: "c\(index)",
                              chapterTitle: "Chapter \(index + 1)", chapterIndex: index, chapterCount: ends.last ?? 0, page: 0, pageCount: 20,
                              chaptersLeft: MangaLibrary.Progress.chaptersLeft(after: index, groupEnds: ends))
    }
    #expect(progress(index: 99, ends: [200]).remainingChapters == 100)
    #expect(progress(index: 199, ends: [200]).remainingChapters == 0)
    #expect(progress(index: 200, ends: [200]).remainingChapters == 0)
    #expect(progress(index: 0, ends: []).remainingChapters == 0)
    #expect(progress(index: -1, ends: [200]).remainingChapters == 0)
    // 200 chapters, then the same comic in 20 volumes.
    #expect(progress(index: 199, ends: [200, 220]).remainingChapters == 0)
    #expect(progress(index: 200, ends: [200, 220]).remainingChapters == 19)
    let chapters = (0..<3).map { MangaChapter(id: "\($0)", title: "\($0)") }
    let details = MangaDetails(comic: MangaComic(id: "1", sourceKey: "s", title: "One Piece"),
                               groups: [MangaChapterGroup(title: "a", chapters: chapters), MangaChapterGroup(title: "b", chapters: Array(chapters.prefix(2)))])
    #expect(details.groupEnds == [3, 5])
    // Progress an earlier version saved has no count, and still reads.
    var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(progress(index: 1, ends: [9]))) as? [String: Any])
    saved["chaptersLeft"] = nil
    #expect(try JSONDecoder().decode(MangaLibrary.Progress.self, from: JSONSerialization.data(withJSONObject: saved)).remainingChapters == 0)
}

/// Taking comics off the shelf in a batch (#10742): the favorite, the history entry, the bookmarks,
/// the read marks and the new-chapter counts of a chosen comic go together, and nothing else moves.
@Test func removingComicsFromTheShelfTakesTheirFavoriteHistoryBookmarksAndMarks() {
    var shelf = sampleShelf()
    let gone = [syncComic(0).identity, syncComic(1).identity]
    let changed = shelf.remove(Set(gone))
    #expect(changed.favorites && changed.history && changed.bookmarks)
    #expect(!shelf.favorites.contains { gone.contains($0.id) })
    #expect(!shelf.history.contains { gone.contains($0.id) })
    #expect(shelf.bookmarks.map(\.comic.identity) == [syncComic(2).identity])
    #expect(!shelf.read.isRead("chapter-0", of: gone[0]))
    #expect(!shelf.read.isRead("chapter-0", of: gone[1]))
    #expect(shelf.read.isRead("chapter-0", of: syncComic(2).identity))
    #expect(shelf.updates.latest[gone[0]] == nil && shelf.updates.seen[gone[0]] == nil)
    #expect(shelf.updates.latest[syncComic(2).identity] != nil)
    // The rest of the shelf stands where it was, and removing nothing changes nothing.
    #expect(shelf.history.count == 10 && shelf.favorites.count == 5)
    let standing = shelf
    #expect(shelf.remove([]).favorites == false)
    #expect(shelf.remove(["no-such-comic"]).history == false)
    #expect(shelf == standing)
}

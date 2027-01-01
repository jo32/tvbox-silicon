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

/// The shelf key escapes the source, so ("a@b", "c") and ("a", "b@c") no longer share "a@b@c"
/// and take each other's place on the shelf; a source without `%` or `@` keeps its old key.
@Test func comicIdentitySeparatesSourceAndID() {
    #expect(MangaComic(id: "c", sourceKey: "a@b", title: "").identity == "a%40b@c")
    #expect(MangaComic(id: "b@c", sourceKey: "a", title: "").identity == "a@b@c")
    #expect(MangaComic(id: "c", sourceKey: "a%40b", title: "").identity == "a%2540b@c")
    #expect(MangaComic(id: "b@c", sourceKey: "copy_manga", title: "").identity == "copy_manga@b@c")
    #expect(MangaComic.identity(source: "a@b", id: "c") == MangaComic(id: "c", sourceKey: "a@b", title: "").identity)
    let pairs = [("a@b", "c"), ("a", "b@c"), ("a%40b", "c"), ("a", "%40b@c"), ("", "@"), ("@", ""), ("%", "%"), ("%25", "")]
    #expect(Set(pairs.map { MangaComic.identity(source: $0.0, id: $0.1) }).count == pairs.count)
}

/// Read marks and update counts saved under the pre-escaping key move to the comic's current key
/// on load; the favorite and history entry save the comic itself and follow on their own.
@Test @MainActor func shelfMarksSavedUnderTheOldKeyMoveToTheCurrentKey() throws {
    let folder = ShelfFolder()
    let comic = MangaComic(id: "c", sourceKey: "a@b", title: "A")
    var shelf = MangaShelfState(favorites: [MangaLibrary.Favorite(comic: comic)],
                                history: [MangaLibrary.Progress(comic: comic, chapterID: "ch1", chapterTitle: "", chapterIndex: 0,
                                                                chapterCount: 3, page: 0, pageCount: 1)])
    shelf.read.mark("ch1", of: comic.legacyIdentity)
    shelf.updates.found(10, for: comic.legacyIdentity)
    shelf.updates.saw(12, of: comic.legacyIdentity)
    try folder.plant(shelf)

    let loaded = folder.store().load()
    #expect(loaded.read.isRead("ch1", of: comic.identity))
    #expect(loaded.read.read[comic.legacyIdentity] == nil)
    #expect(loaded.updates.latest[comic.identity] == 12 && loaded.updates.seen[comic.identity] == 12)
    #expect(loaded.updates.latest[comic.legacyIdentity] == nil)
    #expect(loaded.favorites.map(\.id) == [comic.identity] && loaded.history.map(\.id) == [comic.identity])
}

/// With both colliding comics on the shelf, what was saved under the shared old key is the current
/// key of one of them and stays theirs; the other starts fresh instead of taking it over.
@Test func shelfMarksUnderASharedOldKeyStayWithTheComicWhoseKeyItIs() {
    let escaped = MangaComic(id: "c", sourceKey: "a@b", title: "A")
    let plain = MangaComic(id: "b@c", sourceKey: "a", title: "B")
    var shelf = MangaShelfState(favorites: [MangaLibrary.Favorite(comic: escaped), MangaLibrary.Favorite(comic: plain)])
    shelf.read.mark("ch1", of: "a@b@c")
    shelf.migrateLegacyIdentities()
    #expect(shelf.read.isRead("ch1", of: plain.identity))
    #expect(!shelf.read.isRead("ch1", of: escaped.identity))
    #expect(Set(shelf.favorites.map(\.id)).count == 2)
}

/// A favorite row saved under the old key: removing the favorite must not leave the old row
/// behind to bring it back at the next launch.
@Test @MainActor func removingAFavoriteSavedUnderTheOldKeyDoesNotBringItBack() throws {
    let folder = ShelfFolder()
    let comic = MangaComic(id: "c", sourceKey: "a@b", title: "A")
    let shelf = MangaShelfState(favorites: [MangaLibrary.Favorite(comic: comic)])
    try folder.plant(shelf)
    let store = folder.store()
    #expect(store.load().favorites.map(\.id) == [comic.identity])
    store.flush()
    // As an older build's row: the same item under the pre-escaping key.
    let database = try #require(UserDatabase.open(folder.database))
    _ = try database.read { try $0.execute("UPDATE items SET id = ? WHERE list = 'mangaFavorites'", [.text(comic.legacyIdentity)]) }

    let next = folder.store()
    #expect(next.load().favorites.map(\.id) == [comic.identity])
    next.save(favorites: [])
    next.flush()
    #expect(folder.store().load().favorites.isEmpty)
}

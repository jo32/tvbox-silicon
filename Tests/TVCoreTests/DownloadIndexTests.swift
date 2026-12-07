import Foundation
import Testing
@testable import TVCore

/// The download libraries' lists as rows of `Index.sqlite` instead of whole JSON files.
private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "download-index-\(UUID().uuidString)", directoryHint: .isDirectory)
}

private func episode(_ number: Int, root: URL, status: DownloadItem.Status = .completed) throws -> DownloadItem {
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "\(number)", name: "第 \(number) 集", address: "https://example.com/\(number).mp4", flag: "line")
    let id = "e\(number)"
    if status == .completed {
        try FileManager.default.createDirectory(at: root.appending(path: id), withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: root.appending(path: id).appending(path: "media.mp4"))
    }
    return DownloadItem(id: id, title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                        source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(timeIntervalSince1970: Double(number)),
                        status: status, media: status == .completed ? "media.mp4" : nil)
}

/// The rows on disk for `list`, in order, after the writes queued so far.
private func rows<Item: Decodable>(_ root: URL, _ list: String, as type: Item.Type) throws -> [Item] {
    let database = try #require(DownloadIndex.open(root: root))
    return try database.read { db in
        try db.query("SELECT item FROM items WHERE list = ? ORDER BY ord", [.text(list)]) { try JSONDecoder().decode(Item.self, from: $0.data(0) ?? Data()) }
    }
}

@MainActor @Test func episodeDownloadsMoveFromTheirJSONFileOnceAndTheFileIsLeftAsItWas() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let items = try (1...3).map { try episode($0, root: root) }
    let data = try JSONEncoder().encode(items)
    try data.write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.items.map(\.id) == ["e1", "e2", "e3"])
    #expect(try rows(root, "downloads", as: DownloadItem.self) == items)
    #expect(try Data(contentsOf: root.appending(path: "downloads.json")) == data)

    // Changes are rows; the JSON file an older build reads stays as it was.
    library.remove(["e2"])
    #expect(try rows(root, "downloads", as: DownloadItem.self).map(\.id) == ["e1", "e3"])
    #expect(try Data(contentsOf: root.appending(path: "downloads.json")) == data)
    // Not copied again on the next launch, even if an older build wrote the file in between.
    try JSONEncoder().encode([try episode(9, root: root)]).write(to: root.appending(path: "downloads.json"))
    #expect(DownloadLibrary(root: root, defaults: defaults).items.map(\.id) == ["e1", "e3"])
}

@MainActor @Test func aSaveWritesOnlyTheItemsThatChangedAndKeepsTheOrder() throws {
    let list = DownloadIndex.List<DownloadItem>("downloads", id: \.id)
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    var items = try (1...6).map { try episode($0, root: root, status: .queued) }
    let database = try #require(DownloadIndex.open(root: root))
    _ = try database.write { try list.load($0, importing: root.appending(path: "none.json")) }
    var changes = list.changes(items)
    #expect(changes.upserts.count == 6 && changes.deletes.isEmpty)
    DownloadIndex.write([changes], to: database)
    // Nothing changed: nothing to write.
    #expect(list.changes(items).isEmpty)
    // Progress on one download: one row.
    items[3].received = 1000
    changes = list.changes(items)
    #expect(changes.upserts.map(\.id) == ["e4"] && changes.deletes.isEmpty)
    DownloadIndex.write([changes], to: database)
    // One removed: one delete, and the ones after it keep their rows.
    items.remove(at: 1)
    changes = list.changes(items)
    #expect(changes.upserts.isEmpty && changes.deletes == ["e2"])
    DownloadIndex.write([changes], to: database)
    // Moved to the front (Download Next): only it is written, with a place before the first; the order reads back.
    items.insert(items.remove(at: 2), at: 0)
    changes = list.changes(items)
    #expect(changes.upserts.map(\.id) == ["e4"] && changes.deletes.isEmpty)
    DownloadIndex.write([changes], to: database)
    // Added at the end: one row.
    items.append(try episode(7, root: root, status: .queued))
    changes = list.changes(items)
    #expect(changes.upserts.map(\.id) == ["e7"])
    DownloadIndex.write([changes], to: database)
    #expect(try rows(root, "downloads", as: DownloadItem.self) == items)

    // A save that failed makes the next one write the whole list.
    items[0].received = 5
    changes = list.changes(items)
    changes.failed()
    changes = list.changes(items)
    #expect(changes.whole && changes.upserts.count == items.count)
    DownloadIndex.write([changes], to: database)
    #expect(try rows(root, "downloads", as: DownloadItem.self) == items)
    // And a fresh read gives the same list.
    let reread = DownloadIndex.List<DownloadItem>("downloads", id: \.id)
    #expect(try database.write { try reread.load($0, importing: root.appending(path: "none.json")) } == items)
}

@MainActor @Test func aDamagedIndexLeavesTheLibraryOnItsJSONFile() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let items = try (1...2).map { try episode($0, root: root) }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    try Data(repeating: 9, count: 8192).write(to: DownloadIndex.url(root: root))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.items.map(\.id) == ["e1", "e2"])
    library.remove(["e1"])
    let saved = try JSONDecoder().decode([DownloadItem].self, from: Data(contentsOf: root.appending(path: "downloads.json")))
    #expect(saved.map(\.id) == ["e2"])
    // The damaged file is not deleted.
    #expect(try Data(contentsOf: DownloadIndex.url(root: root)) == Data(repeating: 9, count: 8192))
}

@MainActor @Test func aDeletedFolderGetsANewIndexHoldingWhatTheLibraryHas() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let items = try (1...3).map { try episode($0, root: root, status: .paused) }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.items.count == 3)
    try FileManager.default.removeItem(at: root)
    library.remove(["e1"])
    #expect(FileManager.default.fileExists(atPath: DownloadIndex.url(root: root).path))
    #expect(try rows(root, "downloads", as: DownloadItem.self).map(\.id) == ["e2", "e3"])
}

@Test func listsSavedTogetherAreOneTransaction() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try #require(DownloadIndex.open(root: root))
    let chapters = ComicDownloadPaths.chapterRows(), comics = DownloadIndex.List<ComicDownload>("comics", id: \.id)
    _ = try database.write { db in (try chapters.load(db, importing: root.appending(path: "a.json")), try comics.load(db, importing: root.appending(path: "b.json"))) }
    let first = [ComicDownload(comic: "c", chapter: "1", title: "One", index: 0)]
    // The second list's write fails (a trigger refuses one of its rows): neither list is kept.
    var broken = comics.changes(first)
    broken.upserts = [(id: "x", ord: 0, item: Data())] + broken.upserts
    _ = try database.read { try $0.execute("CREATE TRIGGER refuse BEFORE INSERT ON items WHEN NEW.id = 'x' BEGIN SELECT RAISE(ABORT, 'refused'); END") }
    DownloadIndex.write([chapters.changes(first), broken], to: database)
    #expect(try rows(root, "chapters", as: ComicDownload.self).isEmpty)
    #expect(try rows(root, "comics", as: ComicDownload.self).isEmpty)
    // Both marked: the next save writes both whole.
    let again = [chapters.changes(first), comics.changes(first)]
    #expect(again[0].whole && again[1].whole)
    DownloadIndex.write(again, to: database)
    #expect(try rows(root, "chapters", as: ComicDownload.self) == first)
    #expect(try rows(root, "comics", as: ComicDownload.self) == first)
}

@MainActor @Test func comicChaptersMoveInOnceAndTheReaderSeesThem() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var chapter = ComicDownload(comic: "src@1", chapter: "c1", title: "Chapter 1", index: 0)
    chapter.pages = ["https://example.com/1.jpg", "https://example.com/2.jpg"]
    chapter.status = .completed
    let data = try JSONEncoder().encode([chapter])
    try data.write(to: ComicDownloadPaths.chapters(root))
    // The reader's lookups read the index before the library opens.
    let index = ComicDownloadIndex(root: root)
    #expect(index.pages(comic: "src@1", chapter: "c1") == chapter.pages)
    #expect(try rows(root, "chapters", as: ComicDownload.self) == [chapter])
    #expect(try Data(contentsOf: ComicDownloadPaths.chapters(root)) == data)
    // No index folder is made for a library with nothing cached.
    let empty = temporaryRoot()
    #expect(ComicDownloadIndex(root: empty).pages(comic: "x", chapter: nil) == nil)
    #expect(!FileManager.default.fileExists(atPath: empty.path))
}

/// What one progress save costs with 200 downloads, one of them running: the JSON file (build 82) against the rows.
/// Off unless `USERDATA_BENCH` is set; prints its numbers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil)) @MainActor
func downloadIndexSaveCost() throws {
    func cpu() -> Double {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
    func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0 }
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var items = try (1...200).map { try episode($0, root: root, status: .queued) }
    let saves = 120
    // Before: the whole list, encoded and written atomically each time.
    var start = cpu(), bytes = 0
    let file = root.appending(path: "downloads.json")
    for step in 1...saves {
        items[7].received = Int64(step * 1000)
        let data = try JSONEncoder().encode(items)
        try data.write(to: file, options: .atomic)
        bytes += data.count
    }
    print("USERDATA_BENCH downloads json: \(bytes / saves) bytes/save, \(String(format: "%.3f", (cpu() - start) / Double(saves) * 1000)) ms CPU/save")
    // After: the changed row.
    let database = try #require(DownloadIndex.open(root: root))
    let list = DownloadIndex.List<DownloadItem>("downloads", id: \.id)
    _ = try database.write { try list.load($0, importing: root.appending(path: "none.json")) }
    DownloadIndex.write([list.changes(items)], to: database)
    _ = try database.read { _ in }
    let wal = URL(fileURLWithPath: DownloadIndex.url(root: root).path + "-wal")
    let walBefore = size(wal), dbBefore = size(DownloadIndex.url(root: root))
    start = cpu()
    for step in 1...saves {
        items[7].received = Int64(step * 1000 + 1)
        DownloadIndex.write([list.changes(items)], to: database)
    }
    _ = try database.read { _ in }
    let written = size(wal) - walBefore + max(0, size(DownloadIndex.url(root: root)) - dbBefore)
    print("USERDATA_BENCH downloads rows: \(written / saves) bytes/save, \(String(format: "%.3f", (cpu() - start) / Double(saves) * 1000)) ms CPU/save")
}

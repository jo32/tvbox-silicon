import Foundation
import Testing
@testable import TVCore

/// The comic reader's cache index (`MangaImageIndex`) and source health (`SourceHealth`), rows of `LookupDatabase`.
private final class CacheFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "cacheindex-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() { try? FileManager.default.createDirectory(at: images, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var images: URL { url.appending(path: "MangaImages", directoryHint: .isDirectory) }
    var database: URL { url.appending(path: "Lookups.sqlite") }
    func open() -> Database? { LookupDatabase.open(url: database) }

    /// A cache file as `MangaImages` writes one, last modified at `date`.
    func write(_ name: String, bytes: Int, at date: Date) throws {
        let file = images.appending(path: name)
        try Data(repeating: 1, count: bytes).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }
    func names() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []) }
}

private func rows(_ database: Database) throws -> [String: Int] {
    Dictionary(try database.read { db in try db.query("SELECT name, bytes FROM manga_images") { ($0.string(0) ?? "", $0.int(1)) } },
               uniquingKeysWith: { first, _ in first })
}

@Test func comicPagesReadAgainOutliveThoseReadOnce() throws {
    let folder = CacheFolder()
    let database = try #require(folder.open())
    let index = MangaImageIndex(folder: folder.images, database: database, limit: 400)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for (offset, name) in ["a", "b", "c", "d"].enumerated() {
        try folder.write(name, bytes: 100, at: start.addingTimeInterval(Double(offset)))
        index.stored(name, bytes: 100, now: start.addingTimeInterval(Double(offset)))
    }
    // The first page is read again: by date written it would go first, by last use it stays.
    index.used("a", bytes: 100, now: start.addingTimeInterval(120))
    index.trim(now: start.addingTimeInterval(130))
    #expect(folder.names() == ["a", "b", "c", "d"])
    try folder.write("e", bytes: 100, at: start.addingTimeInterval(140))
    index.stored("e", bytes: 100, now: start.addingTimeInterval(140))
    index.trim(now: start.addingTimeInterval(150))
    // 500 > 400: down to 80% (320), least recently used first.
    #expect(folder.names() == ["a", "d", "e"])
    #expect(try rows(database).keys.sorted() == ["a", "d", "e"])
}

@Test func filesTheIndexDoesNotKnowAreSweptAndGoneFilesLeaveIt() throws {
    let folder = CacheFolder()
    let database = try #require(folder.open())
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    // Written by build 82: no rows.
    for name in ["old1", "old2", "old3"] { try folder.write(name, bytes: 100, at: old) }
    let index = MangaImageIndex(folder: folder.images, database: database, limit: 250)
    // A row whose file went (the system cleared some of Caches).
    index.stored("gone", bytes: 100, now: old)
    try folder.write("new", bytes: 100, at: Date())
    index.stored("new", bytes: 100)
    index.trim()
    // Swept: 400 bytes of files, so the oldest two (written before the index) went, and the row without a file too.
    #expect(folder.names().count == 2 && folder.names().contains("new"))
    #expect(try rows(database).count == 2 && rows(database)["gone"] == nil)
    // Not swept again within the week: a file the index doesn't know stays out of the totals until it is read.
    try folder.write("stray", bytes: 100, at: old)
    index.trim()
    #expect(folder.names().contains("stray"))
    #expect(try rows(database)["stray"] == nil)
    index.used("stray", bytes: 100)
    database.reclaim()
    #expect(try rows(database)["stray"] == 100)
    // A week later it is swept again.
    index.trim(now: Date().addingTimeInterval(8 * 86400))
    #expect(try rows(database).count == folder.names().count)
}

// MARK: Source health

private let healthOrigin = URL(string: "https://one.example/a.json")!
private func healthSite(_ key: String) -> Site {
    Site(key: key, name: key.uppercased(), type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}
private struct HealthFailure: Error {}

@MainActor @Test func sourceHealthIsKeptAsRowsAndReadBack() throws {
    let folder = CacheFolder()
    let now = Date()
    let health = SourceHealth(file: folder.database)
    health.record(healthSite("a"), origin: healthOrigin, seconds: 1, error: HealthFailure(), now: now)
    health.record(healthSite("a"), origin: healthOrigin, seconds: 1, error: HealthFailure(), now: now)
    // Slow answers, on average: unstable.
    for _ in 0..<3 { health.record(healthSite("b"), origin: healthOrigin, seconds: 30, error: nil, now: now) }
    health.record(healthSite("c"), origin: healthOrigin, seconds: 1, error: nil, now: now)
    // A record nobody updated for over a week is dropped.
    health.record(healthSite("old"), origin: healthOrigin, seconds: 1, error: nil, now: now.addingTimeInterval(-8 * 86400))
    health.save(now: now)
    health.flush()

    let reopened = SourceHealth(file: folder.database)
    #expect(reopened.paused(healthSite("a"), origin: healthOrigin, now: now))
    #expect(reopened.pausedUntil(healthSite("a"), origin: healthOrigin, now: now) == health.pausedUntil(healthSite("a"), origin: healthOrigin, now: now))
    #expect(reopened.failedRepeatedly(healthSite("a"), origin: healthOrigin))
    #expect(reopened.status(healthSite("b"), origin: healthOrigin, now: now) == .unstable)
    #expect(reopened.status(healthSite("c"), origin: healthOrigin, now: now) == .healthy)
    #expect(reopened.records.count == 3)
    #expect(reopened.records == health.records.filter { $0.key != SourceHealth.key(healthSite("old"), origin: healthOrigin) })

    // A subscription's new address: its records move, rows too.
    let moved = URL(string: "https://two.example/a.json")!
    reopened.moveOrigin(from: healthOrigin, to: moved)
    reopened.save(now: now)
    reopened.flush()
    let third = SourceHealth(file: folder.database)
    #expect(third.paused(healthSite("a"), origin: moved, now: now))
    #expect(third.status(healthSite("a"), origin: healthOrigin, now: now) == .unknown)
    #expect(third.records.count == 3)
}

// MARK: Measurements

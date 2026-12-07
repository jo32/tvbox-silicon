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

@Test func clearingTheComicCacheRemovesItsFilesAndRows() throws {
    let folder = CacheFolder()
    let database = try #require(folder.open())
    let index = MangaImageIndex(folder: folder.images, database: database, limit: 1000)
    try folder.write("a", bytes: 10, at: Date())
    index.stored("a", bytes: 10)
    index.clear()
    #expect(!FileManager.default.fileExists(atPath: folder.images.path))
    #expect(try rows(database).isEmpty)
}

@Test func withoutADatabaseTheComicCacheTrimsByListing() throws {
    let folder = CacheFolder()
    let index = MangaImageIndex(folder: folder.images, database: nil, limit: 250)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for (offset, name) in ["a", "b", "c"].enumerated() { try folder.write(name, bytes: 100, at: start.addingTimeInterval(Double(offset))) }
    index.used("a", bytes: 100)
    index.trim()
    #expect(folder.names() == ["b", "c"])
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

@MainActor @Test func aSourceHealthSaveWritesOnlyTheRecordsThatChanged() throws {
    let folder = CacheFolder()
    let database = try #require(folder.open())
    let health = SourceHealth(database: database)
    let now = Date()
    for index in 0..<500 { health.record(healthSite("s\(index)"), origin: healthOrigin, seconds: 2, error: nil, now: now) }
    health.save(now: now)
    health.flush()
    _ = try database.read { try $0.execute("UPDATE source_health SET failures = 7") }
    // One source checked again (Check Sources): only its row is written.
    health.record(healthSite("s3"), origin: healthOrigin, seconds: 2, error: HealthFailure(), now: now)
    health.save(now: now)
    health.flush()
    let failures = try database.read { db in try db.query("SELECT failures, count(*) FROM source_health GROUP BY failures") { ($0.int(0), $0.int(1)) } }
    #expect(Dictionary(failures, uniquingKeysWith: +) == [7: 499, 1: 1])
    // Nothing changed, nothing written.
    health.save(now: now)
    #expect(SourceHealth(file: nil).records.isEmpty)
}

// MARK: Measurements

private func cpuSeconds() -> Double {
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
private func footprint() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}
private func fileSize(_ path: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0 }

/// What a trim costs with a full reading cache: build 82's listing against the index. Off unless `USERDATA_BENCH`
/// is set (`TEST_RUNNER_USERDATA_BENCH=1` for a simulator run); prints its numbers.
@Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil))
func comicCacheTrimCost() throws {
    // About 1 GB of 200 KB pages is ~5,000 files; their sizes don't change what a listing costs, so they are small here.
    let files = 5_000, bytes = 2_000, start = Date(timeIntervalSince1970: 1_800_000_000)
    let folder = CacheFolder()
    let database = try #require(folder.open())
    for number in 0..<files { try folder.write("page-\(number)", bytes: bytes, at: start.addingTimeInterval(Double(number))) }
    let index = MangaImageIndex(folder: folder.images, database: database, limit: Int64(files * bytes) * 2)
    // The first trim after the update sweeps the folder in.
    var clock = Date(), cpu = cpuSeconds()
    index.trim(now: start)
    print("USERDATA_BENCH comic cache first trim (sweep, \(files) files): \(String(format: "%.1f", Date().timeIntervalSince(clock) * 1000)) ms wall, \(String(format: "%.1f", (cpuSeconds() - cpu) * 1000)) ms CPU")
    // The usual trim, every 80 pages written, with the cache under its limit.
    let runs: [(String, () -> Void)] = [("listing (build 82)", { MangaImageIndex.trimByListing(folder.images, limit: index.limit) }),
                                        ("index", { index.trim(now: start.addingTimeInterval(60)) })]
    for (name, run) in runs {
        let memory = footprint()
        clock = Date(); cpu = cpuSeconds()
        for _ in 0..<10 { run() }
        print("USERDATA_BENCH comic cache trim under the limit, \(name): \(String(format: "%.2f", Date().timeIntervalSince(clock) * 100)) ms wall, \(String(format: "%.2f", (cpuSeconds() - cpu) * 100)) ms CPU per trim, footprint \(memory / 1024) -> \(footprint() / 1024) KB")
    }
    // Over the limit: down to 80%.
    for name in ["listing (build 82)", "index"] {
        let copy = CacheFolder()
        let copyDatabase = try #require(copy.open())
        for number in 0..<files { try copy.write("page-\(number)", bytes: bytes, at: start.addingTimeInterval(Double(number))) }
        let small = MangaImageIndex(folder: copy.images, database: copyDatabase, limit: Int64(files * bytes) * 9 / 10)
        if name == "index" { small.sweep(copyDatabase, now: start) }
        clock = Date(); cpu = cpuSeconds()
        if name == "index" { small.trim(now: start) } else { MangaImageIndex.trimByListing(copy.images, limit: small.limit) }
        print("USERDATA_BENCH comic cache trim over the limit, \(name): \(String(format: "%.1f", Date().timeIntervalSince(clock) * 1000)) ms wall, \(String(format: "%.1f", (cpuSeconds() - cpu) * 1000)) ms CPU, \(copy.names().count) files left")
    }
}

/// What saving source health costs after a search of 1,700 sources, and after checking one source: the whole JSON
/// file (build 82) against the rows.
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["USERDATA_BENCH"] != nil))
func sourceHealthSaveCost() throws {
    let sources = 1_700, now = Date()
    let folder = CacheFolder()
    let database = try #require(folder.open())
    let health = SourceHealth(database: database)
    let sites = (0..<sources).map { healthSite("source-\($0)-\(UUID().uuidString.prefix(8))") }
    func search(_ step: Int) {
        for (number, site) in sites.enumerated() {
            health.record(site, origin: healthOrigin, seconds: Double(number % 9 + step), error: number % 11 == 0 ? HealthFailure() : nil, now: now)
        }
    }
    search(0)
    health.save(now: now)
    health.flush()
    // Build 82's save, on the main actor: the whole dictionary encoded and written.
    let json = folder.url.appending(path: "source-health.json")
    func legacySave() {
        let cutoff = Date().addingTimeInterval(-SourceHealth.expiry)
        let kept = health.records.filter { _, record in [record.lastSuccess, record.lastFailure, record.cooldownUntil].contains { ($0 ?? .distantPast) > cutoff } }
        guard let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: json, options: .atomic)
    }
    let wal = database.url.path + "-wal"
    for (name, oneSource) in [("search of \(sources) sources", false), ("one source checked", true)] {
        if oneSource { health.record(sites[5], origin: healthOrigin, seconds: 3, error: nil, now: now) } else { search(1) }
        var clock = Date(), cpu = cpuSeconds()
        legacySave()
        let jsonMain = Date().timeIntervalSince(clock), jsonCPU = cpuSeconds() - cpu
        let walBefore = fileSize(wal), dbBefore = fileSize(database.url.path)
        clock = Date(); cpu = cpuSeconds()
        health.save(now: now)
        let main = Date().timeIntervalSince(clock)
        health.flush()
        let rowsCPU = cpuSeconds() - cpu
        let written = fileSize(wal) - walBefore + max(0, fileSize(database.url.path) - dbBefore)
        print("USERDATA_BENCH source health, \(name): JSON \(fileSize(json.path)) B, \(String(format: "%.2f", jsonMain * 1000)) ms on main, \(String(format: "%.2f", jsonCPU * 1000)) ms CPU; rows \(written) B (WAL), \(String(format: "%.2f", main * 1000)) ms on main, \(String(format: "%.2f", rowsCPU * 1000)) ms CPU")
    }
    var clock = Date()
    _ = try JSONDecoder().decode([String: SourceHealth.Record].self, from: Data(contentsOf: json))
    let jsonLoad = Date().timeIntervalSince(clock)
    clock = Date()
    let loaded = SourceHealth(database: database)
    print("USERDATA_BENCH source health launch read, \(loaded.records.count) records: JSON \(String(format: "%.2f", jsonLoad * 1000)) ms, rows \(String(format: "%.2f", Date().timeIntervalSince(clock) * 1000)) ms")
}

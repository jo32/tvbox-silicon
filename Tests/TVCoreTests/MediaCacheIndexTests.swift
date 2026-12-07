import Foundation
import Testing
@testable import TVCore

private func temporaryRoot() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

/// The index is a SQLite file beside the data: what one instance stores, a later one — the next launch — reads back.
@Test func theIndexOutlivesTheInstance() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    #expect(cache.store(Data("poster".utf8), for: "key", kind: .artwork, ttl: 3600, ticket: cache.ticket()))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: MediaCache.indexName).path))
    #expect(MediaCache(root: root).data(for: "key", kind: .artwork) == Data("poster".utf8))
    // Clearing takes the entries and their files away at once, and keeps the index usable.
    cache.clear()
    #expect(cache.summary().bytes == 0)
    #expect(cache.data(for: "key", kind: .artwork) == nil)
    #expect(cache.store(Data("again".utf8), for: "key", kind: .artwork, ttl: 3600, ticket: cache.ticket()))
    #expect(cache.data(for: "key", kind: .artwork) == Data("again".utf8))
}

/// A burst of stores from many threads: every entry lands, and the next launch reads the whole burst back.
@Test func aBurstOfStoresAllLand() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    let ticket = cache.ticket()
    await withTaskGroup(of: Bool.self) { group in
        for index in 0..<50 {
            group.addTask { cache.store(Data([UInt8(index % 251)]), for: "k\(index)", kind: .catalog, ttl: 600, ticket: ticket) }
        }
        for await _ in group {}
    }
    #expect(cache.summary().catalogs == 50)
    #expect(MediaCache(root: root).summary().catalogs == 50)
}

/// Until build 82 the index was `index.json`: it is not read but deleted, and the files it listed are swept.
@Test func theOldJSONIndexIsDroppedAndItsFilesSwept() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let old = String(repeating: "a", count: 64)
    try Data([1, 2, 3]).write(to: root.appending(path: old))
    try Data(#"{"\#(old)":{"kind":"artwork","scope":"","bytes":3,"expires":9999999999,"used":0}}"#.utf8).write(to: root.appending(path: "index.json"))
    let cache = MediaCache(root: root)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "index.json").path))
    // The sweep runs off the caller's thread at launch.
    var swept = false
    for _ in 0..<200 {
        if !FileManager.default.fileExists(atPath: root.appending(path: old).path) { swept = true; break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(swept)
    #expect(cache.summary().bytes == 0)
}

/// Past the budget the least recently used go first, whatever order they were stored in; a read renews an entry.
@Test func evictionGoesByLastUse() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 1000)
    let now = Date()
    for index in 0..<10 {
        #expect(cache.store(Data(repeating: 1, count: 100), for: "k\(index)", kind: .artwork, ttl: 3600, ticket: cache.ticket(),
                            now: now.addingTimeInterval(Double(index))))
    }
    // k0 is read again two minutes on: it is now the most recently used.
    #expect(cache.data(for: "k0", kind: .artwork, now: now.addingTimeInterval(120)) != nil)
    #expect(cache.store(Data(repeating: 2, count: 250), for: "big", kind: .artwork, ttl: 3600, ticket: cache.ticket(), now: now.addingTimeInterval(130)))
    #expect(cache.data(for: "k0", kind: .artwork, now: now.addingTimeInterval(131)) != nil)
    for gone in ["k1", "k2", "k3"] { #expect(cache.data(for: gone, kind: .artwork, now: now.addingTimeInterval(131)) == nil) }
    #expect(cache.data(for: "k4", kind: .artwork, now: now.addingTimeInterval(131)) != nil)
    #expect(cache.summary(now: now.addingTimeInterval(131)).bytes == 950)
}

/// Removing a scope (one show's danmaku and pages) deletes its entries and files, and refuses tickets taken before.
@Test func removingAScopeDeletesItsFilesAndRefusesOlderTickets() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    let before = cache.ticket()
    for index in 0..<5 { cache.store(Data([UInt8(index)]), for: "e\(index)", kind: .danmaku, scope: "show", ttl: 60, ticket: before) }
    cache.store(Data([9]), for: "other", kind: .danmaku, scope: "another", ttl: 60, ticket: before)
    cache.remove(kind: .danmaku, scope: "show")
    #expect(!cache.store(Data([1]), for: "late", kind: .danmaku, scope: "show", ttl: 60, ticket: before))
    #expect(cache.summary().danmaku == 1)
    let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter(MediaCache.isEntryName)
    #expect(files.count == 1)
}

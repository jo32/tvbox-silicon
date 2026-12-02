import Foundation
import Testing
@testable import TVCore

/// The index writes itself off the lock: what one instance stores, a later one — the next launch — reads
/// back, with no caller waiting on the write.
@Test func theIndexOutlivesTheInstanceWithoutBlockingReaders() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    #expect(cache.store(Data("poster".utf8), for: "key", kind: .artwork, ttl: 3600, ticket: cache.ticket()))
    // The write happens off the lock; the index file lands a moment later.
    var landed = false
    for _ in 0..<200 {
        if let data = try? Data(contentsOf: root.appending(path: "index.json")),
           data.contains("artwork".data(using: .utf8)!) { landed = true; break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(landed)
    #expect(MediaCache(root: root).data(for: "key", kind: .artwork) == Data("poster".utf8))
    // Clearing takes the entries away at once, whatever the pending write does.
    cache.clear()
    #expect(cache.summary().bytes == 0)
}

/// A burst of stores while an index write is under way: the write picks up what followed it, so the next
/// launch reads the whole burst back.
@Test func aWriteUnderWayPicksUpChangesThatFollowedIt() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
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
    var all = false
    for _ in 0..<200 {
        if MediaCache(root: root).summary().catalogs == 50 { all = true; break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(all)
}

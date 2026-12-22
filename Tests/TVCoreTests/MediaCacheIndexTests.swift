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

@Test func clearRemovesUnindexedFilesAndAbandonedWritesButKeepsTheIndex() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    let leftover = root.appending(path: "unindexed.tmp")
    let staged = root.appending(path: ".pending-" + UUID().uuidString)
    for url in [leftover, staged] { try Data([1]).write(to: url) }
    cache.clear()
    #expect(!FileManager.default.fileExists(atPath: leftover.path))
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: MediaCache.indexName).path))
    #expect(cache.store(Data([2]), for: "new", kind: .artwork, ttl: 60, ticket: cache.ticket()))
    #expect(cache.data(for: "new", kind: .artwork) == Data([2]))
}

@Test func legacyIndexKeepsItsPayloadUntilTheFirstSuccessfulRefresh() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: MediaCache.indexName)
    // Version 1 named the file after the digest of ["catalog", "", "legacy"].
    let legacyKey = "3f13b8f54b96f10e779bdb93932dbda735ce110b7d92330694a5794848076e7d"
    let file = root.appending(path: legacyKey)
    let now = Date()
    do {
        let fixture = try Database(url: url, disposable: false, migrations: [.init(1, sql: """
            CREATE TABLE entries(key TEXT PRIMARY KEY, kind TEXT NOT NULL, scope TEXT NOT NULL, bytes INTEGER NOT NULL,
                expires REAL NOT NULL, used REAL NOT NULL) WITHOUT ROWID;
            """)])
        try Data("old".utf8).write(to: file)
        try fixture.write { db in
            try db.execute("INSERT INTO entries VALUES (?, 'catalog', '', 3, ?, ?)",
                           [.text(legacyKey), .real(now.timeIntervalSince1970 + 600), .real(now.timeIntervalSince1970)])
        }
    }
    let cache = MediaCache(root: root)
    #expect(cache.data(for: "legacy", kind: .catalog, now: now) == Data("old".utf8))
    #expect(cache.summary(now: now).bytes == 3)
    #expect(cache.store(Data("new".utf8), for: "legacy", kind: .catalog, ttl: 600, ticket: cache.ticket(), now: now))
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(MediaCache(root: root).data(for: "legacy", kind: .catalog, now: now) == Data("new".utf8))
}

/// A deferred foreign key fails at COMMIT, after the body has staged both the replacement and any evictions.
@Test func failedCommitPreservesPayloadExpiryAndEvictionBudget() throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 7)
    let now = Date(), old = Data("old".utf8)
    #expect(cache.store(old, for: "key", kind: .catalog, ttl: 600, ticket: cache.ticket(), now: now))
    #expect(cache.store(Data([4, 5]), for: "other", kind: .artwork, ttl: 600, ticket: cache.ticket(), now: now))
    let fixture = try Database(url: root.appending(path: MediaCache.indexName), disposable: false, migrations: [])
    try fixture.write { db in
        try db.execute("""
            CREATE TABLE allowed(id INTEGER PRIMARY KEY);
            CREATE TABLE rejected(id INTEGER REFERENCES allowed(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TRIGGER fail_commit AFTER INSERT ON entries WHEN NEW.kind = 'catalog' BEGIN
                INSERT INTO rejected VALUES(1);
            END;
            """)
    }
    let later = now.addingTimeInterval(20)
    for replacement in [Data("new".utf8), Data(repeating: 9, count: 7)] {
        #expect(!cache.store(replacement, for: "key", kind: .catalog, ttl: 1, ticket: cache.ticket(), now: now.addingTimeInterval(1)))
        #expect(cache.data(for: "key", kind: .catalog, now: later) == old)
        #expect(cache.prefix(for: "key", kind: .catalog, count: 2, now: later) == Data("ol".utf8))
        #expect(cache.data(for: "other", kind: .artwork, now: later) == Data([4, 5]))
    }
    try fixture.write { try $0.execute("DROP TRIGGER fail_commit") }
    // Before a summary can recount the bytes, the remaining two bytes still fit.
    #expect(cache.store(Data([6, 7]), for: "last", kind: .artwork, ttl: 600, ticket: cache.ticket(), now: later))
    #expect(cache.data(for: "key", kind: .catalog, now: later) == old)
    #expect(cache.summary(now: later).bytes == 7)
    #expect(cache.store(Data("new".utf8), for: "key", kind: .catalog, ttl: 1, ticket: cache.ticket(), now: later))
    #expect(cache.data(for: "key", kind: .catalog, now: later) == Data("new".utf8))
    #expect(cache.data(for: "key", kind: .catalog, now: later.addingTimeInterval(2)) == nil)
}

@Test func sameKeyRefreshAndExpiryPruneKeepACompleteFile() async throws {
    let root = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root, budget: 4096)
    let old = Date(timeIntervalSince1970: 1_700_000_000)
    let refreshed = old.addingTimeInterval(2)
    let key = "refresh"
    #expect(cache.store(Data([0]), for: key, kind: .catalog, ttl: 1, ticket: cache.ticket(), now: old))

    let payloads = (1...32).map { Data(repeating: UInt8($0), count: $0) }
    await withTaskGroup(of: Void.self) { group in
        for payload in payloads {
            group.addTask {
                _ = cache.store(payload, for: key, kind: .catalog, ttl: 86_400, ticket: cache.ticket(), now: refreshed)
            }
            group.addTask { _ = cache.summary(now: refreshed) }
            group.addTask { _ = cache.data(for: key, kind: .catalog, now: refreshed) }
        }
    }

    cache.waitForPendingWrites()
    let measured = cache.summary(now: refreshed)
    let diskBytes = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
        .compactMap { url -> Int64? in
            guard MediaCache.isEntryName(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            return Int64(size)
        }.reduce(0, +)
    #expect(measured.bytes == Int(diskBytes))
    #expect(cache.bytesByKind()[.catalog] == diskBytes)
    let final = try #require(cache.data(for: key, kind: .catalog, now: refreshed))
    #expect(payloads.contains(final))
    #expect(final.count == Int(diskBytes))
}

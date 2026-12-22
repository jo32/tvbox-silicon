import Foundation
import CryptoKit
import Darwin

/// Disposable data only. History, subscriptions, pins and skip settings never live here.
/// A ticket prevents a download started before deletion from recreating deleted data.
///
/// Each logical key points to an immutable file version. The SQLite index (kind, scope, size, expiry, last use) lives
/// beside the files (`index.sqlite`, `Database`), read one entry at a time and pruned with its indexes: nothing of it
/// is held in memory, and a store no longer sorts every entry or rewrites the whole index (until build 82 a JSON file
/// of up to 4 MB, `index.json`, decoded at launch).
public final class MediaCache: @unchecked Sendable {
    public static let shared = MediaCache()
    public enum Kind: String, Codable, Sendable { case artwork, danmaku, lookup, catalog }
    public struct Ticket: Sendable { fileprivate let generation: UInt64 }
    public struct Summary: Sendable {
        public let bytes: Int
        public let artwork: Int
        public let danmaku: Int
        public let lookups: Int
        public let catalogs: Int
    }
    private let lock = NSLock()
    private let root: URL
    private let budget: Int
    /// Nil when the index can't be opened: nothing is cached then (cache failures never prevent playback).
    private let database: Database?
    /// Only touched under `lock`.
    private var generation: UInt64 = 0
    private var frequentScopes = Set<String>()
    /// Bytes the index counts. Only touched on the database's queue, inside its `read` and `write` bodies.
    private var total = 0
    public func prioritize(_ scopes: Set<String>) { lock.withLock { frequentScopes = scopes } }
    public var revision: UInt64 { lock.withLock { generation } }

    static let indexName = "index.sqlite"
    private static let stagingPrefix = ".pending-"
    private static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE entries(key TEXT PRIMARY KEY, kind TEXT NOT NULL, scope TEXT NOT NULL, bytes INTEGER NOT NULL,
            expires REAL NOT NULL, used REAL NOT NULL) WITHOUT ROWID;
        CREATE INDEX entries_used ON entries(used);
        CREATE INDEX entries_expires ON entries(expires);
        CREATE INDEX entries_scope ON entries(scope, kind);
        CREATE INDEX entries_kind ON entries(kind, used);
        """), Database.Migration(2, sql: """
        ALTER TABLE entries ADD COLUMN file TEXT;
        CREATE UNIQUE INDEX entries_file ON entries(COALESCE(file, key));
        """)]

    public init(root: URL = URL.cachesDirectory.appending(path: "YingxiaMedia-v1"), budget: Int = 256 * 1024 * 1024) {
        self.root = root; self.budget = max(0, budget)
        let url = root.appending(path: Self.indexName), legacy = root.appending(path: "index.json")
        let fileManager = FileManager.default
        // A new index (the first launch with it, or one that had to start afresh) knows none of the files already
        // here: they are swept below. The old JSON index is not read: its files go the same way.
        let fresh = !fileManager.fileExists(atPath: url.path) || fileManager.fileExists(atPath: legacy.path)
        try? fileManager.removeItem(at: legacy)
        database = try? Database(url: url, disposable: true, migrations: Self.migrations)
        _ = try? database?.read { db in
            try db.execute("PRAGMA cache_size = -512")
            total = try db.scalar("SELECT sum(bytes) FROM entries") ?? 0
        }
        database?.writeLater { [self] db in try prune(db, changes: changes(in: db), now: Date()) }
        if fresh, database != nil {
            // Only files older than this instance: a store under way meanwhile is not taken for an orphan.
            let opened = Date()
            DispatchQueue.global(qos: .utility).async { [self] in _ = sweep(before: opened) }
        }
    }
    public func ticket() -> Ticket { lock.withLock { Ticket(generation: generation) } }
    private func id(_ key: String, _ kind: Kind, _ scope: String) -> String {
        let data = (try? JSONEncoder().encode([kind.rawValue, scope, key])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    // Version 1 stored the payload under its logical key. A NULL file keeps that format readable until refreshed.
    private func liveEntry(for key: String, kind: Kind, scope: String, now: Date) -> (file: String, database: Database, bytes: Int, used: Double)? {
        let key = id(key, kind, scope)
        guard let database, let entry = try? database.read({ db in
            try db.query("SELECT COALESCE(file, key), bytes, used, expires FROM entries WHERE key = ?", [.text(key)]) {
                (file: $0.string(0) ?? "", bytes: $0.int(1), used: $0.double(2), expires: $0.double(3))
            }.first
        }), Self.isEntryName(entry.file) else { return nil }
        guard entry.expires > now.timeIntervalSince1970 else {
            // Settings reads the index directly. Reclaim expired bytes on access, even on a header-only read.
            database.writeLater { [self] db in
                try eraseAll("COALESCE(file, key) = ? AND expires <= ?", [.text(entry.file), .real(now.timeIntervalSince1970)],
                             db, changes(in: db))
            }
            return nil
        }
        return (entry.file, database, entry.bytes, entry.used)
    }
    public func data(for key: String, kind: Kind, scope: String = "", now: Date = Date()) -> Data? {
        guard let entry = liveEntry(for: key, kind: kind, scope: scope, now: now) else { return nil }
        // The file read runs off the database's queue (#3784): a burst of poster loads would otherwise wait on every
        // disk read. The entry's byte count validates what comes back, as before.
        guard let data = try? Data(contentsOf: root.appending(path: entry.file)), data.count == entry.bytes else {
            discardInvalidIndex(entry.file, bytes: entry.bytes, database: entry.database)
            return nil
        }
        // The last use only matters to eviction: renewed at most once a minute, and nobody waits for it.
        renewUse(entry.file, used: entry.used, database: entry.database, now: now)
        return data
    }
    /// Reads only the start of an entry when the caller needs its header, not its payload.
    /// The indexed file size is checked before returning the prefix, as in `data(for:)`.
    func prefix(for key: String, kind: Kind, scope: String = "", count: Int, now: Date = Date()) -> Data? {
        guard count >= 0 else { return nil }
        guard let entry = liveEntry(for: key, kind: kind, scope: scope, now: now) else { return nil }
        guard entry.bytes >= 0, let handle = try? FileHandle(forReadingFrom: root.appending(path: entry.file)) else {
            discardInvalidIndex(entry.file, bytes: entry.bytes, database: entry.database)
            return nil
        }
        defer { try? handle.close() }
        do {
            guard try handle.seekToEnd() == UInt64(entry.bytes) else {
                discardInvalidIndex(entry.file, bytes: entry.bytes, database: entry.database)
                return nil
            }
            try handle.seek(toOffset: 0)
            let length = min(count, entry.bytes)
            var prefix = Data()
            prefix.reserveCapacity(length)
            while prefix.count < length {
                guard let chunk = try handle.read(upToCount: length - prefix.count), !chunk.isEmpty else { break }
                prefix.append(chunk)
            }
            guard prefix.count == length else {
                return nil
            }
            renewUse(entry.file, used: entry.used, database: entry.database, now: now)
            return prefix
        } catch {
            return nil
        }
    }
    private func discardInvalidIndex(_ name: String, bytes: Int, database: Database) {
        database.writeLater { [self] db in
            let file = root.appending(path: name)
            guard (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) != bytes else { return }
            // A delayed invalidation can only affect this immutable version, never a same-size refresh.
            try db.execute("DELETE FROM entries WHERE COALESCE(file, key) = ?", [.text(name)])
            if db.changes > 0 { changes(in: db).retire(name, bytes: bytes) }
        }
    }
    private func renewUse(_ name: String, used: Double, database: Database, now: Date) {
        guard now.timeIntervalSince1970 - used > 60 else { return }
        database.writeLater { db in
            try db.execute("UPDATE entries SET used = ? WHERE COALESCE(file, key) = ?", [.real(now.timeIntervalSince1970), .text(name)])
        }
    }
    @discardableResult public func store(_ data: Data, for key: String, kind: Kind, scope: String = "",
                                         ttl: TimeInterval, ticket: Ticket, now: Date = Date()) -> Bool {
        // Write the bytes outside the transaction. Never replace a file the committed index still references.
        let key = id(key, kind, scope)
        guard let database, lock.withLock({ ticket.generation == generation }), !data.isEmpty,
              data.count <= min(budget, 8 * 1024 * 1024), ttl > 0 else { return false }
        let name = UUID().uuidString
        let staged = root.appending(path: Self.stagingPrefix + name)
        let destination = root.appending(path: name)
        var installed = false, committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: installed ? destination : staged) }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: staged, options: .withoutOverwriting)
            let kept = try database.write { db -> Bool in
                guard lock.withLock({ ticket.generation == generation }) else { return false }
                let changes = changes(in: db)
                if let old = try db.query("SELECT COALESCE(file, key), bytes FROM entries WHERE key = ?", [.text(key)], {
                    (file: $0.string(0) ?? "", bytes: $0.int(1))
                }).first { changes.retire(old.file, bytes: old.bytes) }
                try db.execute("INSERT OR REPLACE INTO entries(key, kind, scope, bytes, expires, used, file) VALUES (?, ?, ?, ?, ?, ?, ?)",
                               [.text(key), .text(kind.rawValue), .text(scope), .init(data.count),
                                .real(now.addingTimeInterval(ttl).timeIntervalSince1970), .real(now.timeIntervalSince1970), .text(name)])
                guard Darwin.rename(staged.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                installed = true
                changes.total += data.count
                try prune(db, changes: changes, now: now)
                return try db.scalar("SELECT 1 FROM entries WHERE key = ?", [.text(key)]) != nil
            }
            committed = installed
            return kept
        } catch { return false } // Cache failures never prevent playback.
    }
    public func remove(scope: String) {
        invalidate { [self] db in try eraseAll("scope = ?", [.text(scope)], db, changes(in: db)) }
    }
    /// Remove one category in a work's scope, invalidating downloads started before the deletion.
    public func remove(kind: Kind, scope: String) {
        invalidate { [self] db in try eraseAll("scope = ? AND kind = ?", [.text(scope), .text(kind.rawValue)], db, changes(in: db)) }
    }
    /// Reserve the replacement before handing expensive encoding to a worker. The removals are queued before
    /// anyone can obtain the new ticket, so subsequent reads and writes see them without blocking the UI.
    func beginReplacement(of kind: Kind, scope: String, removingLookups: [String]) -> Ticket {
        lock.withLock {
            generation &+= 1
            database?.writeLater { [self] db in
                let changes = changes(in: db)
                try eraseAll("scope = ? AND kind = ?", [.text(scope), .text(kind.rawValue)], db, changes)
                for key in removingLookups {
                    try eraseAll("key = ?", [.text(id(key, .lookup, ""))], db, changes)
                }
            }
            return Ticket(generation: generation)
        }
    }
    /// Remove every entry of one kind, invalidating downloads started before the deletion. Storage Cleanup frees
    /// one category at a time, so the categories the viewer left unchecked stay exactly as they were.
    public func remove(kind: Kind) {
        invalidate { [self] db in try eraseAll("kind = ?", [.text(kind.rawValue)], db, changes(in: db)) }
    }
    public func remove(_ key: String, kind: Kind, scope: String = "") {
        let key = id(key, kind, scope)
        invalidate { [self] db in try eraseAll("key = ?", [.text(key)], db, changes(in: db)) }
    }
    /// Waits for index writes queued so far: for a caller that reads the index back from disk at once.
    func waitForPendingWrites() { _ = try? database?.read { _ in } }
    public func clear() {
        // Snapshot leftovers before advancing the generation, so we never unlink a new writer’s staging file.
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        invalidate { [self] db in
            let indexed = try db.query("SELECT COALESCE(file, key) FROM entries") { $0.string(0) ?? "" }
            try db.execute("DELETE FROM entries")
            db.afterCommit { [self] in
                total = 0
                // Include any stores committed between the directory snapshot and this transaction.
                for name in Set(leftovers).union(indexed.filter(Self.isEntryName)) where !name.hasPrefix(Self.indexName) {
                    try? FileManager.default.removeItem(at: root.appending(path: name))
                }
            }
        }
    }
    public func summary(now: Date = Date()) -> Summary {
        let counts = (try? database?.write { db -> [String: Int] in
            let changes = changes(in: db)
            changes.total = try db.scalar("SELECT sum(bytes) FROM entries") ?? 0
            try prune(db, changes: changes, now: now)
            return Dictionary(try db.query("SELECT kind, count(*) FROM entries GROUP BY kind") { ($0.string(0) ?? "", $0.int(1)) }, uniquingKeysWith: { $1 })
        }) ?? [:]
        return Summary(bytes: sweep(), artwork: counts[Kind.artwork.rawValue] ?? 0, danmaku: counts[Kind.danmaku.rawValue] ?? 0,
                       lookups: counts[Kind.lookup.rawValue] ?? 0, catalogs: counts[Kind.catalog.rawValue] ?? 0)
    }
    /// Bytes the index counts for each kind, for Storage Cleanup's rows: the same `sum(bytes)` the budget uses,
    /// split so a row can show what it takes and what choosing it would free.
    public func bytesByKind() -> [Kind: Int64] {
        let rows = (try? database?.read { db in
            try db.query("SELECT kind, sum(bytes) FROM entries GROUP BY kind") { ($0.string(0) ?? "", Int64($0.int(1))) }
        }) ?? []
        var result: [Kind: Int64] = [:]
        for (raw, bytes) in rows {
            if let kind = Kind(rawValue: raw) { result[kind] = bytes }
        }
        return result
    }
    static func isEntryName(_ name: String) -> Bool {
        if name.utf8.count == 36 { return UUID(uuidString: name)?.uuidString == name }
        return name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The Settings storage card walks the disk, so measure the store the same way instead of trusting the index: a
    /// file whose index entry never landed (a crash between the write and the entry, #3744; or a store that lost a race
    /// with a removal) would sit here forever, uncounted, unpruned and invisible to the budget, while the card still
    /// charged it to cache; and iOS can purge Library/Caches on its own, losing files the index still counts. Deletes
    /// the former and returns the bytes really on disk.
    /// `before`: only files last written before then are looked at.
    private func sweep(before: Date? = nil) -> Int {
        guard let database else { return 0 }
        let live = Set((try? database.read { try $0.query("SELECT COALESCE(file, key) FROM entries") { $0.string(0) ?? "" } }) ?? [])
        let staleStage = Date().addingTimeInterval(-86400)
        var bytes: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { _, _ in true }) else { return 0 }
        while let url = walker.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, let size = values.fileSize else { continue }
            let name = url.lastPathComponent
            if let before, (values.contentModificationDate ?? .distantFuture) >= before { continue }
            if name.hasPrefix(Self.stagingPrefix) {
                // A crash can leave a partial write. Leave recent files to their writers.
                if (values.contentModificationDate ?? .distantFuture) < staleStage { try? FileManager.default.removeItem(at: url) }
                continue
            }
            guard Self.isEntryName(name) else { continue }
            if !live.contains(name) {
                // Recheck and remove together: the snapshot above can predate a concurrent publish.
                let orphan = try? database.write { db -> Bool in
                    guard try db.scalar("SELECT 1 FROM entries WHERE COALESCE(file, key) = ?", [.text(name)]) == nil else { return false }
                    try? FileManager.default.removeItem(at: url)
                    return true
                }
                if orphan == true { continue }
            }
            bytes += Int64(size)
        }
        return Int(bytes)
    }

    /// Starts a new generation (tickets taken before it no longer store), then removes on the database's queue: a store
    /// whose entry lands there first is removed with the rest, and one that lands after sees the new generation.
    private func invalidate(_ body: @escaping (Database.Connection) throws -> Void) {
        lock.withLock { generation &+= 1 }
        _ = try? database?.write(body)
    }
    /// One plan per SQLite transaction. Evicted files and the previous version stay intact on rollback.
    private final class Changes {
        var total: Int
        var retired: [String] = []
        init(total: Int) { self.total = total }
        func retire(_ name: String, bytes: Int) {
            total -= bytes
            retired.append(name)
        }
    }
    private func changes(in db: Database.Connection) -> Changes {
        let changes = Changes(total: total)
        db.afterCommit { [self] in
            total = changes.total
            for name in changes.retired where Self.isEntryName(name) {
                try? FileManager.default.removeItem(at: root.appending(path: name))
            }
        }
        return changes
    }
    private func erase(_ name: String, bytes: Int, _ db: Database.Connection, _ changes: Changes) throws {
        try db.execute("DELETE FROM entries WHERE COALESCE(file, key) = ?", [.text(name)])
        changes.retire(name, bytes: bytes)
    }
    private func eraseAll(_ condition: String, _ bindings: [Database.Value], _ db: Database.Connection, _ changes: Changes) throws {
        for (name, bytes) in try db.query("SELECT COALESCE(file, key), bytes FROM entries WHERE \(condition)", bindings, { ($0.string(0) ?? "", $0.int(1)) }) {
            try erase(name, bytes: bytes, db, changes)
        }
    }
    /// On the database's queue, in a write: drops what expired, all but the newest 20 lookups, then the least recently
    /// used until the data fits the budget, entries of prioritized scopes last.
    private func prune(_ db: Database.Connection, changes: Changes, now: Date) throws {
        try eraseAll("expires <= ?", [.real(now.timeIntervalSince1970)], db, changes)
        // Lookup scope is a work, not an episode. Retain only the last 20 successful work mappings.
        for (name, bytes) in try db.query("SELECT COALESCE(file, key), bytes FROM entries WHERE kind = ? ORDER BY used DESC LIMIT -1 OFFSET 20",
                                         [.text(Kind.lookup.rawValue)], { ($0.string(0) ?? "", $0.int(1)) }) {
            try erase(name, bytes: bytes, db, changes)
        }
        guard changes.total > budget else { return }
        let frequent = lock.withLock { frequentScopes }
        for prioritized in [false, true] {
            var offset = 0
            while changes.total > budget {
                let batch = try db.query("SELECT COALESCE(file, key), scope, bytes FROM entries ORDER BY used LIMIT 64 OFFSET ?", [.init(offset)]) {
                    (file: $0.string(0) ?? "", scope: $0.string(1) ?? "", bytes: $0.int(2))
                }
                if batch.isEmpty { break }
                var erased = 0
                for entry in batch where changes.total > budget && frequent.contains(entry.scope) == prioritized {
                    try erase(entry.file, bytes: entry.bytes, db, changes); erased += 1
                }
                offset += batch.count - erased
            }
        }
    }
}

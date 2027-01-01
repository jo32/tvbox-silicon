import Foundation
import CryptoKit

/// Disposable data only. History, subscriptions, pins and skip settings never live here.
/// A ticket prevents a download started before deletion from recreating deleted data.
///
/// Each entry's data is a file named by its key's SHA-256; the index (kind, scope, size, expiry, last use) is a SQLite
/// file beside them (`index.sqlite`, `Database`), read one entry at a time and pruned with its indexes: nothing of it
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
        /// Before anything is measured: a page shows this first, then the real summary replaces it.
        public static let empty = Summary(bytes: 0, artwork: 0, danmaku: 0, lookups: 0, catalogs: 0)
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
    private static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE entries(key TEXT PRIMARY KEY, kind TEXT NOT NULL, scope TEXT NOT NULL, bytes INTEGER NOT NULL,
            expires REAL NOT NULL, used REAL NOT NULL) WITHOUT ROWID;
        CREATE INDEX entries_used ON entries(used);
        CREATE INDEX entries_expires ON entries(expires);
        CREATE INDEX entries_scope ON entries(scope, kind);
        CREATE INDEX entries_kind ON entries(kind, used);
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
        database?.writeLater { [self] db in try prune(db, now: Date()) }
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
    public func data(for key: String, kind: Kind, scope: String = "", now: Date = Date()) -> Data? {
        let key = id(key, kind, scope)
        guard let database, let entry = try? database.read({ db in
            try db.query("SELECT bytes, expires, used FROM entries WHERE key = ?", [.text(key)]) { (bytes: $0.int(0), expires: $0.double(1), used: $0.double(2)) }.first
        }) else { return nil }
        // The file read runs off the database's queue (#3784): a burst of poster loads would otherwise wait on every
        // disk read. The entry's byte count validates what comes back, as before.
        guard entry.expires > now.timeIntervalSince1970, let data = try? Data(contentsOf: root.appending(path: key)), data.count == entry.bytes else {
            // A store may have replaced the entry and its file while we read; only drop a stale match.
            database.writeLater { [self] db in
                if try db.scalar("SELECT bytes FROM entries WHERE key = ?", [.text(key)]) == entry.bytes { try erase(key, bytes: entry.bytes, db) }
            }
            return nil
        }
        // The last use only matters to eviction: renewed at most once a minute, and nobody waits for it.
        if now.timeIntervalSince1970 - entry.used > 60 {
            database.writeLater { db in
                try db.execute("UPDATE entries SET used = ? WHERE key = ? AND bytes = ?", [.real(now.timeIntervalSince1970), .text(key), .init(entry.bytes)])
            }
        }
        return data
    }
    @discardableResult public func store(_ data: Data, for key: String, kind: Kind, scope: String = "",
                                         ttl: TimeInterval, ticket: Ticket, now: Date = Date()) -> Bool {
        // Admission first, the file write off the database's queue (#3784): a poster burst would otherwise hold it
        // through every directory create and atomic write. The generation is checked again where the entry lands, on
        // the same queue as every removal, so a clear() under way cannot pair an entry with a file it deleted; a file
        // written for a lost race is swept by summary().
        let key = id(key, kind, scope)
        guard let database, lock.withLock({ ticket.generation == generation }), !data.isEmpty,
              data.count <= min(budget, 8 * 1024 * 1024), ttl > 0 else { return false }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: root.appending(path: key), options: .atomic)
        } catch { return false } // Cache failures never prevent playback.
        return (try? database.write { db -> Bool in
            guard lock.withLock({ ticket.generation == generation }) else { return false }
            let old = try db.scalar("SELECT bytes FROM entries WHERE key = ?", [.text(key)]) ?? 0
            try db.execute("INSERT OR REPLACE INTO entries(key, kind, scope, bytes, expires, used) VALUES (?, ?, ?, ?, ?, ?)",
                           [.text(key), .text(kind.rawValue), .text(scope), .init(data.count),
                            .real(now.addingTimeInterval(ttl).timeIntervalSince1970), .real(now.timeIntervalSince1970)])
            total += data.count - old
            try prune(db, now: now)
            return try db.scalar("SELECT 1 FROM entries WHERE key = ?", [.text(key)]) != nil
        }) ?? false
    }
    public func remove(scope: String) {
        invalidate { [self] db in try eraseAll("scope = ?", [.text(scope)], db) }
    }
    /// Remove one category in a work's scope, invalidating downloads started before the deletion.
    public func remove(kind: Kind, scope: String) {
        invalidate { [self] db in try eraseAll("scope = ? AND kind = ?", [.text(scope), .text(kind.rawValue)], db) }
    }
    /// Remove every entry of one kind, invalidating downloads started before the deletion. Storage Cleanup frees
    /// one category at a time, so the categories the viewer left unchecked stay exactly as they were.
    public func remove(kind: Kind) {
        invalidate { [self] db in try eraseAll("kind = ?", [.text(kind.rawValue)], db) }
    }
    public func remove(_ key: String, kind: Kind, scope: String = "") {
        let key = id(key, kind, scope)
        invalidate { [self] db in try eraseAll("key = ?", [.text(key)], db) }
    }
    /// Waits for index writes queued so far: for a caller that reads the index back from disk at once.
    func waitForPendingWrites() { _ = try? database?.read { _ in } }
    public func clear() {
        invalidate { [self] db in
            try db.execute("DELETE FROM entries")
            total = 0
            // Every file but the index itself.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where !name.hasPrefix(Self.indexName) {
                try? FileManager.default.removeItem(at: root.appending(path: name))
            }
        }
    }
    public func summary(now: Date = Date()) -> Summary {
        let counts = (try? database?.write { db -> [String: Int] in
            try prune(db, now: now)
            total = try db.scalar("SELECT sum(bytes) FROM entries") ?? 0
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
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The Settings storage card walks the disk, so measure the store the same way instead of trusting the index: a
    /// file whose index entry never landed (a crash between the write and the entry, #3744; or a store that lost a race
    /// with a removal) would sit here forever, uncounted, unpruned and invisible to the budget, while the card still
    /// charged it to cache; and iOS can purge Library/Caches on its own, losing files the index still counts. Deletes
    /// the former and returns the bytes really on disk.
    /// `before`: only files last written before then are looked at.
    private func sweep(before: Date? = nil) -> Int {
        guard let database else { return 0 }
        let live = Set((try? database.read { try $0.query("SELECT key FROM entries") { $0.string(0) ?? "" } }) ?? [])
        var bytes: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [],
                                                          errorHandler: { _, _ in true }) else { return 0 }
        while let url = walker.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, let size = values.fileSize else { continue }
            // Only a file named like an entry (a SHA-256 key) is cached data, and only such a file can be an orphan: the
            // index's own files, and an atomic write's temporary file, are neither swept nor counted. A store in flight
            // writes its file before its entry lands, so a sweep can take that file; the entry then reads as a miss and
            // is dropped, as for any lost file.
            let name = url.lastPathComponent
            guard Self.isEntryName(name) else { continue }
            if let before, (values.contentModificationDate ?? .distantFuture) >= before { continue }
            if !live.contains(name), (try? database.read { try $0.scalar("SELECT 1 FROM entries WHERE key = ?", [.text(name)]) }) == nil {
                try? FileManager.default.removeItem(at: url)
                continue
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
    /// On the database's queue, in a write.
    private func erase(_ key: String, bytes: Int, _ db: Database.Connection) throws {
        try db.execute("DELETE FROM entries WHERE key = ?", [.text(key)])
        total -= bytes
        try? FileManager.default.removeItem(at: root.appending(path: key))
    }
    private func eraseAll(_ condition: String, _ bindings: [Database.Value], _ db: Database.Connection) throws {
        for (key, bytes) in try db.query("SELECT key, bytes FROM entries WHERE \(condition)", bindings, { ($0.string(0) ?? "", $0.int(1)) }) {
            try erase(key, bytes: bytes, db)
        }
    }
    /// On the database's queue, in a write: drops what expired, all but the newest 20 lookups, then the least recently
    /// used until the data fits the budget, entries of prioritized scopes last.
    private func prune(_ db: Database.Connection, now: Date) throws {
        try eraseAll("expires <= ?", [.real(now.timeIntervalSince1970)], db)
        // Lookup scope is a work, not an episode. Retain only the last 20 successful work mappings.
        for (key, bytes) in try db.query("SELECT key, bytes FROM entries WHERE kind = ? ORDER BY used DESC LIMIT -1 OFFSET 20",
                                         [.text(Kind.lookup.rawValue)], { ($0.string(0) ?? "", $0.int(1)) }) {
            try erase(key, bytes: bytes, db)
        }
        guard total > budget else { return }
        let frequent = lock.withLock { frequentScopes }
        for prioritized in [false, true] {
            var offset = 0
            while total > budget {
                let batch = try db.query("SELECT key, scope, bytes FROM entries ORDER BY used LIMIT 64 OFFSET ?", [.init(offset)]) {
                    (key: $0.string(0) ?? "", scope: $0.string(1) ?? "", bytes: $0.int(2))
                }
                if batch.isEmpty { break }
                var erased = 0
                for entry in batch where total > budget && frequent.contains(entry.scope) == prioritized {
                    try erase(entry.key, bytes: entry.bytes, db); erased += 1
                }
                offset += batch.count - erased
            }
        }
    }
}

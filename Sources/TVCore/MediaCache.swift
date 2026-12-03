import Foundation
import CryptoKit

/// Disposable data only. History, subscriptions, pins and skip settings never live here.
/// A ticket prevents a download started before deletion from recreating deleted data.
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
    private struct Entry: Codable, Equatable {
        let kind: Kind
        let scope: String
        let bytes: Int
        let expires: Date
        var used: Date
    }
    private let lock = NSLock()
    private let root: URL
    private let budget: Int
    private var entries: [String: Entry] = [:]
    private var generation: UInt64 = 0
    private var frequentScopes = Set<String>()
    /// The index lands on disk off the lock: every read renews its entry's `used`, and a burst of poster
    /// loads would otherwise encode and write the whole index while every other read waited. A scheduled
    /// write picks up whatever changed while it wrote; a cache that loses its last write to a crash only
    /// costs a re-download.
    private let saveQueue = DispatchQueue(label: "tvcore.MediaCache.index", qos: .utility)
    private var saveScheduled = false
    private var lastSaved: [String: Entry] = [:]
    public func prioritize(_ scopes: Set<String>) { lock.withLock { frequentScopes = scopes } }
    public var revision: UInt64 { lock.withLock { generation } }

    public init(root: URL = URL.cachesDirectory.appending(path: "YingxiaMedia-v1"), budget: Int = 256 * 1024 * 1024) {
        self.root = root; self.budget = max(0, budget)
        if let data = try? Data(contentsOf: root.appending(path: "index.json")), data.count <= 4 * 1024 * 1024,
           let loaded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = loaded.filter { $0.key.count == 64 && $0.key.allSatisfy { $0.isHexDigit } && $0.value.bytes >= 0 }
        }
        // What the index on disk already says, so a launch that loaded it writes nothing until something changes.
        lastSaved = entries
        lock.withLock { prune(now: Date()); persist() }
    }
    public func ticket() -> Ticket { lock.withLock { Ticket(generation: generation) } }
    private func id(_ key: String, _ kind: Kind, _ scope: String) -> String {
        let data = (try? JSONEncoder().encode([kind.rawValue, scope, key])) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public func data(for key: String, kind: Kind, scope: String = "", now: Date = Date()) -> Data? {
        let key = id(key, kind, scope)
        guard let entry = lock.withLock({ entries[key] }) else { return nil }
        // The file read runs off the lock (#3784): a burst of poster loads would otherwise hold the global
        // lock through every disk read. The entry's byte count validates what comes back, as before.
        guard entry.expires > now, let data = try? Data(contentsOf: root.appending(path: key)), data.count == entry.bytes else {
            lock.withLock {
                // A store may have replaced the entry and its file while we read; only drop a stale match.
                if entries[key]?.bytes == entry.bytes { erase(key); persist() }
            }
            return nil
        }
        lock.withLock {
            if entries[key]?.bytes == entry.bytes {
                var renewed = entry
                let needsSave = now.timeIntervalSince(renewed.used) > 60
                renewed.used = now; entries[key] = renewed
                if needsSave { persist() }
            }
        }
        return data
    }
    @discardableResult public func store(_ data: Data, for key: String, kind: Kind, scope: String = "",
                                         ttl: TimeInterval, ticket: Ticket, now: Date = Date()) -> Bool {
        // Admission under the lock, the file write off it (#3784): a poster burst would otherwise hold the
        // global lock through every directory create and atomic write. The generation is re-checked when the
        // entry lands, so a clear() under way cannot pair an entry with a file it deleted; a file written for
        // a lost race is swept by summary().
        let key = id(key, kind, scope)
        guard lock.withLock({ ticket.generation == generation && !data.isEmpty && data.count <= min(budget, 8 * 1024 * 1024) && ttl > 0 }) else { return false }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: root.appending(path: key), options: .atomic)
        } catch { return false } // Cache failures never prevent playback.
        return lock.withLock {
            guard ticket.generation == generation else { return false }
            entries[key] = Entry(kind: kind, scope: scope, bytes: data.count, expires: now.addingTimeInterval(ttl), used: now)
            prune(now: now); persist()
            return entries[key] != nil
        }
    }
    public func remove(scope: String) {
        lock.withLock {
            generation &+= 1
            for key in entries.keys.filter({ entries[$0]?.scope == scope }) { erase(key) }
            persist()
        }
    }
    /// Remove one category in a work's scope, invalidating downloads started before the deletion.
    public func remove(kind: Kind, scope: String) {
        lock.withLock {
            generation &+= 1
            for key in entries.keys.filter({ entries[$0]?.scope == scope && entries[$0]?.kind == kind }) { erase(key) }
            persist()
        }
    }
    public func remove(_ key: String, kind: Kind, scope: String = "") {
        lock.withLock { generation &+= 1; erase(id(key, kind, scope)); persist() }
    }
    /// Waits for an index write under way, if any: for a caller that reads the index back from disk at once.
    func waitForPendingWrites() { saveQueue.sync {} }
    public func clear() {
        lock.withLock {
            generation &+= 1; entries.removeAll()
            try? FileManager.default.removeItem(at: root)
        }
    }
    public func summary(now: Date = Date()) -> Summary {
        let (counted, live) = lock.withLock { () -> ((artwork: Int, danmaku: Int, lookups: Int, catalogs: Int), Set<String>) in
            prune(now: now); persist()
            let count = { (kind: Kind) in self.entries.values.filter { $0.kind == kind }.count }
            return ((count(.artwork), count(.danmaku), count(.lookup), count(.catalog)), Set(entries.keys))
        }
        // The Settings storage card walks the disk, so measure the store the same way instead of trusting
        // the index: a file whose index entry never landed (a crash between the write and the index save,
        // #3744) used to sit here forever — uncounted here, unpruned and invisible to the budget, while
        // the card still charged it to cache; and iOS can purge Library/Caches on its own, losing files
        // the index still counts. Sweep the former and report only the bytes really on disk.
        var bytes: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                       options: [], errorHandler: { _, _ in true }) {
            while let url = walker.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                      let size = values.fileSize else { continue }
                // Only a file named like an entry (a SHA-256 key) is cached data, and only such a file can be an
                // orphan: the index, and an atomic write's temporary file (index.json.sb-…, or an entry's), belong to a
                // save under way, so they are neither swept nor counted. The index's save runs off the lock and often
                // overlaps this walk; counting its temporary file made the total jump by the index's size now and then.
                // A store in flight writes its file before its entry lands, so a sweep can take that file; the entry
                // then reads as a miss and is dropped, as for any lost file.
                let name = url.lastPathComponent
                guard Self.isEntryName(name) else { continue }
                if !live.contains(name), lock.withLock({ entries[name] == nil }) {
                    try? FileManager.default.removeItem(at: url)
                    continue
                }
                bytes += Int64(size)
            }
        }
        return Summary(bytes: Int(bytes), artwork: counted.artwork, danmaku: counted.danmaku,
                       lookups: counted.lookups, catalogs: counted.catalogs)
    }
    static func isEntryName(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private func erase(_ key: String) { entries[key] = nil; try? FileManager.default.removeItem(at: root.appending(path: key)) }
    private func prune(now: Date) {
        for key in entries.keys.filter({ entries[$0]!.expires <= now }) { erase(key) }
        // Lookup scope is a work, not an episode. Retain only the last 20 successful work mappings.
        let lookups = entries.filter { $0.value.kind == .lookup }.sorted { $0.value.used > $1.value.used }
        for (key, _) in lookups.dropFirst(20) { erase(key) }
        var size = entries.values.reduce(0) { $0 + $1.bytes }
        let evictionOrder = entries.sorted {
            let left = frequentScopes.contains($0.value.scope), right = frequentScopes.contains($1.value.scope)
            return left == right ? $0.value.used < $1.value.used : !left
        }
        for (key, entry) in evictionOrder where size > budget {
            size -= entry.bytes; erase(key)
        }
    }
    private func persist() {
        // Called with the lock held and `entries` settled; the write itself runs off the lock, and a write
        // already under way picks up whatever changed while it wrote.
        guard !saveScheduled else { return }
        saveScheduled = true
        saveQueue.async { self.savePendingIndex() }
    }

    /// Writes the index on `saveQueue` until what is on disk matches the entries in memory.
    private func savePendingIndex() {
        while true {
            let snapshot: [String: Entry]? = lock.withLock { () -> [String: Entry]? in
                if entries == lastSaved { saveScheduled = false; return nil }
                lastSaved = entries
                return entries
            }
            guard let snapshot else { return }
            guard let data = try? JSONEncoder().encode(snapshot) else {
                lock.withLock { saveScheduled = false }
                return
            }
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? data.write(to: root.appending(path: "index.json"), options: .atomic)
        }
    }
}

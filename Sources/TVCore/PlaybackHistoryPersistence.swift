import Foundation

/// One utility worker per file. The lock only protects snapshots/revisions, never encoding,
/// cache locks or disk I/O. At most one running and one latest pending snapshot are retained.
///
/// With a `UserDatabase` each save writes only the rows that changed since the last one (one row while a video plays),
/// instead of the whole history; without one (it can't be opened, or none was given) the whole list goes to the JSON
/// file as before.
final class PlaybackHistoryPersistence: @unchecked Sendable {
    struct Result: Sendable { let revision: UInt64; let error: String? }
    private struct Save: Sendable {
        let revision: UInt64
        let entries: [PlaybackHistoryEntry]
        let cache: MediaCache
        let completed: @Sendable (Result) -> Void
    }
    private final class WeakWriter {
        weak var value: PlaybackHistoryPersistence?
        init(_ value: PlaybackHistoryPersistence) { self.value = value }
    }
    @MainActor private static var writers: [URL: WeakWriter] = [:]
    /// The writer for `file`, shared by every history on it; the first one opened decides its `database`.
    @MainActor static func writer(for file: URL, database: URL? = nil) -> PlaybackHistoryPersistence {
        let key = file.standardizedFileURL
        if let writer = writers[key]?.value { return writer }
        writers = writers.filter { $0.value.value != nil }
        let writer = PlaybackHistoryPersistence(file: key, database: database.flatMap(UserDatabase.open))
        writers[key] = WeakWriter(writer)
        return writer
    }

    private let file: URL
    /// Where saves go while the database can't be used. A separate file, never `file` itself:
    /// `file` is the pre-database copy `importOnce` already consumed, so writing the fallback
    /// history over it would both destroy that copy and strand the new entries there — the
    /// next successful database open reads the database, not the file, and they would be lost.
    /// The next open that can read the database merges this file back in and removes it.
    /// Deletions made while on the fallback are not recorded (no tombstones), so an entry
    /// deleted then can return from the database on merge; losing a deletion is recoverable,
    /// losing the entries watched in the meantime is not.
    private var fallbackFile: URL { URL(fileURLWithPath: file.path + ".fallback.json") }
    /// Saves are going to `fallbackFile` because the database failed. Only on `queue`.
    private var usingFallback = false
    /// Where the history is kept, row by row; nil keeps it in `file`, as does a database that couldn't be read when
    /// the history opened. Only on `queue` once `load` ran.
    private var database: Database?
    private let queue = DispatchQueue(label: "tvbox.history.persistence", qos: .utility)
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var latest: Save?
    private var pending: Save?
    private var running = false
    private var result = Result(revision: 0, error: nil)
    private var waiters: [CheckedContinuation<Result, Never>] = []
    // Accessed only on the utility queue, including initial cache prioritization.
    private var prioritized: [ObjectIdentifier: Set<String>] = [:]
    /// The rows in `database` as the last save left them, so the next writes only what changed; nil reads them again.
    /// Only on `queue`.
    private var written: [String: PlaybackHistoryEntry]?
    /// The highest `seq` given, which orders rows saved at the same time. Only on `queue`.
    private var sequence = 0
    private init(file: URL, database: Database?) { self.file = file; self.database = database }

    /// An instance opened during an asynchronous save must see the newest in-process state.
    var latestEntries: [PlaybackHistoryEntry]? { lock.withLock { latest?.entries } }
    var latestRevision: UInt64 { lock.withLock { revision } }

    /// The history saved in `database`, newest first, after copying the JSON file's into it the first time it opens;
    /// nil without a database, or when it can't be read: then the caller reads the JSON file.
    func load() -> [PlaybackHistoryEntry]? {
        queue.sync {
            guard let database else {
                // No database was given (or it couldn't be opened at all): the JSON file is
                // the history, as before — unless a fallback file is waiting, which holds
                // entries the file never saw and must not be overwritten unseen.
                guard let fallback = Self.readEntries(fallbackFile) else { return nil }
                usingFallback = true
                return Self.merged(Self.readEntries(file) ?? [], fallback)
            }
            do {
                let fallback = Self.readEntries(fallbackFile)
                let rows = try database.write { db in
                    try UserDatabase.importOnce("history", db) { try Self.importFile(file, db) }
                    if let fallback { try Self.merge(fallback, into: db) }
                    return try Self.rows(db)
                }
                // Only once the merge is committed may the fallback go; a failed merge keeps
                // it for the next open to retry.
                if fallback != nil { try? FileManager.default.removeItem(at: fallbackFile) }
                usingFallback = false
                written = Dictionary(rows.map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { first, _ in first })
                sequence = rows.map(\.seq).max() ?? 0
                return rows.map(\.entry)
            } catch {
                // The fallback file, for reading and saving: the JSON file's copy predates the
                // database and must stay untouched, or everything watched since the database
                // took over is stranded outside it. What the fallback already holds (an
                // earlier failure) is newer than the file, so it wins per entry.
                Diagnostics.shared.record(.error, "history", "database read failed, saving to the fallback file: \(error)")
                self.database = nil
                usingFallback = true
                return Self.merged(Self.readEntries(file) ?? [], Self.readEntries(fallbackFile) ?? [])
            }
        }
    }

    /// The entries in a JSON history file, or nil when there is no readable one.
    private static func readEntries(_ file: URL) -> [PlaybackHistoryEntry]? {
        guard let data = try? Data(contentsOf: file), data.count <= 2 * 1024 * 1024,
              let decoded = try? JSONDecoder().decode([PlaybackHistoryEntry].self, from: data) else { return nil }
        return PlaybackHistory.normalized(decoded)
    }

    /// Two copies of the history as one: per title the newer entry wins, newest first.
    static func merged(_ older: [PlaybackHistoryEntry], _ newer: [PlaybackHistoryEntry]) -> [PlaybackHistoryEntry] {
        var byID: [String: PlaybackHistoryEntry] = [:]
        for entry in older + newer where byID[entry.id].map({ entry.updatedAt >= $0.updatedAt }) ?? true {
            byID[entry.id] = entry
        }
        return PlaybackHistory.normalized(Array(byID.values))
    }

    /// Copies fallback entries the database lacks or holds older into it, newest last so
    /// `seq` keeps their order. Entries only in the database stay (see `fallbackFile`).
    private static func merge(_ fallback: [PlaybackHistoryEntry], into db: Database.Connection) throws {
        let existing = Dictionary(try rows(db).map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { first, _ in first })
        var sequence = try db.scalar("SELECT MAX(seq) FROM history") ?? 0
        let encoder = JSONEncoder()
        for entry in fallback.reversed() where existing[entry.id].map({ entry.updatedAt > $0.updatedAt }) ?? true {
            sequence += 1
            try db.execute("INSERT OR REPLACE INTO history(id, updated, seq, entry) VALUES (?, ?, ?, ?)",
                           [.text(entry.id), .real(entry.updatedAt.timeIntervalSince1970), .init(sequence),
                            .blob(try encoder.encode(entry))])
        }
    }

    /// The JSON file's entries as the history opened them (newest first, once each, no more than the limit).
    private static func importFile(_ file: URL, _ db: Database.Connection) throws {
        guard let data = try? Data(contentsOf: file), data.count <= 2 * 1024 * 1024,
              let decoded = try? JSONDecoder().decode([PlaybackHistoryEntry].self, from: data) else { return }
        let entries = PlaybackHistory.normalized(decoded)
        let encoder = JSONEncoder()
        for (index, entry) in entries.enumerated() {
            try db.execute("INSERT OR REPLACE INTO history(id, updated, seq, entry) VALUES (?, ?, ?, ?)",
                           [.text(entry.id), .real(entry.updatedAt.timeIntervalSince1970), .init(entries.count - index),
                            .blob(try encoder.encode(entry))])
        }
    }

    /// Every row, newest first; a row this build can't read is left out (and goes at the next save).
    private static func rows(_ db: Database.Connection) throws -> [(entry: PlaybackHistoryEntry, seq: Int)] {
        let decoder = JSONDecoder()
        return try db.query("SELECT entry, seq FROM history ORDER BY updated DESC, seq DESC") { row in
            row.data(0).flatMap { try? decoder.decode(PlaybackHistoryEntry.self, from: $0) }.map { ($0, row.int(1)) }
        }.compactMap { $0 }
    }

    func prioritize(_ entries: [PlaybackHistoryEntry], cache: MediaCache) {
        queue.async { self.updatePriority(self.latestEntries ?? entries, cache: cache) }
    }
    @discardableResult func enqueue(_ entries: [PlaybackHistoryEntry], cache: MediaCache,
                                   completed: @escaping @Sendable (Result) -> Void) -> UInt64 {
        let (submittedRevision, start): (UInt64, Bool) = lock.withLock {
            revision &+= 1
            let save = Save(revision: revision, entries: entries, cache: cache, completed: completed)
            latest = save; pending = save
            let start = !running; running = true
            return (revision, start)
        }
        if start { queue.async { self.drain() } }
        return submittedRevision
    }
    /// Waits until the shared file writer is idle, including newer saves submitted while waiting.
    /// A failed idle snapshot is retried once per explicit flush; no unbounded retry loop.
    func flush() async -> Result {
        await withCheckedContinuation { continuation in
            let start = lock.withLock {
                if !running, result.error == nil { continuation.resume(returning: result); return false }
                waiters.append(continuation)
                guard !running, let latest else { return false }
                pending = latest; running = true
                return true
            }
            if start { queue.async { self.drain() } }
        }
    }
    /// Blocks until every save submitted before this call is on disk or failed. `enqueue` starts a drain on
    /// `queue` unless one is running, and a running drain takes the newest pending save before it ends, so an
    /// empty block queued behind them runs after the last write. Never call on `queue`.
    func waitForWrites() { queue.sync {} }
    private func updatePriority(_ entries: [PlaybackHistoryEntry], cache: MediaCache) {
        let scopes = Set(entries.flatMap { entry in
            [entry.context.id] + (entry.context.poster.map { [PosterResource.artworkScope($0)] } ?? [])
        })
        let key = ObjectIdentifier(cache)
        guard prioritized[key] != scopes else { return }
        cache.prioritize(scopes)
        prioritized[key] = scopes
    }
    private func drain() {
        while true {
            let save: Save? = lock.withLock {
                guard let save = pending else { return nil }
                pending = nil
                return save
            }
            guard let save else {
                let finished: ([CheckedContinuation<Result, Never>], Result)? = lock.withLock {
                    // A newer mutation may arrive between taking the snapshot and this lock.
                    guard pending == nil else { return nil }
                    running = false
                    let values = waiters; waiters.removeAll()
                    return (values, result)
                }
                guard let (waiters, result) = finished else { continue }
                for waiter in waiters { waiter.resume(returning: result) }
                return
            }
            updatePriority(save.entries, cache: save.cache)
            let outcome: Result
            do {
                if let database {
                    do {
                        try store(save.entries, in: database)
                        if usingFallback {
                            // The database took a save again; the fallback copy is in it now
                            // (this save is the whole history), so it must not merge back later
                            // and resurrect what was deleted since.
                            usingFallback = false
                            try? FileManager.default.removeItem(at: fallbackFile)
                        }
                    } catch {
                        // Keep the whole history somewhere durable before reporting the
                        // failure: if the app ends here, the next open merges this copy back
                        // instead of finding only the database's older rows.
                        try? Self.write(save.entries, to: fallbackFile)
                        usingFallback = true
                        throw error
                    }
                } else {
                    try Self.write(save.entries, to: usingFallback ? fallbackFile : file)
                }
                outcome = Result(revision: save.revision, error: nil)
            } catch { outcome = Result(revision: save.revision, error: error.localizedDescription) }
            lock.withLock { result = outcome }
            save.completed(outcome)
        }
    }

    /// Makes the rows `entries`, in one transaction: deletes the ones gone and writes the ones new or changed, the
    /// last of the list first so that rows saved at the same time keep its order. On `queue`.
    private func store(_ entries: [PlaybackHistoryEntry], in database: Database) throws {
        let next = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var sequence = sequence
        do {
            let rows = try database.write { db -> [String: PlaybackHistoryEntry] in
                var rows: [String: PlaybackHistoryEntry]
                if let written {
                    rows = written
                } else {
                    // After a failed save: what the file holds now. Rows not in `entries` go, those this build can't
                    // read too.
                    try db.execute("DELETE FROM history WHERE id NOT IN (SELECT value FROM json_each(?))", [.text(Self.json(Array(next.keys)))])
                    rows = Dictionary(try Self.rows(db).map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { first, _ in first })
                    sequence = try db.scalar("SELECT MAX(seq) FROM history") ?? 0
                }
                for id in rows.keys where next[id] == nil {
                    try db.execute("DELETE FROM history WHERE id = ?", [.text(id)])
                    rows[id] = nil
                }
                let encoder = JSONEncoder()
                for entry in entries.reversed() where rows[entry.id] != entry {
                    sequence += 1
                    try db.execute("INSERT OR REPLACE INTO history(id, updated, seq, entry) VALUES (?, ?, ?, ?)",
                                   [.text(entry.id), .real(entry.updatedAt.timeIntervalSince1970), .init(sequence), .blob(try encoder.encode(entry))])
                    rows[entry.id] = entry
                }
                return rows
            }
            written = rows
            self.sequence = sequence
        } catch {
            // Rolled back: read the rows again before the next save.
            written = nil
            throw error
        }
    }

    private static func write(_ entries: [PlaybackHistoryEntry], to file: URL) throws {
        let data = try JSONEncoder().encode(entries)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    private static func json(_ ids: [String]) -> String {
        (try? JSONEncoder().encode(ids)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

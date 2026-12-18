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
    /// The largest old JSON file copied in (or read as the fallback): 200 entries with long names, headers and
    /// watched-episode lists pass the old 2 MiB, and a file over this is left as it is and said so (#7734).
    static let largestImport = 16 * 1024 * 1024
    /// Why the old JSON file couldn't be copied in, when it couldn't; the copy is not noted as done, so the
    /// next launch tries again. Set on `queue` in `load`, read after it returns.
    private(set) var importError: String?
    private enum ImportFailure: Error {
        case tooLarge(Int), unreadable(String)
        var message: String {
            switch self {
            case .tooLarge(let bytes): "the file is \(bytes) bytes, over the \(PlaybackHistoryPersistence.largestImport)-byte import limit"
            case .unreadable(let reason): reason
            }
        }
    }
    private init(file: URL, database: Database?) { self.file = file; self.database = database }

    /// An instance opened during an asynchronous save must see the newest in-process state.
    var latestEntries: [PlaybackHistoryEntry]? { lock.withLock { latest?.entries } }
    var latestRevision: UInt64 { lock.withLock { revision } }

    /// The history saved in `database`, newest first, after copying the JSON file's into it the first time it opens;
    /// nil without a database, or when it can't be read: then the caller reads the JSON file.
    func load() -> [PlaybackHistoryEntry]? {
        queue.sync {
            guard let database else { return nil }
            do {
                do {
                    try database.write { db in
                        try UserDatabase.importOnce("history", db) { try Self.importFile(file, db) }
                    }
                    importError = nil
                } catch let failure as ImportFailure {
                    // The old file stays as it is and the copy isn't noted as done (#7734); what is already
                    // in the database still opens, and new saves go there, never over the old file.
                    importError = failure.message
                    Diagnostics.shared.record(.error, "history", "old history file not imported: \(failure.message)")
                }
                let rows = try database.read { db in try Self.rows(db) }
                written = Dictionary(rows.map { ($0.entry.id, $0.entry) }, uniquingKeysWith: { first, _ in first })
                sequence = rows.map(\.seq).max() ?? 0
                return rows.map(\.entry)
            } catch {
                if importError != nil {
                    // Saving to the JSON file would write over the one that couldn't be imported.
                    Diagnostics.shared.record(.error, "history", "database read failed after the old file wasn't imported: \(error)")
                    return []
                }
                // The JSON file again, for reading and saving: its copy is older, but nothing is lost from now on.
                Diagnostics.shared.record(.error, "history", "database read failed, saving to the file: \(error)")
                self.database = nil
                return nil
            }
        }
    }

    /// The JSON file's entries as the history opened them (newest first, once each, no more than the limit).
    /// No file is nothing to copy; a file that is there but too large or unreadable throws, so the copy is
    /// neither half kept nor noted as done and the file is left as it is (#7734).
    private static func importFile(_ file: URL, _ db: Database.Connection) throws {
        let data: Data
        do { data = try Data(contentsOf: file) } catch {
            if (error as NSError).code == NSFileReadNoSuchFileError { return }
            throw ImportFailure.unreadable(error.localizedDescription)
        }
        guard data.count <= largestImport else { throw ImportFailure.tooLarge(data.count) }
        let decoded: [PlaybackHistoryEntry]
        do { decoded = try JSONDecoder().decode([PlaybackHistoryEntry].self, from: data) } catch {
            throw ImportFailure.unreadable(error.localizedDescription)
        }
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
                    try store(save.entries, in: database)
                } else {
                    let data = try JSONEncoder().encode(save.entries)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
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

    private static func json(_ ids: [String]) -> String {
        (try? JSONEncoder().encode(ids)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

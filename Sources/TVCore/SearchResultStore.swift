import Foundation

/// Search answers on disk (`Database`, in Caches): every source's first page as it arrives, and the later pages of
/// sources whose cards no longer fit in memory (`SearchModel`'s window). A search is one run; each `SearchModel`
/// keeps its last few complete runs for ten minutes (#4226), so searching the same words again answers from here, and
/// deletes its older runs when it starts a new search. Everything is deleted at launch.
///
/// Writes are queued (`append`, `finish`) and run off the caller's thread in order; reads wait for them.
public final class SearchResultStore: @unchecked Sendable {
    /// The app's store; nil if the file can't be created (searches then keep everything in memory, as before).
    public static let shared: SearchResultStore? = {
        // A file of this process's own: with one name for all, a second copy of the app (or a test run) deleted it under
        // the first, whose searches then failed to store anything.
        let url = Database.url(name: "SearchResults-\(ProcessInfo.processInfo.processIdentifier)", location: .caches)
        // A new launch never reads an old search: start empty.
        removeOld(in: url.deletingLastPathComponent())
        return try? SearchResultStore(url: url)
    }()

    /// Deletes the files earlier launches left, and the one name they all shared before; not a running copy's.
    static func removeOld(in folder: URL, isRunning: (Int32) -> Bool = SearchResultStore.isRunning) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("SearchResults") && name.hasSuffix(".sqlite") {
            let process = Int32(name.dropFirst("SearchResults-".count).dropLast(".sqlite".count))
            if let process, process != ProcessInfo.processInfo.processIdentifier, isRunning(process) { continue }
            Database.remove(folder.appendingPathComponent(name))
        }
    }
    /// Only a Mac runs two copies at once; elsewhere another process's number says nothing about ours.
    private static func isRunning(_ process: Int32) -> Bool {
        #if os(macOS)
        kill(process, 0) == 0 || errno == EPERM
        #else
        false
        #endif
    }

    /// What the file may hold across every run; older runs go first when it grows past it.
    static let fileLimit = 384 << 20

    public struct Answer: Sendable, Equatable {
        public let source: String
        public let error: String?
        public let pageCount: Int
    }

    private let database: Database
    private let lock = NSLock()
    /// Runs that a model shows now: never deleted to make room.
    private var current: [String: Int] = [:]

    public init(url: URL) throws {
        // Run ids are never reused (AUTOINCREMENT): a model holding a deleted run's id must not read a newer run.
        database = try Database(url: url, disposable: true, migrations: [Database.Migration(1, sql: """
            CREATE TABLE runs(id INTEGER PRIMARY KEY AUTOINCREMENT, owner TEXT NOT NULL, keyword TEXT NOT NULL, identity TEXT NOT NULL,
                created REAL NOT NULL, complete INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX runs_owner ON runs(owner, created);
            CREATE TABLE answers(run INTEGER NOT NULL REFERENCES runs(id) ON DELETE CASCADE, source TEXT NOT NULL,
                seq INTEGER NOT NULL, error TEXT, page_count INTEGER NOT NULL, PRIMARY KEY(run, source)) WITHOUT ROWID;
            CREATE TABLE videos(run INTEGER NOT NULL REFERENCES runs(id) ON DELETE CASCADE, source TEXT NOT NULL,
                page INTEGER NOT NULL, position INTEGER NOT NULL, payload BLOB NOT NULL,
                PRIMARY KEY(run, source, page, position)) WITHOUT ROWID;
            """)])
    }

    var url: URL { database.url }
    var usedBytes: Int { database.usedBytes }

    /// Starts a run for `owner` (one `SearchModel`) and deletes that owner's runs a repeated search can no longer
    /// use: older than `keepFor`, or past the newest `keeping`. Then makes the file fit `fileLimit`.
    public func begin(owner: String, keyword: String, identity: String, keeping: Int = 5, keepFor: TimeInterval = 600,
                      now: Date = Date()) -> Int? {
        let run = try? database.write { db -> Int in
            try db.execute("""
                DELETE FROM runs WHERE owner = ? AND (created < ? OR id NOT IN
                    (SELECT id FROM runs WHERE owner = ? AND complete = 1 ORDER BY created DESC LIMIT ?))
                """, [.text(owner), .real(now.timeIntervalSince1970 - keepFor), .text(owner), .init(keeping)])
            try db.execute("INSERT INTO runs(owner, keyword, identity, created) VALUES (?, ?, ?, ?)",
                           [.text(owner), .text(keyword), .text(identity), .real(now.timeIntervalSince1970)])
            return db.lastInsertRowID
        }
        lock.withLock { current[owner] = run }
        DispatchQueue.global(qos: .utility).async { [self] in
            if database.usedBytes > Self.fileLimit { shrink(to: Self.fileLimit) }
        }
        return run
    }

    /// Shows `run` again (a repeated search): it is the owner's current one.
    func resume(owner: String, run: Int) { lock.withLock { current[owner] = run } }

    /// Deletes the oldest runs nobody shows until the file's data fits `limit`.
    func shrink(to limit: Int) {
        let shown = lock.withLock { Array(current.values) }
        try? database.shrink(to: limit) { db in
            let marks = shown.map { _ in "?" }.joined(separator: ",")
            try db.execute("DELETE FROM runs WHERE id = (SELECT id FROM runs WHERE id NOT IN (\(marks.isEmpty ? "-1" : marks)) ORDER BY created LIMIT 1)",
                           shown.map { .init($0) })
            return db.changes > 0
        }
    }

    /// Queues one source's answer, or one more page of it: its cards in order. `answer` (the first page, or an error)
    /// also records the source as answered.
    public func append(run: Int, source: String, page: Int, videos: [Video], answer: (seq: Int, error: String?, pageCount: Int)? = nil) {
        database.writeLater { db in
            let encoder = JSONEncoder()
            let payloads = videos.compactMap { try? encoder.encode($0) }
            if let answer {
                try db.execute("INSERT OR REPLACE INTO answers(run, source, seq, error, page_count) VALUES (?, ?, ?, ?, ?)",
                               [.init(run), .text(source), .init(answer.seq), .init(answer.error), .init(answer.pageCount)])
            }
            // Rewriting a page replaces it whole: cards past the new page's end must not linger.
            try db.execute("DELETE FROM videos WHERE run = ? AND source = ? AND page = ?",
                           [.init(run), .text(source), .init(page)])
            for (position, payload) in payloads.enumerated() {
                try db.execute("INSERT OR REPLACE INTO videos(run, source, page, position, payload) VALUES (?, ?, ?, ?, ?)",
                               [.init(run), .text(source), .init(page), .init(position), .blob(payload)])
            }
        }
    }

    /// Queues: every source of the run answered and all of it is here, so a repeated search can use it.
    public func finish(run: Int) {
        database.writeLater { try $0.execute("UPDATE runs SET complete = 1 WHERE id = ?", [.init(run)]) }
    }

    /// A source's cards from page `from` through page `through`, in order.
    public func videos(run: Int, source: String, from page: Int = 1, through lastPage: Int = .max) -> [Video] {
        let decoder = JSONDecoder()
        return (try? database.read { db in
            try db.query("SELECT payload FROM videos WHERE run = ? AND source = ? AND page BETWEEN ? AND ? ORDER BY page, position",
                         [.init(run), .text(source), .init(page), .init(lastPage)]) { $0.data(0) }
        })?.compactMap { $0.flatMap { try? decoder.decode(Video.self, from: $0) } } ?? []
    }

    /// Queues: a source's cards past page `page` go. A repeated search starts again from the
    /// first page, so later pages an earlier search spilled must not come back as cards already
    /// read — the next page asked for would find nothing new and paging would stop there.
    func discardPages(run: Int, source: String, after page: Int) {
        database.writeLater { db in
            try db.execute("DELETE FROM videos WHERE run = ? AND source = ? AND page > ?",
                           [.init(run), .text(source), .init(page)])
        }
    }

    /// The owner's newest complete run for these words within `within` seconds, with its answers in arrival order.
    public func reusable(owner: String, keyword: String, identity: String, within: TimeInterval = 600,
                         now: Date = Date()) -> (run: Int, answers: [Answer])? {
        try? database.read { db -> (run: Int, answers: [Answer])? in
            guard let run = try db.scalar("""
                SELECT id FROM runs WHERE owner = ? AND keyword = ? AND identity = ? AND complete = 1 AND created >= ?
                ORDER BY created DESC LIMIT 1
                """, [.text(owner), .text(keyword), .text(identity), .real(now.timeIntervalSince1970 - within)]) else { return nil }
            let answers = try db.query("SELECT source, error, page_count FROM answers WHERE run = ? ORDER BY seq", [.init(run)]) {
                Answer(source: $0.string(0) ?? "", error: $0.string(1), pageCount: $0.int(2))
            }
            return (run, answers)
        } ?? nil
    }

    /// Deletes every run of `owner` (its search was cleared, or the model is gone).
    public func discard(owner: String) {
        lock.withLock { current[owner] = nil }
        database.writeLater { try $0.execute("DELETE FROM runs WHERE owner = ?", [.text(owner)]) }
    }

    /// How many runs and cards the file holds, for tests and diagnostics.
    func counts() -> (runs: Int, videos: Int) {
        (try? database.read { db in
            (try db.scalar("SELECT count(*) FROM runs") ?? 0, try db.scalar("SELECT count(*) FROM videos") ?? 0)
        }) ?? (0, 0)
    }
}

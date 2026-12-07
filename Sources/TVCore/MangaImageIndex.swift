import Foundation

/// The comic reader's reading cache (`MangaImages`: pages and covers, one file per image named by a hash, in Caches)
/// indexed in `LookupDatabase` (`manga_images`): each file's size and when it was last read. Trimming sums the index
/// instead of listing and measuring every file, and removes the least recently read first, so pages read again stay
/// while pages read once go. The files stay where they were; only the index is new.
///
/// A file the index doesn't know (written before it, or by an older build) is added when it is next read, and a sweep
/// at most once a week, before a trim, adds the others and drops rows whose file is gone. The sweep is noted in the
/// database, so a new database file sweeps at once. Without the database (it couldn't be opened) the cache trims as
/// before: by listing the folder, oldest written first.
final class MangaImageIndex: @unchecked Sendable {
    static let shared = MangaImageIndex(folder: MangaImages.folder, database: LookupDatabase.shared, limit: 1_000_000_000)

    let folder: URL
    let limit: Int64
    private let database: Database?
    static let sweepInterval: TimeInterval = 7 * 86400
    /// A trim every this many files written.
    static let trimEvery = 80

    private let lock = NSLock()
    /// When each file's last use was written this session: a page read again and again is written once a minute.
    private var renewed: [String: Date] = [:]
    private var writes = 0
    private var trimming = false

    init(folder: URL, database: Database?, limit: Int64) {
        self.folder = folder; self.database = database; self.limit = limit
    }

    func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// `name`'s file was written with `bytes`. Every `trimEvery` writes, a trim in the background.
    func stored(_ name: String, bytes: Int, now: Date = Date()) {
        let trims = lock.withLock { () -> Bool in
            renewed[name] = now
            writes += 1
            return writes % Self.trimEvery == 0
        }
        database?.writeLater { db in
            try db.execute("INSERT OR REPLACE INTO manga_images(name, bytes, used) VALUES (?, ?, ?)", [.text(name), .init(bytes), .real(now.timeIntervalSince1970)])
        }
        if trims { Task.detached(priority: .background) { [self] in trim() } }
    }

    /// `name`'s file was read: its last use, at most once a minute; a file the index didn't know joins it.
    func used(_ name: String, bytes: Int, now: Date = Date()) {
        guard let database, lock.withLock({ () -> Bool in
            if let last = renewed[name], now.timeIntervalSince(last) < 60, now >= last { return false }
            if renewed.count >= 4096 { renewed.removeAll(keepingCapacity: true) }
            renewed[name] = now
            return true
        }) else { return }
        database.writeLater { db in
            try db.execute("INSERT INTO manga_images(name, bytes, used) VALUES (?, ?, ?) ON CONFLICT(name) DO UPDATE SET used = excluded.used, bytes = excluded.bytes",
                           [.text(name), .init(bytes), .real(now.timeIntervalSince1970)])
        }
    }

    /// Least recently read first until the files take 80% of `limit`, once they take more than it. One sum over the
    /// index when they fit.
    func trim(now: Date = Date()) {
        guard lock.withLock({ () -> Bool in defer { trimming = true }; return !trimming }) else { return }
        defer { lock.withLock { trimming = false } }
        guard let database else { return Self.trimByListing(folder, limit: limit) }
        sweepIfDue(database, now: now)
        guard var total = try? database.read({ try $0.scalar("SELECT coalesce(sum(bytes), 0) FROM manga_images") ?? 0 }), Int64(total) > limit else { return }
        let goal = Int(limit * 8 / 10)
        while total > goal {
            guard let batch = try? database.read({ db in
                try db.query("SELECT name, bytes FROM manga_images ORDER BY used LIMIT 256") { ($0.string(0) ?? "", $0.int(1)) }
            }), !batch.isEmpty else { break }
            var gone: [String] = []
            for (name, bytes) in batch where total > goal {
                if !name.isEmpty { try? FileManager.default.removeItem(at: file(name)) }
                gone.append(name)
                total -= bytes
            }
            // Rows that can't be deleted would come back in the next batch: stop rather than go round.
            guard (try? database.write({ db -> Void in for name in gone { try db.execute("DELETE FROM manga_images WHERE name = ?", [.text(name)]) } })) != nil else { break }
        }
        database.reclaim()
    }

    private func sweepIfDue(_ database: Database, now: Date) {
        let last = (try? database.read { try $0.query("SELECT at FROM manga_image_sweeps WHERE id = 0") { $0.double(0) }.first }) ?? nil
        if let last, now.timeIntervalSince1970 - last < Self.sweepInterval, now.timeIntervalSince1970 >= last { return }
        sweep(database, now: now)
    }

    /// The folder against the index: a row for each file it doesn't list (last used when the file was written), and
    /// none for files that are gone.
    func sweep(_ database: Database, now: Date = Date()) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []).compactMap { url -> (String, Int, Double)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url.lastPathComponent, values.fileSize ?? 0, (values.contentModificationDate ?? .distantPast).timeIntervalSince1970)
        }
        _ = try? database.write { db in
            let known = Set(try db.query("SELECT name FROM manga_images") { $0.string(0) ?? "" })
            for (name, bytes, written) in files where !known.contains(name) {
                try db.execute("INSERT OR IGNORE INTO manga_images(name, bytes, used) VALUES (?, ?, ?)", [.text(name), .init(bytes), .real(written)])
            }
            let present = Set(files.map(\.0))
            for name in known where !present.contains(name) { try db.execute("DELETE FROM manga_images WHERE name = ?", [.text(name)]) }
            try db.execute("INSERT OR REPLACE INTO manga_image_sweeps(id, at) VALUES (0, ?)", [.real(now.timeIntervalSince1970)])
        }
    }

    /// Every file and the index's rows.
    func clear() {
        try? FileManager.default.removeItem(at: folder)
        lock.withLock { renewed = [:] }
        _ = try? database?.write { try $0.execute("DELETE FROM manga_images") }
    }

    /// Build 82's trim, without an index: lists and measures every file, oldest written first.
    static func trimByListing(_ folder: URL, limit: Int64) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var entries = files.compactMap { file -> (URL, Int64, Date)? in
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > limit * 8 / 10 {
            try? manager.removeItem(at: entry.0)
            total -= entry.1
        }
    }
}

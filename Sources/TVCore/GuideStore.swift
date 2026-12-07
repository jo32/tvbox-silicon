import CryptoKit
import Foundation

/// The live TV guides `ProgramGuides` loaded, kept in a SQLite file of their own in Caches (`Guides.sqlite`, next to
/// `LookupDatabase`'s), so that a relaunch reads them from disk instead of downloading and parsing an XMLTV file again
/// (up to 60 MB), or asking a per-channel (DIYP) server again for every day it already answered.
///
/// - XMLTV: a row per guide in `guides` (when it was loaded, its lookback and the channels it was asked for), and its
///   programmes per channel key and per exact id in `guide_channels`, the lists themselves once each in `guide_lists`.
///   A load reads only the channels asked for. It counts while it is as fresh as `ProgramGuides` keeps one in memory
///   (three hours) and covers the ask: the same channels or more, the same lookback or longer.
/// - DIYP: a row per address and day in `guide_days`. A day fetched after it ended doesn't change any more and is kept a
///   week, for catch-up; one fetched before it ended, three hours.
/// - Their own file: saving a big guide takes the connection for a while (half a second for 2,000 channels), and the
///   TMDB, Douban, poster and comic lookups in `LookupDatabase` don't wait behind it. Disposable: a file that can't be
///   opened is started afresh.
///
/// Rows are keyed by a SHA-256 of the address, the headers it is asked with (an account's token or cookie) and the
/// day: neither the headers nor the address, with its query, is written. Without the database (it couldn't be opened, a
/// read failed) `ProgramGuides` asks the network as it did before. Reads run on the caller's thread, `ProgramGuides`'
/// actor, never the main one; writes run later on the database's queue.
final class GuideStore: @unchecked Sendable {
    static let shared = GuideStore(database: sharedDatabase)

    /// The app's file, opened on first use; nil only when neither Caches nor the temporary folder can hold it.
    private static let sharedDatabase: Database? = open(url: Database.url(name: "Guides", location: .caches))
        ?? open(url: FileManager.default.temporaryDirectory.appending(path: "Guides-\(UUID().uuidString).sqlite"))

    static func open(url: URL) -> Database? {
        try? Database(url: url, disposable: true, migrations: migrations)
    }

    /// An XMLTV guide's programmes per channel key and exact id (`exact` = 1), each list once; per-channel (DIYP) days.
    /// Keys are hashes: no address or header is written.
    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE guides(id INTEGER PRIMARY KEY, key TEXT NOT NULL UNIQUE, saved REAL NOT NULL, lookback REAL NOT NULL, wanted BLOB NOT NULL);
        CREATE INDEX guides_saved ON guides(saved);
        CREATE TABLE guide_lists(guide INTEGER NOT NULL REFERENCES guides(id) ON DELETE CASCADE, list INTEGER NOT NULL,
                                 programmes BLOB NOT NULL, PRIMARY KEY(guide, list));
        CREATE TABLE guide_channels(guide INTEGER NOT NULL REFERENCES guides(id) ON DELETE CASCADE, exact INTEGER NOT NULL,
                                    name TEXT NOT NULL, list INTEGER NOT NULL, PRIMARY KEY(guide, exact, name)) WITHOUT ROWID;
        CREATE TABLE guide_days(key TEXT PRIMARY KEY, saved REAL NOT NULL, ended REAL NOT NULL, programmes BLOB NOT NULL);
        CREATE INDEX guide_days_saved ON guide_days(saved);
        CREATE TABLE guide_sweeps(id INTEGER PRIMARY KEY CHECK (id = 0), at REAL NOT NULL);
        """)]

    /// A guide read back from disk.
    struct Kept {
        let guide: ProgramGuide
        /// The channels it holds: those asked for.
        let wanted: Set<String>
        /// When it was downloaded.
        let at: Date
        let lookback: TimeInterval
        /// What was read from the database for it.
        let bytes: Int
    }

    let lifetime: TimeInterval
    /// How long a day fetched after it ended is kept.
    static let pastLifetime: TimeInterval = 7 * 86400
    static let guideLimit = 8
    static let dayLimit = 3000
    /// A sweep (expired rows out, tables capped) at most this often, noted in the database; and every `sweepEvery`
    /// rows written in a session.
    static let sweepInterval: TimeInterval = 6 * 3600
    static let sweepEvery = 100

    private let opener: @Sendable () -> Database?
    private let lock = NSLock()
    private var opened: Database??
    private var writes = 0
    /// One sweep at a time: one asked for while another runs waits for it.
    private let sweepLock = NSLock()

    /// `database` is opened on first use, off the main thread.
    init(database: @escaping @autoclosure @Sendable () -> Database?, lifetime: TimeInterval = 3 * 3600) {
        opener = database
        self.lifetime = lifetime
    }

    var database: Database? {
        lock.withLock {
            if let opened { return opened }
            let database = opener()
            opened = .some(database)
            return database
        }
    }

    /// The row key: a SHA-256 of the address, the headers by name and the day (with its time zone).
    static func key(_ url: URL, headers: [String: String], day: String = "") -> String {
        var text = url.absoluteString + "\u{0}" + day
        for name in headers.keys.sorted() { text += "\u{0}" + name + "\u{0}" + (headers[name] ?? "") }
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: XMLTV

    /// The guide kept for `url` asked with `headers`, with `wanted`'s channels, when it is fresh and covers `wanted`
    /// and `lookback`.
    func guide(_ url: URL, headers: [String: String], wanted: Set<String>, lookback: TimeInterval, now: Date = Date()) -> Kept? {
        guard let database else { return nil }
        let key = Self.key(url, headers: headers)
        let kept = try? database.read { db -> Kept? in
            guard let row = try db.query("SELECT id, saved, lookback, wanted FROM guides WHERE key = ?", [.text(key)], {
                ($0.int(0), $0.double(1), $0.double(2), $0.data(3) ?? Data())
            }).first else { return nil }
            let age = now.timeIntervalSince1970 - row.1
            guard age >= 0, age < lifetime, row.2 >= lookback else { return nil }
            var bytes = row.3.count
            // Each name ends in a zero byte.
            let stored = Set(row.3.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) })
            guard stored.isSuperset(of: wanted) else { return nil }
            var lists: [Int: [Programme]] = [:], schedules: [String: [Programme]] = [:], exact: [String: [Programme]] = [:]
            let names = try db.query("SELECT exact, name, list FROM guide_channels WHERE guide = ?", [.init(row.0)]) {
                ($0.int(0) != 0, $0.string(1) ?? "", $0.int(2))
            }
            for (isExact, name, list) in names {
                bytes += name.utf8.count + 2
                guard wanted.contains(name) else { continue }
                if lists[list] == nil {
                    guard let blob = try db.query("SELECT programmes FROM guide_lists WHERE guide = ? AND list = ?", [.init(row.0), .init(list)], { $0.data(0) }).first ?? nil,
                          let programmes = Self.decode(blob) else { return nil }
                    bytes += blob.count
                    lists[list] = programmes
                }
                if isExact { exact[name] = lists[list] } else { schedules[name] = lists[list] }
            }
            return Kept(guide: ProgramGuide(schedules: schedules, exact: exact), wanted: wanted,
                        at: Date(timeIntervalSince1970: row.1), lookback: row.2, bytes: bytes)
        }
        return kept ?? nil
    }

    /// Keeps a guide downloaded `at`, for `wanted` with `lookback`, in place of the one kept for the address; past
    /// `guideLimit` guides, the oldest go.
    func keep(_ guide: ProgramGuide, url: URL, headers: [String: String], wanted: Set<String>, at: Date, lookback: TimeInterval) {
        guard let database else { return }
        let key = Self.key(url, headers: headers)
        database.writeLater { db in
            // Channels that share a list (a key and its exact id, mostly) share one row of it.
            var numbers: [[Programme]: Int] = [:], lists: [[Programme]] = []
            func number(_ list: [Programme]) -> Int {
                if let known = numbers[list] { return known }
                numbers[list] = lists.count
                lists.append(list)
                return lists.count - 1
            }
            let channels = guide.schedules.map { (false, $0.key, number($0.value)) } + guide.exact.map { (true, $0.key, number($0.value)) }
            try db.execute("DELETE FROM guides WHERE key = ?", [.text(key)])
            try db.execute("INSERT INTO guides(key, saved, lookback, wanted) VALUES (?, ?, ?, ?)",
                           [.text(key), .real(at.timeIntervalSince1970), .real(lookback), .blob(Data(wanted.sorted().map { $0 + "\u{0}" }.joined().utf8))])
            let id = db.lastInsertRowID
            for (index, list) in lists.enumerated() {
                try db.execute("INSERT INTO guide_lists(guide, list, programmes) VALUES (?, ?, ?)", [.init(id), .init(index), .blob(Self.encode(list))])
            }
            for (isExact, name, list) in channels {
                try db.execute("INSERT INTO guide_channels(guide, exact, name, list) VALUES (?, ?, ?, ?)", [.init(id), .init(isExact), .text(name), .init(list)])
            }
            try LookupDatabase.cap("guides", by: "saved", to: Self.guideLimit, db)
        }
        wrote()
    }

    // MARK: DIYP

    /// The programmes kept for a per-channel address on `day` (with its time zone), asked with `headers`: within three
    /// hours of their fetch, or a week when the day had ended by then.
    func day(_ url: URL, headers: [String: String], day: String, now: Date = Date()) -> [Programme]? {
        guard let database else { return nil }
        let key = Self.key(url, headers: headers, day: day)
        guard let row = (try? database.read({ db in
            try db.query("SELECT saved, ended, programmes FROM guide_days WHERE key = ?", [.text(key)]) { ($0.double(0), $0.double(1), $0.data(2)) }.first
        })) ?? nil else { return nil }
        let age = now.timeIntervalSince1970 - row.0
        guard age >= 0, age < (row.0 >= row.1 ? Self.pastLifetime : lifetime), let blob = row.2 else { return nil }
        return Self.decode(blob)
    }

    /// Keeps the programmes a per-channel address gave for the day of `date` in `zone` (`day`), fetched `at`.
    func keep(day programmes: [Programme], url: URL, headers: [String: String], day: String, date: Date, zone: TimeZone, at: Date) {
        guard let database else { return }
        let key = Self.key(url, headers: headers, day: day)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.startOfDay(for: date)
        let ended = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        database.writeLater { db in
            try db.execute("INSERT OR REPLACE INTO guide_days(key, saved, ended, programmes) VALUES (?, ?, ?, ?)",
                           [.text(key), .real(at.timeIntervalSince1970), .real(ended.timeIntervalSince1970), .blob(Self.encode(programmes))])
        }
        wrote()
    }

    // MARK: Sweep

    /// The first write of a session and every `sweepEvery`th: a sweep in the background, when it is due.
    private func wrote() {
        guard lock.withLock({ () -> Bool in
            writes += 1
            return writes % Self.sweepEvery == 1
        }) else { return }
        Task.detached(priority: .background) { [self] in sweepIfDue() }
    }

    /// A sweep, when the last one is `sweepInterval` old (or none is noted) or a table is over its limit.
    func sweepIfDue(now: Date = Date()) {
        guard let database else { return }
        sweepLock.lock()
        defer { sweepLock.unlock() }
        let state = try? database.read { db in
            (try db.query("SELECT at FROM guide_sweeps WHERE id = 0") { $0.double(0) }.first,
             try db.scalar("SELECT count(*) FROM guide_days") ?? 0, try db.scalar("SELECT count(*) FROM guides") ?? 0)
        }
        guard let state else { return }
        if let last = state.0, now.timeIntervalSince1970 - last < Self.sweepInterval, now.timeIntervalSince1970 >= last,
           state.1 <= Self.dayLimit, state.2 <= Self.guideLimit { return }
        sweep(database, now: now)
    }

    /// Expired guides and days out, then the oldest past `guideLimit` and `dayLimit`; the freed pages go back.
    func sweep(_ database: Database, now: Date = Date()) {
        let time = now.timeIntervalSince1970
        _ = try? database.write { db in
            // Rows saved later than now come from a clock that was set back: they are dropped too.
            try db.execute("DELETE FROM guides WHERE saved < ? OR saved > ?", [.real(time - lifetime), .real(time + 60)])
            try db.execute("DELETE FROM guide_days WHERE saved < ? - CASE WHEN saved >= ended THEN ? ELSE ? END OR saved > ?",
                           [.real(time), .real(Self.pastLifetime), .real(lifetime), .real(time + 60)])
            try LookupDatabase.cap("guides", by: "saved", to: Self.guideLimit, db)
            try LookupDatabase.cap("guide_days", by: "saved", to: Self.dayLimit, db)
            try db.execute("INSERT OR REPLACE INTO guide_sweeps(id, at) VALUES (0, ?)", [.real(time)])
        }
        database.reclaim()
    }

    // MARK: Encoding

    /// Programmes as start and end (`Date`'s own seconds, 8 bytes each, so they come back exactly), then the title's
    /// length (4 bytes) and UTF-8.
    static func encode(_ list: [Programme]) -> Data {
        var data = Data()
        data.reserveCapacity(list.count * 48)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        for item in list {
            append(item.start.timeIntervalSinceReferenceDate.bitPattern)
            append(item.end.timeIntervalSinceReferenceDate.bitPattern)
            let title = Data(item.title.utf8)
            append(UInt32(title.count))
            data.append(title)
        }
        return data
    }

    /// `encode`'s programmes; nil when the bytes are cut short.
    static func decode(_ data: Data) -> [Programme]? {
        data.withUnsafeBytes { bytes -> [Programme]? in
            var list: [Programme] = [], offset = 0
            func read<T: FixedWidthInteger>(_: T.Type) -> T? {
                guard offset + MemoryLayout<T>.size <= bytes.count else { return nil }
                defer { offset += MemoryLayout<T>.size }
                return T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            while offset < bytes.count {
                guard let start = read(UInt64.self), let end = read(UInt64.self), let length = read(UInt32.self).map(Int.init),
                      offset + length <= bytes.count else { return nil }
                let title = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + length]), as: UTF8.self)
                offset += length
                list.append(Programme(title: title, start: Date(timeIntervalSinceReferenceDate: Double(bitPattern: start)),
                                      end: Date(timeIntervalSinceReferenceDate: Double(bitPattern: end))))
            }
            return list
        }
    }
}

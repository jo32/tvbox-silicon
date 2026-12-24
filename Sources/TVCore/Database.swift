import Foundation
import SQLite3

/// One SQLite file the app keeps for one purpose: the system's sqlite3, one connection, every call on one serial
/// queue. Open it once and keep it (`Database(name:location:migrations:)`), then run statements in `read` or `write`;
/// `write` is one transaction, rolled back if its body throws.
///
/// - Location: `.support` (Application Support, kept and never purged) for the viewer's own data; `.caches` for what
///   can be fetched or worked out again. A `.caches` file that can't be opened or migrated is deleted and started
///   afresh; a `.support` one throws instead.
/// - Migrations: numbered steps, applied in order once each, recorded in `PRAGMA user_version`.
/// - Size: `usedBytes` / `fileBytes`, and `shrink(to:deleting:)` deletes (oldest first, as its body decides) until
///   the data fits, then returns the freed pages to the system.
///
/// WAL journal, foreign keys on, `auto_vacuum = INCREMENTAL` for files it creates.
public final class Database: @unchecked Sendable {
    public enum Location: Sendable { case support, caches }

    public struct Migration: Sendable {
        public let version: Int
        public let apply: @Sendable (Connection) throws -> Void
        public init(_ version: Int, _ apply: @escaping @Sendable (Connection) throws -> Void) { self.version = version; self.apply = apply }
        /// A migration that runs SQL (one or more statements).
        public init(_ version: Int, sql: String) { self.init(version) { try $0.execute(sql) } }
    }

    public struct Failure: Error, CustomStringConvertible {
        public let code: Int32
        public let message: String
        /// SQLite's extended code for an I/O error; 0 for the rest.
        var extended: Int32 = 0
        public var description: String { "SQLite \(code): \(message)" }
    }

    /// A value bound to a statement's `?` or read from a column.
    public enum Value: Sendable, Equatable, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByFloatLiteral, ExpressibleByNilLiteral {
        case null, integer(Int64), real(Double), text(String), blob(Data)
        public init(integerLiteral value: Int) { self = .integer(Int64(value)) }
        public init(stringLiteral value: String) { self = .text(value) }
        public init(floatLiteral value: Double) { self = .real(value) }
        public init(nilLiteral: ()) { self = .null }
        public init(_ value: Int) { self = .integer(Int64(value)) }
        public init(_ value: String?) { self = value.map(Value.text) ?? .null }
        public init(_ value: Data) { self = .blob(value) }
        public init(_ value: Double) { self = .real(value) }
        public init(_ value: Bool) { self = .integer(value ? 1 : 0) }
    }

    /// The current row of a query, valid only inside the closure it is handed to.
    public struct Row {
        fileprivate let statement: OpaquePointer
        public var count: Int { Int(sqlite3_column_count(statement)) }
        public func isNull(_ column: Int) -> Bool { sqlite3_column_type(statement, Int32(column)) == SQLITE_NULL }
        public func int(_ column: Int) -> Int { Int(sqlite3_column_int64(statement, Int32(column))) }
        public func double(_ column: Int) -> Double { sqlite3_column_double(statement, Int32(column)) }
        public func string(_ column: Int) -> String? {
            guard let text = sqlite3_column_text(statement, Int32(column)) else { return nil }
            return String(cString: text)
        }
        public func data(_ column: Int) -> Data? {
            guard !isNull(column) else { return nil }
            let length = Int(sqlite3_column_bytes(statement, Int32(column)))
            guard length > 0, let bytes = sqlite3_column_blob(statement, Int32(column)) else { return Data() }
            return Data(bytes: bytes, count: length)
        }
    }

    /// The open connection, handed to `read`, `write` and migrations; never kept outside them.
    public final class Connection {
        fileprivate let handle: OpaquePointer
        /// Prepared statements by SQL text, reused: a statement is compiled once per connection.
        private var statements: [String: OpaquePointer] = [:]
        fileprivate init(handle: OpaquePointer) { self.handle = handle }
        deinit { for statement in statements.values { sqlite3_finalize(statement) } }

        /// An I/O error says which operation failed and why: "disk I/O error" alone, 377 times on 7 installs of build 98,
        /// didn't tell a full disk from a locked or lost file.
        fileprivate func failure(_ code: Int32) -> Failure {
            let message = String(cString: sqlite3_errmsg(handle))
            guard code & 0xFF == SQLITE_IOERR else { return Failure(code: code, message: message) }
            let extended = sqlite3_extended_errcode(handle)
            return Failure(code: code, message: "\(message) extended=\(extended) errno=\(sqlite3_system_errno(handle))", extended: extended)
        }

        /// Runs SQL without results; several statements separated by `;` when nothing is bound.
        public func execute(_ sql: String, _ bindings: [Value] = []) throws {
            if bindings.isEmpty, sql.contains(";") {
                let code = sqlite3_exec(handle, sql, nil, nil, nil)
                guard code == SQLITE_OK else { throw failure(code) }
                return
            }
            try run(sql, bindings) { _ in }
        }

        /// Runs a query and maps each row.
        public func query<T>(_ sql: String, _ bindings: [Value] = [], _ map: (Row) throws -> T) throws -> [T] {
            var rows: [T] = []
            try run(sql, bindings) { rows.append(try map($0)) }
            return rows
        }

        /// The first column of the first row, or nil when there is none.
        public func scalar(_ sql: String, _ bindings: [Value] = []) throws -> Int? {
            var value: Int?
            try run(sql, bindings) { row in if value == nil, !row.isNull(0) { value = row.int(0) } }
            return value
        }

        /// Rows changed by the last insert, update or delete.
        public var changes: Int { Int(sqlite3_changes(handle)) }
        public var lastInsertRowID: Int { Int(sqlite3_last_insert_rowid(handle)) }

        private func run(_ sql: String, _ bindings: [Value], _ row: (Row) throws -> Void) throws {
            let statement = try prepare(sql)
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            for (index, value) in bindings.enumerated() {
                let position = Int32(index + 1)
                let code: Int32 = switch value {
                case .null: sqlite3_bind_null(statement, position)
                case .integer(let number): sqlite3_bind_int64(statement, position, number)
                case .real(let number): sqlite3_bind_double(statement, position, number)
                case .text(let text): sqlite3_bind_text(statement, position, text, -1, transient)
                case .blob(let data): data.withUnsafeBytes { sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), transient) }
                }
                guard code == SQLITE_OK else { throw failure(code) }
            }
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { return }
                guard code == SQLITE_ROW else { throw failure(code) }
                try row(Row(statement: statement))
            }
        }

        private func prepare(_ sql: String) throws -> OpaquePointer {
            if let statement = statements[sql] { return statement }
            var statement: OpaquePointer?
            let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
            guard code == SQLITE_OK, let statement else { throw failure(code) }
            statements[sql] = statement
            return statement
        }
    }

    public let url: URL
    private let queue: DispatchQueue
    /// Replaced on `queue` when a `.caches` file went away under it (`reopen`); nil only while it can't be opened again.
    private var connection: Connection?
    private let disposable: Bool
    private let migrations: [Migration]

    /// `<Application Support or Caches>/com.tvbox.yingxia/Databases/<name>.sqlite`.
    public static func url(name: String, location: Location) -> URL {
        let directory: FileManager.SearchPathDirectory = location == .support ? .applicationSupportDirectory : .cachesDirectory
        return FileManager.default.urls(for: directory, in: .userDomainMask)[0]
            .appendingPathComponent("com.tvbox.yingxia/Databases", isDirectory: true).appendingPathComponent(name + ".sqlite")
    }

    public convenience init(name: String, location: Location, migrations: [Migration]) throws {
        try self.init(url: Self.url(name: name, location: location), disposable: location == .caches, migrations: migrations)
    }

    /// `disposable`: a file that fails to open or migrate is deleted and created again.
    public init(url: URL, disposable: Bool, migrations: [Migration]) throws {
        self.url = url; self.disposable = disposable; self.migrations = migrations
        queue = DispatchQueue(label: "Database " + url.lastPathComponent, qos: .utility)
        connection = try Self.open(url, disposable: disposable, migrations: migrations)
    }

    deinit { if let connection { sqlite3_close_v2(connection.handle) } }

    /// Creates the folder if need be; a `disposable` file that fails to open or migrate is deleted and created again.
    private static func open(_ url: URL, disposable: Bool, migrations: [Migration]) throws -> Connection {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            return try open(url, migrations: migrations)
        } catch where disposable {
            remove(url)
            return try open(url, migrations: migrations)
        }
    }

    private static func open(_ url: URL, migrations: [Migration]) throws -> Connection {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(handle)
            throw Failure(code: code, message: message)
        }
        let connection = Connection(handle: handle)
        do {
            sqlite3_busy_timeout(handle, 2000)
            // Set before the first table: only a new file takes it.
            try connection.execute("PRAGMA auto_vacuum = INCREMENTAL")
            _ = try connection.query("PRAGMA journal_mode = WAL") { $0.string(0) }
            try connection.execute("PRAGMA foreign_keys = ON")
            try connection.execute("PRAGMA synchronous = NORMAL")
            let current = try connection.scalar("PRAGMA user_version") ?? 0
            for migration in migrations.sorted(by: { $0.version < $1.version }) where migration.version > current {
                try connection.execute("BEGIN IMMEDIATE")
                do {
                    try migration.apply(connection)
                    try connection.execute("PRAGMA user_version = \(migration.version)")
                    try connection.execute("COMMIT")
                } catch {
                    try? connection.execute("ROLLBACK")
                    throw error
                }
            }
        } catch {
            _ = withExtendedLifetime(connection) { sqlite3_close_v2(handle) }
            throw error
        }
        return connection
    }

    /// Deletes a database file with its WAL and shared-memory files. Only for a database nobody has open.
    public static func remove(_ url: URL) {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    }

    /// Runs `body` on the database's queue, outside any transaction.
    public func read<T>(_ body: (Connection) throws -> T) throws -> T {
        try queue.sync {
            do { return try body(current()) } catch { reopen(after: error); throw error }
        }
    }

    /// Runs `body` in one transaction on the database's queue: committed when it returns, rolled back if it throws.
    public func write<T>(_ body: (Connection) throws -> T) throws -> T {
        try queue.sync { try transaction(body) }
    }

    /// On `queue`. The connection, opened now if the last `reopen` couldn't.
    private func current() throws -> Connection {
        if let connection { return connection }
        let fresh = try Self.open(url, disposable: disposable, migrations: migrations)
        connection = fresh
        return fresh
    }

    /// On `queue`.
    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        do { try current().execute("BEGIN IMMEDIATE") } catch {
            // Nothing of `body` ran yet, so it can run on the new file.
            guard reopen(after: error) else { throw error }
            try current().execute("BEGIN IMMEDIATE")
        }
        do {
            let value = try body(current())
            try current().execute("COMMIT")
            return value
        } catch {
            try? connection?.execute("ROLLBACK")
            reopen(after: error)
            throw error
        }
    }

    /// On `queue`. Opens a `.caches` database again when its file was deleted while open (the system clearing Caches,
    /// another copy of the app): Apple's SQLite then refuses the old connection for good, so every write failed until
    /// the next launch ("disk I/O error", 377 times on 7 installs of build 98). The viewer's own data is never
    /// started afresh here.
    ///
    /// The old connection is closed first. SQLite shares what it knows of a file among a process's connections, so with
    /// only the log or the shared memory deleted (or the file but not those), a new one opened beside the old was refused
    /// as well, each time (builds 101 and 102).
    @discardableResult private func reopen(after error: Error) -> Bool {
        guard disposable, (error as? Failure)?.extended == Self.fileLost, let lost = connection else { return false }
        sqlite3_close_v2(lost.handle)
        connection = nil
        Diagnostics.shared.record(.info, "database", "\(url.lastPathComponent) opens again: its file was deleted while in use")
        return true
    }
    /// SQLITE_IOERR_VNODE, which the Swift overlay doesn't export.
    private static let fileLost: Int32 = SQLITE_IOERR | (27 << 8)

    /// Queues a `write` to run after those already queued, off the caller's thread. A failure is logged and rolled
    /// back, and `failed` told (on the database's queue); later reads see it once it ran (they wait on the same queue).
    public func writeLater(_ body: @escaping @Sendable (Connection) throws -> Void, failed: (@Sendable (Error) -> Void)? = nil) {
        queue.async { [self] in
            do { try transaction(body) } catch {
                Diagnostics.shared.record(.error, "database", "\(url.lastPathComponent) write failed: \(error)")
                failed?(error)
            }
        }
    }

    /// Bytes the data takes: pages in use, without the free list.
    public var usedBytes: Int {
        (try? read { connection in
            let size = try connection.scalar("PRAGMA page_size") ?? 4096
            return ((try connection.scalar("PRAGMA page_count") ?? 0) - (try connection.scalar("PRAGMA freelist_count") ?? 0)) * size
        }) ?? 0
    }

    /// Bytes on disk: the file and its write-ahead log.
    public var fileBytes: Int {
        ["", "-wal"].reduce(0) { total, suffix in
            total + ((try? FileManager.default.attributesOfItem(atPath: url.path + suffix)[.size] as? Int) ?? 0)
        }
    }

    /// Deletes until the data fits in `limit` bytes: `deleting` removes one batch (the oldest, say) per call and
    /// returns false when it has nothing left to remove. Then hands the freed pages back to the system.
    public func shrink(to limit: Int, deleting: (Connection) throws -> Bool) throws {
        var removed = false
        while usedBytes > limit {
            guard try write(deleting) else { break }
            removed = true
        }
        if removed { reclaim() }
    }

    /// Returns free pages to the system and empties the write-ahead log.
    public func reclaim() {
        _ = try? read { connection in
            try connection.execute("PRAGMA incremental_vacuum")
            _ = try connection.query("PRAGMA wal_checkpoint(TRUNCATE)") { $0.int(0) }
        }
    }
}

/// SQLite copies bound text and blobs before `sqlite3_bind_*` returns.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

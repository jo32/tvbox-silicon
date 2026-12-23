import Foundation
import Testing
@testable import TVCore

private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("database-test-\(UUID().uuidString)/test.sqlite")
}

private let schema = [Database.Migration(1, sql: "CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT, size REAL, data BLOB)")]

@Test func databaseMigratesOnceAndKeepsItsVersion() throws {
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    do {
        let database = try Database(url: url, disposable: false, migrations: schema)
        try database.write { try $0.execute("INSERT INTO items(name) VALUES (?)", ["one"]) }
    }
    // Reopened with one more step: only the new one runs, and the data stays.
    let database = try Database(url: url, disposable: false, migrations: schema + [Database.Migration(2, sql: "ALTER TABLE items ADD COLUMN extra TEXT; CREATE INDEX items_name ON items(name)")])
    #expect(try database.read { try $0.scalar("PRAGMA user_version") } == 2)
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM items") } == 1)
    #expect(try database.read { try $0.query("PRAGMA journal_mode") { $0.string(0) } } == ["wal"])
}

@Test func databaseBindsAndReadsEveryKindOfValue() throws {
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    let database = try Database(url: url, disposable: false, migrations: schema)
    let blob = Data([0, 1, 2, 255])
    try database.write { try $0.execute("INSERT INTO items(id, name, size, data) VALUES (?, ?, ?, ?)", [7, "名字 😀", 2.5, .blob(blob)]) }
    try database.write { try $0.execute("INSERT INTO items(id, name, size, data) VALUES (?, ?, ?, ?)", [8, nil, nil, nil]) }
    let rows = try database.read { try $0.query("SELECT id, name, size, data FROM items ORDER BY id") { ($0.int(0), $0.string(1), $0.double(2), $0.data(3), $0.isNull(1)) } }
    #expect(rows.count == 2)
    #expect(rows[0].0 == 7 && rows[0].1 == "名字 😀" && rows[0].2 == 2.5 && rows[0].3 == blob && !rows[0].4)
    #expect(rows[1].1 == nil && rows[1].3 == nil && rows[1].4)
}

@Test func databaseWriteRollsBackWhenItsBodyThrows() throws {
    struct Stop: Error {}
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    let database = try Database(url: url, disposable: false, migrations: schema)
    #expect(throws: Stop.self) {
        try database.write { db in
            try db.execute("INSERT INTO items(name) VALUES ('kept?')")
            throw Stop()
        }
    }
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM items") } == 0)
    // A failed statement throws with SQLite's message and leaves the connection usable.
    #expect(throws: Database.Failure.self) { try database.write { try $0.execute("INSERT INTO missing VALUES (1)") } }
    try database.write { try $0.execute("INSERT INTO items(name) VALUES ('after')") }
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM items") } == 1)
}

@Test func queuedWritesRunInOrderBeforeLaterReads() throws {
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    let database = try Database(url: url, disposable: false, migrations: schema)
    for index in 0..<50 { database.writeLater { try $0.execute("INSERT INTO items(id) VALUES (?)", [.init(index)]) } }
    #expect(try database.read { try $0.query("SELECT id FROM items ORDER BY rowid") { $0.int(0) } } == Array(0..<50))
}

@Test func aDisposableDatabaseThatCannotOpenStartsAfresh() throws {
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 8192).write(to: url)
    // Kept data is never deleted to recover: the caller decides.
    #expect(throws: (any Error).self) { _ = try Database(url: url, disposable: false, migrations: schema) }
    let database = try Database(url: url, disposable: true, migrations: schema)
    #expect(try database.read { try $0.scalar("SELECT count(*) FROM items") } == 0)
}

@Test func shrinkDeletesOldestRowsUntilTheDataFits() throws {
    let url = temporaryDatabaseURL()
    defer { Database.remove(url) }
    let database = try Database(url: url, disposable: false, migrations: schema)
    try database.write { db in
        for index in 0..<200 { try db.execute("INSERT INTO items(id, data) VALUES (?, ?)", [.init(index), .blob(Data(count: 16_384))]) }
    }
    #expect(database.usedBytes > 3 << 20)
    try database.shrink(to: 1 << 20) { db in
        try db.execute("DELETE FROM items WHERE id IN (SELECT id FROM items ORDER BY id LIMIT 10)")
        return db.changes > 0
    }
    #expect(database.usedBytes <= 1 << 20)
    let left = try database.read { try $0.query("SELECT id FROM items ORDER BY id") { $0.int(0) } }
    #expect(!left.isEmpty && left.last == 199 && left.first! > 0)
    // The freed pages went back: the file shrank too.
    #expect(database.fileBytes < 2 << 20)
}

/// The system clears Caches, or another copy of the app starts, while the file is open: Apple's SQLite refuses the old
/// connection from then on ("disk I/O error", extended 6922).
@Test(.timeLimit(.minutes(1))) func databaseOpensAgainWhenItsFileIsDeletedWhileInUse() async throws {
    func survives(disposable: Bool) async throws -> Bool {
        let url = temporaryDatabaseURL()
        defer { Database.remove(url) }
        let database = try Database(url: url, disposable: disposable, migrations: schema)
        try database.write { try $0.execute("INSERT INTO items(name) VALUES (?)", ["old"]) }
        Database.remove(url)
        // SQLite hears of the deletion a moment later; a write then either fails for good or lands in a new file.
        for _ in 0..<40 {
            let wrote = (try? database.write { try $0.execute("INSERT INTO items(name) VALUES (?)", ["new"]) }) != nil
            if !wrote { return false }
            if FileManager.default.fileExists(atPath: url.path) {
                return try database.read { try $0.query("SELECT name FROM items") { $0.string(0) } } == ["new"]
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
    #expect(try await survives(disposable: true))
    // The viewer's own data is never started afresh.
    #expect(try await !survives(disposable: false))
}

/// Whatever part of a cache database goes (one of its three files, or the whole folder), it works again at once. With only
/// the log or the shared memory gone, or the file but not those, opening it again was refused for good (builds 101 and 102).
@Test(.timeLimit(.minutes(1)), arguments: [[""], ["-wal"], ["-shm"], ["-wal", "-shm"], ["", "-wal"], ["", "-shm"], ["", "-wal", "-shm"], nil])
func databaseWorksAgainWhateverPartOfItWasDeleted(_ lost: [String]?) async throws {
    let url = temporaryDatabaseURL(), folder = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try Database(url: url, disposable: true, migrations: schema)
    try database.write { try $0.execute("INSERT INTO items(name) VALUES (?)", ["old"]) }
    if let lost { for suffix in lost { try FileManager.default.removeItem(atPath: url.path + suffix) } }
    else { try FileManager.default.removeItem(at: folder) }
    // SQLite hears of the deletion a moment later: a call before that may still use the lost file.
    var failures = 0
    for _ in 0..<10 {
        try await Task.sleep(for: .milliseconds(30))
        do {
            _ = try database.read { try $0.scalar("SELECT COUNT(*) FROM items") }
            try database.write { try $0.execute("INSERT INTO items(name) VALUES (?)", ["new"]) }
        } catch { failures += 1 }
    }
    // The call that finds out may fail; those after it don't.
    #expect(failures <= 1)
    #expect(try database.read { try $0.scalar("SELECT COUNT(*) FROM items WHERE name = 'new'") } ?? 0 >= 9)
    #expect(FileManager.default.fileExists(atPath: url.path))
}

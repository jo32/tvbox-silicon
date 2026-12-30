import Foundation

/// The lists the download libraries keep of their files: episodes (`DownloadLibrary`), songs and the albums they came
/// from (`MusicDownloadLibrary`), comic chapters and comics (`ComicDownloadLibrary`). Rows of `Index.sqlite` in each
/// library's own folder, beside the files they describe, so the two go together (on Apple TV the system may clear
/// both). One row per item: a save writes the items that changed, the one or two downloading while progress ticks,
/// off the main actor, instead of encoding every item into a JSON file. Lists saved together (a comic's chapters and
/// the comic) are one transaction, so they can't disagree after a crash.
///
/// Moving in as `UserDatabase`'s stores do: each JSON list is copied once, in the transaction that first reads the
/// file, and left as it is for a release; a file that can't be opened leaves the library on its JSON files. Only the
/// list moves: every download's own folder (its media, `plan.json`, segments) stays as it was.
enum DownloadIndex {
    static let fileName = "Index.sqlite"

    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE imported(store TEXT PRIMARY KEY, date REAL NOT NULL);
        CREATE TABLE items(list TEXT NOT NULL, id TEXT NOT NULL, ord INTEGER NOT NULL, item BLOB NOT NULL, PRIMARY KEY(list, id));
        """)]

    static func url(root: URL) -> URL { root.appending(path: fileName) }

    /// The library's file, shared by whoever reads it; nil when it can't be opened.
    static func open(root: URL) -> Database? { UserDatabase.open(url(root: root), migrations: migrations) }

    /// `database` while its file is there. When it is gone with its folder (deleted in Finder, cleared by the system on
    /// Apple TV, or the library's own Remove All) a new file, which the next save writes whole: what the library holds
    /// is what there is. Nil without one: the library saves its JSON files.
    static func current(_ database: inout Database?, root: URL, lists: [any Resettable]) -> Database? {
        guard let open = database else { return nil }
        if FileManager.default.fileExists(atPath: open.url.path) { return open }
        database = nil
        guard let fresh = Self.open(root: root) else { return nil }
        do {
            // Nothing to copy: what the library holds is newer than any JSON file left.
            try fresh.write { db -> Void in for list in lists { try UserDatabase.importOnce(list.name, db) {} } }
        } catch { return nil }
        for list in lists { list.reset() }
        database = fresh
        return fresh
    }

    /// Writes `changes` (of one or more lists) in one transaction, after the writes queued before and before any
    /// read that comes later. A save that fails is rolled back and its lists written whole the next time.
    static func write(_ changes: [Changes], to database: Database) {
        let changes = changes.filter { !$0.isEmpty }
        guard !changes.isEmpty else { return }
        database.writeLater({ db in for change in changes { try change.apply(db) } }, failed: { _ in for change in changes { change.failed() } })
    }

    /// What one save writes of a list.
    struct Changes: Sendable {
        let list: String
        /// Deletes the list's rows first: after a failed save, when what the file holds isn't known.
        var whole = false
        var upserts: [(id: String, ord: Int, item: Data)] = []
        var deletes: [String] = []
        let failed: @Sendable () -> Void
        var isEmpty: Bool { !whole && upserts.isEmpty && deletes.isEmpty }

        func apply(_ db: Database.Connection) throws {
            if whole { try db.execute("DELETE FROM items WHERE list = ?", [.text(list)]) }
            for id in deletes { try db.execute("DELETE FROM items WHERE list = ? AND id = ?", [.text(list), .text(id)]) }
            for row in upserts {
                try db.execute("INSERT OR REPLACE INTO items(list, id, ord, item) VALUES (?, ?, ?, ?)",
                               [.text(list), .text(row.id), .init(row.ord), .blob(row.item)])
            }
        }
    }

    protocol Resettable: AnyObject {
        var name: String { get }
        func reset()
    }

    /// One list's rows as last saved, so a save writes only what changed. Owned by its library, on the main actor;
    /// only `stale` is set from the database's queue.
    final class List<Item: Codable & Equatable & Sendable>: Resettable, @unchecked Sendable {
        let name: String
        private let id: (Item) -> String
        private var written: [String: (ord: Int, item: Item)] = [:]
        private let lock = NSLock()
        private var stale = false

        init(_ name: String, id: @escaping (Item) -> String) { self.name = name; self.id = id }

        /// The list as saved, in its order, after copying the JSON file's (`file`) the first time. A row this build
        /// can't read is left out, and goes at the next save.
        func load(_ db: Database.Connection, importing file: URL) throws -> [Item] {
            try load(db, importing: {
                guard let data = try? Data(contentsOf: file), let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
                return items
            })
        }

        /// The same, copying what `legacy` kept before (a store whose old copy is not a JSON file: `Favorites`'
        /// defaults keys). `legacy` throwing leaves the copy unnoted, so it is tried again at the next launch.
        func load(_ db: Database.Connection, importing legacy: () throws -> [Item]) throws -> [Item] {
            try UserDatabase.importOnce(name, db) {
                var seen = Set<String>()
                let encoder = JSONEncoder()
                for (ord, item) in try legacy().enumerated() where seen.insert(id(item)).inserted {
                    try db.execute("INSERT OR REPLACE INTO items(list, id, ord, item) VALUES (?, ?, ?, ?)",
                                   [.text(name), .text(id(item)), .init(ord), .blob(try encoder.encode(item))])
                }
            }
            let decoder = JSONDecoder()
            let rows = try db.query("SELECT ord, item FROM items WHERE list = ? ORDER BY ord", [.text(name)]) { row in
                row.data(1).flatMap { try? decoder.decode(Item.self, from: $0) }.map { (ord: row.int(0), item: $0) }
            }.compactMap { $0 }
            written = Dictionary(rows.map { (id($0.item), $0) }, uniquingKeysWith: { first, _ in first })
            // Rows it couldn't read: written whole at the next save, so they don't linger.
            let all = try db.scalar("SELECT count(*) FROM items WHERE list = ?", [.text(name)]) ?? 0
            lock.withLock { stale = all != written.count }
            return rows.map(\.item)
        }

        /// Forgets what was saved: the file is new, so the next save writes the whole list.
        func reset() { written = [:]; lock.withLock { stale = false } }

        /// What turns the saved rows into `items`, now taken as saved. An item keeps its place number while that is
        /// still between its neighbours'; a new or moved one gets the next free number after the one before it (or
        /// before the first), so moving one item writes that item, not the ones it passed.
        func changes(_ items: [Item]) -> Changes {
            let whole = lock.withLock { () -> Bool in defer { stale = false }; return stale }
            if whole { written = [:] }
            var changes = Changes(list: name, whole: whole, failed: { [weak self] in self?.markStale() })
            let encoder = JSONEncoder()
            var next: [String: (ord: Int, item: Item)] = [:]
            var previous: Int?
            let first = (written.values.map(\.ord).min() ?? 1) - 1
            let olds = items.map { written[id($0)]?.ord }
            for (position, item) in items.enumerated() {
                let key = id(item)
                guard next[key] == nil else { continue }
                let old = written[key]
                // The next item's number, when it can keep it: this one must stay below it.
                let following = position + 1 < olds.count ? olds[position + 1].flatMap { ord in previous.map { ord > $0 } ?? true ? ord : nil } : nil
                let ord: Int
                if let old, previous.map({ old.ord > $0 }) ?? true, following.map({ old.ord < $0 }) ?? true { ord = old.ord }
                else { ord = previous.map { $0 + 1 } ?? min(first, (following ?? first + 1) - 1) }
                previous = ord
                next[key] = (ord, item)
                guard old?.ord != ord || old?.item != item, let data = try? encoder.encode(item) else { continue }
                changes.upserts.append((key, ord, data))
            }
            if !whole { changes.deletes = written.keys.filter { next[$0] == nil } }
            written = next
            return changes
        }

        private func markStale() { lock.withLock { stale = true } }
    }
}

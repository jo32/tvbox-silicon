import Foundation
import os

/// A saved list this build can't decode — truncated by a crash, or written by a newer build — set aside under a
/// `.corrupt-` name instead of being read as an empty list and then overwritten by one. The bytes stay where the
/// list lived, for a later build (or the viewer) to recover; nothing here deletes them.
public enum DamagedFile {
    /// `file` renamed beside itself as `<name>.corrupt-<seconds>` (`-2`, `-3`… when that name is taken); nil when
    /// the rename fails, leaving the file where it was.
    @discardableResult
    public static func setAside(_ file: URL) -> URL? {
        let files = FileManager.default
        guard files.fileExists(atPath: file.path) else { return nil }
        let target = freeName(beside: file, stem: file.lastPathComponent)
        do { try files.moveItem(at: file, to: target); return target } catch { return nil }
    }

    /// `data` written beside where its list lives, as `<name>.corrupt-<seconds>`: for bytes that were never a file
    /// of their own (a defaults value, rows of a database). The same bytes already set aside are kept once, so
    /// a list that stays damaged does not leave another copy at every launch. Nil when the write fails.
    @discardableResult
    public static func preserve(_ data: Data, as name: String, in folder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for existing in names where existing.hasPrefix(name + ".corrupt-") {
            let kept = folder.appending(path: existing)
            if (try? Data(contentsOf: kept)) == data { return kept }
        }
        let target = freeName(beside: folder.appending(path: name), stem: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
            return target
        } catch { return nil }
    }

    /// The same, for a list that lived only in user defaults and has no folder of its own: kept with the app's
    /// other saved files (Caches on Apple TV, which has no persistent Application Support).
    @discardableResult
    public static func preserve(_ data: Data, as name: String) -> URL? { preserve(data, as: name, in: folder) }

    static var folder: URL {
        #if os(tvOS)
        let root = URL.cachesDirectory
        #else
        let root = URL.applicationSupportDirectory
        #endif
        return root.appending(path: "com.tvbox.yingxia/DamagedLists", directoryHint: .isDirectory)
    }

    /// Whether a `.corrupt-` copy of `file` (or of a list named `stem`) sits beside it: the list was damaged once
    /// and its recovery copy is still there, so an empty list must not be treated as the whole truth.
    public static func exists(beside file: URL, stem: String? = nil) -> Bool {
        let prefix = (stem ?? file.lastPathComponent) + ".corrupt-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)) ?? []
        return names.contains { $0.hasPrefix(prefix) }
    }

    /// A saved list read from `file`: nil when there is none, and also when this build can't decode it. Then its
    /// bytes are kept beside it first (`keep`), so the next save can't be what loses them.
    public static func list<Value: Decodable>(_ type: Value.Type, from file: URL, kind: String? = nil) -> Value? {
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        if let saved = try? JSONDecoder().decode(type, from: data) { return saved }
        keep(data, of: file, kind: kind)
        return nil
    }

    /// Copies a damaged list's bytes beside it. The list itself stays until something is saved over it, so a newer
    /// build that can read it still finds it. `kind` is its iCloud kind, if it has one (`damaged`).
    public static func keep(_ data: Data, of file: URL, kind: String? = nil) {
        preserve(data, as: file.lastPathComponent, in: file.deletingLastPathComponent())
        Diagnostics.shared.record(.warning, "storage", "\(file.lastPathComponent) can't be decoded; a copy is kept")
        if let kind { damaged(kind) }
    }

    private static let damagedKinds = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    /// What is missing from this kind of synced data is damage, not something the viewer removed: the next iCloud
    /// merge brings it back from the cloud instead of removing it on every other device (`CloudSync.flush`).
    public static func damaged(_ kind: String) { damagedKinds.withLock { _ = $0.insert(kind) } }
    static func takeDamaged(_ kind: String) -> Bool { damagedKinds.withLock { $0.remove(kind) != nil } }

    private static func freeName(beside file: URL, stem: String) -> URL {
        let folder = file.deletingLastPathComponent()
        let base = "\(stem).corrupt-\(Int(Date().timeIntervalSince1970))"
        var candidate = folder.appending(path: base), suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(base)-\(suffix)"); suffix += 1
        }
        return candidate
    }
}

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
        /// Rows the last load couldn't decode, kept aside in a `.corrupt-` file beside the JSON list. While any
        /// are unaccounted for, an empty list is not written whole over them (`changes`).
        private var unreadableRows = 0

        init(_ name: String, id: @escaping (Item) -> String) { self.name = name; self.id = id }

        /// The list as saved, in its order, after copying the JSON file's (`file`) the first time. A row this build
        /// can't read is left out, kept aside in a `.corrupt-` file, and goes at the next save that holds something.
        /// A JSON file that can't be decoded is set aside whole and the load throws, so the import is not marked
        /// done and the library falls back to its JSON files instead of taking an empty list as the truth.
        func load(_ db: Database.Connection, importing file: URL) throws -> [Item] {
            try load(db, importing: {
                guard let data = try? Data(contentsOf: file) else { return [] }
                guard let items = try? JSONDecoder().decode([Item].self, from: data) else {
                    DamagedFile.setAside(file)
                    Diagnostics.shared.record(.warning, "downloads", "\(name) list can't be decoded; set aside")
                    throw CocoaError(.fileReadCorruptFile)
                }
                return items
            }, aside: file.deletingLastPathComponent())
        }

        /// The same, copying what `legacy` kept before (a store whose old copy is not a JSON file: `Favorites`'
        /// defaults keys). `legacy` throwing leaves the copy unnoted, so it is tried again at the next launch.
        /// Rows that can't be read are kept aside in the folder `aside`.
        func load(_ db: Database.Connection, importing legacy: () throws -> [Item], aside: URL) throws -> [Item] {
            try UserDatabase.importOnce(name, db) {
                var seen = Set<String>()
                let encoder = JSONEncoder()
                for (ord, item) in try legacy().enumerated() where seen.insert(id(item)).inserted {
                    try db.execute("INSERT OR REPLACE INTO items(list, id, ord, item) VALUES (?, ?, ?, ?)",
                                   [.text(name), .text(id(item)), .init(ord), .blob(try encoder.encode(item))])
                }
            }
            let decoder = JSONDecoder()
            var unreadable: [Data] = []
            var rekeyed = false
            let rows = try db.query("SELECT ord, item, id FROM items WHERE list = ? ORDER BY ord", [.text(name)]) { row -> (ord: Int, item: Item)? in
                guard let data = row.data(1), let item = try? decoder.decode(Item.self, from: data) else {
                    if let data = row.data(1) { unreadable.append(data) }
                    return nil
                }
                // A row saved under an older spelling of the item's ID (a comic's pre-escaping
                // shelf key): the item reads fine, but a save that only deletes by the current ID
                // would leave the old row behind to bring the item back, so the list is written
                // whole next save, as after a failed write.
                if row.string(2) != id(item) { rekeyed = true }
                return (ord: row.int(0), item: item)
            }.compactMap { $0 }
            written = Dictionary(rows.map { (id($0.item), $0) }, uniquingKeysWith: { first, _ in first })
            // Rows it couldn't read: kept aside once, written whole at the next save, so they don't linger.
            let all = try db.scalar("SELECT count(*) FROM items WHERE list = ?", [.text(name)]) ?? 0
            unreadableRows = max(0, all - written.count)
            if !unreadable.isEmpty, !DamagedFile.exists(beside: aside.appending(path: name), stem: "\(name)-rows") {
                let kept = (try? JSONSerialization.data(withJSONObject: unreadable.map { $0.base64EncodedString() })) ?? Data()
                DamagedFile.preserve(kept, as: "\(name)-rows", in: aside)
                Diagnostics.shared.record(.warning, "downloads", "\(name) has \(unreadable.count) unreadable rows; kept aside")
            }
            lock.withLock { stale = rekeyed || all != written.count }
            return rows.map(\.item)
        }

        /// Forgets what was saved: the file is new, so the next save writes the whole list.
        func reset() { written = [:]; lock.withLock { stale = false } }

        /// What turns the saved rows into `items`, now taken as saved. An item keeps its place number while that is
        /// still between its neighbours'; a new or moved one gets the next free number after the one before it (or
        /// before the first), so moving one item writes that item, not the ones it passed.
        func changes(_ items: [Item]) -> Changes {
            // An empty list over rows this build couldn't read would delete them for good; they are kept aside
            // already, but the rows themselves stay until a save that holds something replaces the list whole. A list
            // that did hold something was emptied by the viewer, and is saved empty.
            if items.isEmpty, written.isEmpty, unreadableRows > 0, lock.withLock({ stale }) {
                return Changes(list: name, failed: {})
            }
            let whole = lock.withLock { () -> Bool in defer { stale = false }; return stale }
            if whole { written = [:]; unreadableRows = 0 }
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

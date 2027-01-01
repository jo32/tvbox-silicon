import Foundation

/// The comic shelf as it is saved: favorites, Continue Reading, bookmarked chapters, read marks and the new-chapter
/// counts of the favorites.
public struct MangaShelfState: Equatable, Sendable {
    public var favorites: [MangaLibrary.Favorite]
    public var history: [MangaLibrary.Progress]
    public var bookmarks: [MangaLibrary.Bookmark]
    public var read: MangaLibrary.ReadChapters
    public var updates: MangaUpdates

    public init(favorites: [MangaLibrary.Favorite] = [], history: [MangaLibrary.Progress] = [], bookmarks: [MangaLibrary.Bookmark] = [],
                read: MangaLibrary.ReadChapters = .init(), updates: MangaUpdates = .init()) {
        self.favorites = favorites; self.history = history; self.bookmarks = bookmarks; self.read = read; self.updates = updates
    }

    /// Taking comics off the shelf (#10742): the favorite, where reading stopped, its bookmarks and read
    /// marks, and its new-chapter counts go together, as removing each by hand would. Cached chapters are
    /// not the shelf's to delete, so they stay. Says which lists changed, so only those are saved.
    @discardableResult public mutating func remove(_ ids: Set<String>) -> (favorites: Bool, history: Bool, bookmarks: Bool) {
        let changed = (favorites: favorites.contains { ids.contains($0.id) },
                       history: history.contains { ids.contains($0.id) },
                       bookmarks: bookmarks.contains { ids.contains($0.comic.identity) })
        guard changed.favorites || changed.history || changed.bookmarks else { return changed }
        favorites.removeAll { ids.contains($0.id) }
        history.removeAll { ids.contains($0.id) }
        bookmarks.removeAll { ids.contains($0.comic.identity) }
        for id in ids { read.forget(id) }
        updates.keep(Set(favorites.map(\.id)))
        return changed
    }

    /// Moves read marks and update counts saved under a comic's pre-escaping key
    /// (`MangaComic.legacyIdentity`) to its current key, for the comics on the shelf whose old key
    /// is unambiguously theirs. Favorites, history and bookmarks save the comic itself, so their
    /// keys follow on their own. Run on every load: once a save has written the new keys there is
    /// nothing left to move, and until then the old rows are read the same way each launch.
    mutating func migrateLegacyIdentities() {
        let map = MangaComic.legacyIdentityMap(favorites.map(\.comic) + history.map(\.comic) + bookmarks.map(\.comic))
        for (legacy, current) in map {
            if let marks = read.read.removeValue(forKey: legacy) { read.read[current, default: []].formUnion(marks) }
            if let latest = updates.latest.removeValue(forKey: legacy) {
                updates.latest[current] = max(updates.latest[current] ?? 0, latest)
            }
            if let seen = updates.seen.removeValue(forKey: legacy) {
                updates.seen[current] = max(updates.seen[current] ?? 0, seen)
            }
        }
    }
}

/// Where the comic shelf is saved: rows of a `UserDatabase` (the main profile's: the shelf is the app's, not a
/// profile's), instead of five JSON files rewritten whole on the main actor (`history.json` every 1.5 s while reading).
/// The shelf itself stays in memory in `MangaStore`, which the screens read; each save diffs what it is handed against
/// what was last written and queues only the rows that changed, off the main actor (`Database.writeLater`):
///
/// - favorites, Continue Reading and bookmarks: ordered lists (`DownloadIndex.List`, table `items`), so a page turn
///   writes the one comic's row;
/// - read marks: one row per chapter (`comic_read`), so finishing a chapter writes one row;
/// - new chapters: one row per favorite (`comic_updates`), and when they were last checked (`comic_values`).
///
/// Moving in as `UserDatabase`'s other stores do: each JSON file under `legacyRoot` is copied once, in the transaction
/// that first reads the file, and left as it was for a release. When the file can't be opened or read, the shelf is
/// read from and saved to the JSON files as before.
@MainActor public final class MangaShelfStore {
    /// The files build 82 and earlier kept the shelf in.
    public enum File: String, CaseIterable, Sendable {
        case favorites = "favorites.json", history = "history.json", bookmarks = "bookmarks.json", read = "read.json", updates = "updates.json"
    }

    public let legacyRoot: URL
    private let databaseURL: URL?
    private var database: Database?
    private let favoriteRows = DownloadIndex.List<MangaLibrary.Favorite>("mangaFavorites", id: \.id)
    private let historyRows = DownloadIndex.List<MangaLibrary.Progress>("mangaHistory", id: \.id)
    private let bookmarkRows = DownloadIndex.List<MangaLibrary.Bookmark>("mangaBookmarks", id: \.id)
    private let readRows = ReadRows()
    private let updateRows = UpdateRows()
    /// The shelf as last handed in: written whole into a new file when the one in use went with its folder.
    private var current = MangaShelfState()

    /// `database`: the `UserDatabase` file to keep the shelf in; nil keeps it in the JSON files.
    public init(database: URL?, legacyRoot: URL) {
        databaseURL = database
        self.legacyRoot = legacyRoot
    }

    /// Whether saves go to the database rather than the JSON files.
    public var usesDatabase: Bool { database != nil }

    /// The saved shelf, after copying the JSON files the first time. Read once, when the comic section starts.
    public func load() -> MangaShelfState {
        if let url = databaseURL, let opened = UserDatabase.open(url) {
            do {
                var shelf = try opened.write { db in
                    MangaShelfState(favorites: try favoriteRows.load(db, importing: file(.favorites)),
                               history: try historyRows.load(db, importing: file(.history)),
                               bookmarks: try bookmarkRows.load(db, importing: file(.bookmarks)),
                               read: try readRows.load(db, importing: file(.read)),
                               updates: try updateRows.load(db, importing: file(.updates)))
                }
                shelf.migrateLegacyIdentities()
                database = opened
                current = shelf
                return shelf
            } catch {
                Diagnostics.shared.record(.error, "database", "comic shelf read failed, using its JSON files: \(error)")
            }
        }
        current = MangaShelfState(favorites: json(.favorites) ?? [], history: json(.history) ?? [], bookmarks: json(.bookmarks) ?? [],
                             read: json(.read) ?? .init(), updates: json(.updates) ?? .init())
        current.migrateLegacyIdentities()
        return current
    }

    public func save(favorites: [MangaLibrary.Favorite]) {
        current.favorites = favorites
        guard let database = open() else { return write(favorites, .favorites) }
        queue([step(favoriteRows.changes(favorites))], database)
    }

    public func save(history: [MangaLibrary.Progress]) {
        current.history = history
        guard let database = open() else { return write(history, .history) }
        queue([step(historyRows.changes(history))], database)
    }

    public func save(bookmarks: [MangaLibrary.Bookmark]) {
        current.bookmarks = bookmarks
        guard let database = open() else { return write(bookmarks, .bookmarks) }
        queue([step(bookmarkRows.changes(bookmarks))], database)
    }

    public func save(read: MangaLibrary.ReadChapters) {
        current.read = read
        guard let database = open() else { return write(read, .read) }
        queue([readRows.changes(read)], database)
    }

    public func save(updates: MangaUpdates) {
        current.updates = updates
        guard let database = open() else { return write(updates, .updates) }
        queue([updateRows.changes(updates)], database)
    }

    /// Saves every part of the shelf; only the rows that changed are written.
    public func save(_ shelf: MangaShelfState) {
        save(favorites: shelf.favorites); save(history: shelf.history); save(bookmarks: shelf.bookmarks)
        save(read: shelf.read); save(updates: shelf.updates)
    }

    /// Waits for the queued writes (tests and measurements).
    public func flush() { _ = try? database?.read { _ in } }

    // MARK: Writing

    /// One table's part of a save.
    struct Step: Sendable {
        var isEmpty: Bool
        let apply: @Sendable (Database.Connection) throws -> Void
        let failed: @Sendable () -> Void
    }

    private func step(_ changes: DownloadIndex.Changes) -> Step {
        Step(isEmpty: changes.isEmpty, apply: { try changes.apply($0) }, failed: changes.failed)
    }

    private func queue(_ steps: [Step], _ database: Database) {
        let steps = steps.filter { !$0.isEmpty }
        guard !steps.isEmpty else { return }
        database.writeLater({ db in for step in steps { try step.apply(db) } }, failed: { _ in for step in steps { step.failed() } })
    }

    /// The database while its file is there. When it went with its folder (on Apple TV the system may clear Caches)
    /// a new file, into which the whole shelf is written: what the app holds is what there is. Nil: the JSON files.
    private func open() -> Database? {
        guard let open = database else { return nil }
        if FileManager.default.fileExists(atPath: open.url.path) { return open }
        database = nil
        guard let url = databaseURL, let fresh = UserDatabase.open(url) else { return nil }
        let names = [favoriteRows.name, historyRows.name, bookmarkRows.name, readRows.name, updateRows.name]
        // Nothing to copy: what the app holds is newer than any JSON file left.
        guard (try? fresh.write { db -> Void in for name in names { try UserDatabase.importOnce(name, db) {} } }) != nil else { return nil }
        let lists: [any DownloadIndex.Resettable] = [favoriteRows, historyRows, bookmarkRows, readRows, updateRows]
        for list in lists { list.reset() }
        database = fresh
        queue([step(favoriteRows.changes(current.favorites)), step(historyRows.changes(current.history)),
               step(bookmarkRows.changes(current.bookmarks)), readRows.changes(current.read), updateRows.changes(current.updates)], fresh)
        return fresh
    }

    private func file(_ file: File) -> URL { legacyRoot.appendingPathComponent(file.rawValue) }

    private func json<T: Decodable>(_ name: File) -> T? { try? JSONDecoder().decode(T.self, from: Data(contentsOf: file(name))) }

    /// As build 82 saved: the whole value, atomically.
    private func write<T: Encodable>(_ value: T, _ name: File) {
        try? FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: file(name), options: .atomic) }
    }

    // MARK: Read marks

    /// The read marks as last saved, so a save writes the marks added and taken away. Owned on the main actor; only
    /// `stale` is set from the database's queue.
    final class ReadRows: DownloadIndex.Resettable, @unchecked Sendable {
        let name = "mangaRead"
        private var written: [String: Set<String>] = [:]
        private let lock = NSLock()
        private var stale = false

        func load(_ db: Database.Connection, importing file: URL) throws -> MangaLibrary.ReadChapters {
            try UserDatabase.importOnce(name, db) {
                guard let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode(MangaLibrary.ReadChapters.self, from: data) else { return }
                for (comic, chapters) in read.read {
                    for chapter in chapters { try db.execute("INSERT OR IGNORE INTO comic_read(comic, chapter) VALUES (?, ?)", [.text(comic), .text(chapter)]) }
                }
            }
            // In key order: each comic's marks come together, so each comic's set is built and stored once.
            var read = MangaLibrary.ReadChapters(), comic: String?, chapters = Set<String>()
            _ = try db.query("SELECT comic, chapter FROM comic_read ORDER BY comic") { row in
                guard let next = row.string(0), let chapter = row.string(1) else { return }
                if next != comic {
                    if let comic { read.read[comic] = chapters }
                    comic = next; chapters = []
                }
                chapters.insert(chapter)
            }
            if let comic { read.read[comic] = chapters }
            written = read.read
            return read
        }

        func reset() { written = [:]; lock.withLock { stale = false } }

        func changes(_ read: MangaLibrary.ReadChapters) -> Step {
            let whole = lock.withLock { () -> Bool in defer { stale = false }; return stale }
            var inserts: [(String, String)] = [], deletes: [(String, String)] = [], gone: [String] = []
            if whole {
                for (comic, chapters) in read.read { for chapter in chapters { inserts.append((comic, chapter)) } }
            } else {
                for (comic, chapters) in read.read {
                    let old = written[comic] ?? []
                    guard old != chapters else { continue }
                    for chapter in chapters.subtracting(old) { inserts.append((comic, chapter)) }
                    for chapter in old.subtracting(chapters) { deletes.append((comic, chapter)) }
                }
                gone = written.keys.filter { read.read[$0] == nil }
            }
            written = read.read
            let changes = (inserts, deletes, gone)
            return Step(isEmpty: !whole && inserts.isEmpty && deletes.isEmpty && gone.isEmpty, apply: { db in
                if whole { try db.execute("DELETE FROM comic_read") }
                for comic in changes.2 { try db.execute("DELETE FROM comic_read WHERE comic = ?", [.text(comic)]) }
                for (comic, chapter) in changes.1 { try db.execute("DELETE FROM comic_read WHERE comic = ? AND chapter = ?", [.text(comic), .text(chapter)]) }
                for (comic, chapter) in changes.0 { try db.execute("INSERT OR IGNORE INTO comic_read(comic, chapter) VALUES (?, ?)", [.text(comic), .text(chapter)]) }
            }, failed: { [weak self] in self?.markStale() })
        }

        private func markStale() { lock.withLock { stale = true } }
    }

    // MARK: New chapters

    /// The favorites' chapter counts as last saved, one row per comic, and when they were last checked.
    final class UpdateRows: DownloadIndex.Resettable, @unchecked Sendable {
        let name = "mangaUpdates"
        private var written = MangaUpdates()
        private let lock = NSLock()
        private var stale = false

        func load(_ db: Database.Connection, importing file: URL) throws -> MangaUpdates {
            try UserDatabase.importOnce(name, db) {
                guard let data = try? Data(contentsOf: file), let updates = try? JSONDecoder().decode(MangaUpdates.self, from: data) else { return }
                try Self.write(updates, comics: Self.comics(updates), db)
            }
            var updates = MangaUpdates()
            _ = try db.query("SELECT comic, latest, seen FROM comic_updates") { row in
                guard let comic = row.string(0) else { return }
                if !row.isNull(1) { updates.latest[comic] = row.int(1) }
                if !row.isNull(2) { updates.seen[comic] = row.int(2) }
            }
            updates.checked = try db.query("SELECT value FROM comic_values WHERE key = 'updatesChecked'") { Date(timeIntervalSince1970: $0.double(0)) }.first
            written = updates
            return updates
        }

        func reset() { written = MangaUpdates(); lock.withLock { stale = false } }

        func changes(_ updates: MangaUpdates) -> Step {
            let whole = lock.withLock { () -> Bool in defer { stale = false }; return stale }
            let old = written
            let changed = Self.comics(updates).filter { whole || updates.latest[$0] != old.latest[$0] || updates.seen[$0] != old.seen[$0] }
            let gone = whole ? [] : Self.comics(old).filter { updates.latest[$0] == nil && updates.seen[$0] == nil }
            let checked = whole || updates.checked != old.checked
            written = updates
            return Step(isEmpty: changed.isEmpty && gone.isEmpty && !checked, apply: { db in
                if whole { try db.execute("DELETE FROM comic_updates") }
                for comic in gone { try db.execute("DELETE FROM comic_updates WHERE comic = ?", [.text(comic)]) }
                try Self.write(updates, comics: changed, checked: checked, db)
            }, failed: { [weak self] in self?.markStale() })
        }

        private static func comics(_ updates: MangaUpdates) -> [String] { Array(Set(updates.latest.keys).union(updates.seen.keys)) }

        private static func write(_ updates: MangaUpdates, comics: [String], checked: Bool = true, _ db: Database.Connection) throws {
            for comic in comics {
                try db.execute("INSERT OR REPLACE INTO comic_updates(comic, latest, seen) VALUES (?, ?, ?)",
                               [.text(comic), updates.latest[comic].map { Database.Value($0) } ?? .null, updates.seen[comic].map { Database.Value($0) } ?? .null])
            }
            guard checked else { return }
            if let date = updates.checked {
                try db.execute("INSERT OR REPLACE INTO comic_values(key, value) VALUES ('updatesChecked', ?)", [.real(date.timeIntervalSince1970)])
            } else {
                try db.execute("DELETE FROM comic_values WHERE key = 'updatesChecked'")
            }
        }

        private func markStale() { lock.withLock { stale = true } }
    }
}

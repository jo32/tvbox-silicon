import Foundation

/// The viewer's own data, one row per item in SQLite (`Database`): Continue Watching (`PlaybackHistory`), each title's
/// skip times (`EpisodeSkipSettings`), the TMDB matches picked by hand (`TMDBMatchStore`), the comic shelf
/// (`MangaShelfStore`) and the favorites (`Favorites`). Unlike `LookupDatabase`
/// nothing here can be fetched again, so a file that can't be opened is never deleted: the stores then keep saving the
/// way they did before (a JSON file, UserDefaults keys).
///
/// - Where: one file per profile, in the profile's folder (`url(folder:)`); the main profile's in Application Support,
///   on Apple TV in Caches, where the app keeps Continue Watching already and the only folder it can write. Never in
///   the App Group container: a WAL file there would be shared with the widgets and Top Shelf.
/// - Moving in: each store copies what it kept before once, in the transaction that first opens it (`importOnce`),
///   and the file notes it in `imported`, so it is never copied again. The old file or keys stay untouched for a
///   release: an older build still finds them, and they are the fallback when this file can't be opened.
public enum UserDatabase {
    public static let fileName = "UserData.sqlite"

    /// The main profile's file.
    public static var mainURL: URL {
        #if os(tvOS)
        Database.url(name: "UserData", location: .caches)
        #else
        Database.url(name: "UserData", location: .support)
        #endif
    }

    /// A profile's file, in the folder it keeps its other files in (`Profiles.folder(for:)`).
    public static func url(folder: URL) -> URL { folder.appending(path: fileName) }

    /// `history` has no index on its order: it is read whole (200 rows at most) only when a profile opens, and an
    /// index would be one more page written at every save while a video plays.
    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE imported(store TEXT PRIMARY KEY, date REAL NOT NULL);
        CREATE TABLE history(id TEXT PRIMARY KEY, updated REAL NOT NULL, seq INTEGER NOT NULL, entry BLOB NOT NULL);
        CREATE TABLE skip_times(scope TEXT PRIMARY KEY, settings BLOB NOT NULL);
        CREATE TABLE tmdb_choices(key TEXT PRIMARY KEY, choice BLOB NOT NULL);
        """),
        // The comic shelf (`MangaShelfStore`): its ordered lists as `DownloadIndex.List` rows (`items`, the same
        // table as a download index), read marks and new-chapter counts.
        Database.Migration(2, sql: """
        CREATE TABLE items(list TEXT NOT NULL, id TEXT NOT NULL, ord INTEGER NOT NULL, item BLOB NOT NULL, PRIMARY KEY(list, id));
        CREATE TABLE comic_read(comic TEXT NOT NULL, chapter TEXT NOT NULL, PRIMARY KEY(comic, chapter)) WITHOUT ROWID;
        CREATE TABLE comic_updates(comic TEXT PRIMARY KEY, latest INTEGER, seen INTEGER) WITHOUT ROWID;
        CREATE TABLE comic_values(key TEXT PRIMARY KEY, value REAL NOT NULL) WITHOUT ROWID;
        """),
        // The favorites' small values (`Favorites`): what kind each favorite is, and the folder Watch Now shows.
        // Their lists are `items` rows, as the comic shelf's are.
        Database.Migration(3, sql: """
        CREATE TABLE favorite_values(key TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID;
        """)]

    private final class Weak { weak var value: Database?; init(_ value: Database) { self.value = value } }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var opened: [String: Weak] = [:]

    /// The file at `url`, one connection shared by every store that uses it (they all write on its queue); nil when
    /// it can't be opened or migrated, and then they keep their old way of saving. A file deleted while open (its
    /// folder removed) is opened anew. `migrations`: another kind of file kept the same way (`DownloadIndex`).
    public static func open(_ url: URL) -> Database? { open(url, migrations: migrations) }

    static func open(_ url: URL, migrations: [Database.Migration]) -> Database? {
        let key = url.standardizedFileURL
        return lock.withLock {
            if let database = opened[key.path]?.value, FileManager.default.fileExists(atPath: key.path) { return database }
            opened = opened.filter { $0.value.value != nil }
            do {
                let database = try Database(url: key, disposable: false, migrations: migrations)
                opened[key.path] = Weak(database)
                return database
            } catch {
                Diagnostics.shared.record(.error, "database", "\(key.lastPathComponent) open failed: \(error)")
                return nil
            }
        }
    }

    /// Runs `copy` (the old data into this file) unless `store` was copied before, then notes it: inside the caller's
    /// transaction, so a copy that fails is neither half kept nor noted.
    static func importOnce(_ store: String, _ db: Database.Connection, _ copy: () throws -> Void) throws {
        guard try db.scalar("SELECT 1 FROM imported WHERE store = ?", [.text(store)]) == nil else { return }
        try copy()
        try db.execute("INSERT INTO imported(store, date) VALUES (?, ?)", [.text(store), .real(Date().timeIntervalSince1970)])
    }
}

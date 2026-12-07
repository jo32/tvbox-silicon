import Foundation

/// Answers looked up elsewhere and kept to ask less, in one SQLite file in Caches (`Database`): TMDB matches for title
/// pages (`TMDBMatchStore`), Douban scores (`DoubanRating.Cache`) and Cloud Files' posters (`CloudPosters`). One row
/// per answer, read when it is asked for and written on its own: no store holds or rewrites the whole cache any more.
/// Disposable: a file that can't be opened is started afresh.
enum LookupDatabase {
    /// The app's file; nil only when neither Caches nor the temporary folder can hold it (then nothing is kept).
    static let shared: Database? = {
        let database = open(url: Database.url(name: "Lookups", location: .caches))
            ?? open(url: FileManager.default.temporaryDirectory.appending(path: "Lookups-\(UUID().uuidString).sqlite"))
        removeLegacy(caches: URL.cachesDirectory, defaults: .standard)
        return database
    }()

    static func open(url: URL) -> Database? {
        guard let database = try? Database(url: url, disposable: true, migrations: migrations) else { return nil }
        // Rows are read one at a time: a small page cache is enough.
        _ = try? database.read { try $0.execute("PRAGMA cache_size = -512") }
        return database
    }

    static let migrations = [Database.Migration(1, sql: """
        CREATE TABLE tmdb_matches(key TEXT PRIMARY KEY, saved REAL NOT NULL, answer BLOB NOT NULL);
        CREATE INDEX tmdb_matches_saved ON tmdb_matches(saved);
        CREATE TABLE douban_ratings(key TEXT PRIMARY KEY, date REAL NOT NULL, entry BLOB NOT NULL);
        CREATE TABLE cloud_posters(key TEXT PRIMARY KEY, saved REAL NOT NULL, work BLOB);
        CREATE INDEX cloud_posters_saved ON cloud_posters(saved);
        """)]

    /// Where these caches were kept before (build 82 and earlier): whole JSON files and a UserDefaults key.
    static func removeLegacy(caches: URL, defaults: UserDefaults) {
        for name in ["tmdb-matches.json", "cloud-posters.json"] { try? FileManager.default.removeItem(at: caches.appending(path: name)) }
        defaults.removeObject(forKey: "douban.ratings")
    }

    /// Keeps the newest `limit` rows of `table` by `column` (indexed), deleting the rest.
    static func cap(_ table: String, by column: String, to limit: Int, _ db: Database.Connection) throws {
        try db.execute("DELETE FROM \(table) WHERE key IN (SELECT key FROM \(table) ORDER BY \(column) DESC LIMIT -1 OFFSET ?)", [.init(limit)])
    }
}

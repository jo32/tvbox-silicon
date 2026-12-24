import Foundation

/// Answers looked up elsewhere and kept to ask less, in one SQLite file in Caches (`Database`): TMDB matches for title
/// pages (`TMDBMatchStore`), Douban scores (`DoubanRating.Cache`), Cloud Files' posters (`CloudPosters`), the comic
/// reader's cache index (`MangaImageIndex`), how each source has been answering (`SourceHealth`) and songs' loudness
/// (`MusicLoudnessStore`). One row
/// per answer, read when it is asked for and written on its own: no store holds or rewrites the whole cache any more.
/// Disposable: a file that can't be opened is started afresh.
enum LookupDatabase {
    /// The app's file; nil only when neither Caches nor the temporary folder can hold it (then nothing is kept).
    static let shared: Database? = {
        let database = open(url: Database.url(name: "Lookups", location: .caches))
            ?? open(url: FileManager.default.temporaryDirectory.appending(path: "Lookups-\(UUID().uuidString).sqlite"))
        // Later, never in here: a settings change redraws SwiftUI's pages at once, and a page asking for `shared` (or a
        // store built on it) while it is still being made stops the app.
        DispatchQueue.main.async { removeLegacy(caches: URL.cachesDirectory, defaults: .standard) }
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
        """),
        // The comic reader's cache files by last use (`MangaImageIndex`), and how sources answered (`SourceHealth`).
        // `source_health` has no index on `latest`: a search rewrites every source's row, and an index would be
        // rewritten with them; the expiry scan over some thousand rows is cheap.
        Database.Migration(2, sql: """
        CREATE TABLE manga_images(name TEXT PRIMARY KEY, bytes INTEGER NOT NULL, used REAL NOT NULL) WITHOUT ROWID;
        CREATE INDEX manga_images_used ON manga_images(used);
        CREATE TABLE manga_image_sweeps(id INTEGER PRIMARY KEY CHECK (id = 0), at REAL NOT NULL);
        CREATE TABLE source_health(key TEXT PRIMARY KEY, failures INTEGER NOT NULL, last_success REAL, last_failure REAL,
                                   cooldown_until REAL, latency REAL, latest REAL NOT NULL) WITHOUT ROWID;
        """),
        // Songs' measured loudness for Music's volume levelling (`MusicLoudnessStore`): a few numbers per song.
        Database.Migration(3, sql: """
        CREATE TABLE music_loudness(key TEXT PRIMARY KEY, lufs REAL NOT NULL, peak REAL NOT NULL, seconds REAL NOT NULL,
                                    saved REAL NOT NULL) WITHOUT ROWID;
        CREATE INDEX music_loudness_saved ON music_loudness(saved);
        """)]

    /// Where these caches were kept before (build 82 and earlier): whole JSON files and a UserDefaults key.
    static func removeLegacy(caches: URL, defaults: UserDefaults) {
        for name in ["tmdb-matches.json", "cloud-posters.json", "source-health.json"] { try? FileManager.default.removeItem(at: caches.appending(path: name)) }
        // Removing a key that isn't there still tells every page the settings changed.
        if defaults.object(forKey: "douban.ratings") != nil { defaults.removeObject(forKey: "douban.ratings") }
    }

    /// Keeps the newest `limit` rows of `table` by `column` (indexed), deleting the rest.
    static func cap(_ table: String, by column: String, to limit: Int, _ db: Database.Connection) throws {
        try db.execute("DELETE FROM \(table) WHERE key IN (SELECT key FROM \(table) ORDER BY \(column) DESC LIMIT -1 OFFSET ?)", [.init(limit)])
    }
}

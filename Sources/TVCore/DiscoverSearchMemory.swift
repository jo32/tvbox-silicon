import Foundation

/// The catalog search's filters, kept so that the next search opens with them set again (#6173).
///
/// They live beside the search history, in the open profile's defaults (`Profiles.currentDefaults`), so each profile
/// keeps its own. Incognito (#3021) keeps nothing new, as with the search history: changing the filters there writes
/// nothing, while filters kept before still come back. A reset takes the kept filters away, Incognito or not, as
/// clearing the search history does.
///
/// What is kept and can't be read (a newer or older app's, or damaged) is passed over, not removed: the search simply
/// opens without filters, and the next change of filters replaces it.
public enum DiscoverSearchMemory {
    public static let key = "discover.search.filter"

    /// The kept filters, or nil when none are kept, they can't be read, or they no longer make a search
    /// (`TMDBCatalog.Filter.isValid`).
    public static func filter(in defaults: UserDefaults) -> TMDBCatalog.Filter? {
        guard let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return stored.filter.isValid ? stored.filter : nil
    }

    /// Keeps `filter` for the next search; nil (the filters reset) forgets them. In Incognito, and for filters that
    /// make no search yet (a year still being typed), nothing is written and what was kept stays.
    public static func save(_ filter: TMDBCatalog.Filter?, in defaults: UserDefaults, incognito: Incognito = .shared) {
        guard let filter else { forget(in: defaults); return }
        guard incognito.remembers, filter.isValid, let data = try? JSONEncoder().encode(filter) else { return }
        defaults.set(data, forKey: key)
    }

    /// Takes the kept filters away; the search history and the titles opened from it stay.
    public static func forget(in defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }

    /// Reads kept filters field by field, so that one a version with fewer or other fields wrote still comes back,
    /// with the fields it lacks or can't give at their defaults. Writing uses `TMDBCatalog.Filter`'s own encoding.
    private struct Stored: Decodable {
        let filter: TMDBCatalog.Filter
        private enum Keys: String, CodingKey {
            case kind, genres, matchAllGenres, sort, from, to, originalLanguage, region, company, rating, votes, minRuntime, maxRuntime, keywords
        }
        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            func read<T: Decodable>(_ key: Keys, _ fallback: T) -> T { (try? values.decodeIfPresent(T.self, forKey: key)) ?? fallback }
            var filter = TMDBCatalog.Filter()
            filter.kind = read(.kind, filter.kind)
            filter.genres = read(.genres, filter.genres)
            filter.matchAllGenres = read(.matchAllGenres, filter.matchAllGenres)
            filter.sort = read(.sort, filter.sort)
            filter.from = read(.from, filter.from)
            filter.to = read(.to, filter.to)
            filter.originalLanguage = read(.originalLanguage, filter.originalLanguage)
            filter.region = read(.region, filter.region)
            filter.company = read(.company, filter.company)
            filter.rating = read(.rating, filter.rating)
            filter.votes = read(.votes, filter.votes)
            filter.minRuntime = read(.minRuntime, filter.minRuntime)
            filter.maxRuntime = read(.maxRuntime, filter.maxRuntime)
            filter.keywords = read(.keywords, filter.keywords)
            self.filter = filter
        }
    }
}

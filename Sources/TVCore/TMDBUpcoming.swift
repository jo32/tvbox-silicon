import Foundation

/// Discover's Coming Soon (#9110): films not out yet and series that haven't started, soonest first, each with its day in
/// the viewer's country (the Worker's `GET /v1/catalog/upcoming`, by the app's language).
public enum TMDBUpcoming {
    private struct Answer: Decodable { let items: [TMDBCatalog.Item] }

    /// `reload`: past the device's HTTP cache (pull to refresh). An empty list is an error: something always is coming.
    public static func list(language: String = TMDBMatch.language, reload: Bool = false, session: URLSession = .shared) async throws -> [TMDBCatalog.Item] {
        var parts = URLComponents(url: TMDBMatch.base.appending(path: "catalog/upcoming"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "language", value: language)]
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.cachePolicy = reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
        ServerPass.sign(&request)
        let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 16_000_000)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw TMDBMatch.Failure(code: "http", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let items = try JSONDecoder().decode(Answer.self, from: data).items
        guard !items.isEmpty else { throw URLError(.zeroByteResource) }
        return items
    }

    /// Whether a work's day is `today` or later ("yyyy-MM-dd", the viewer's own day).
    /// Discover asks for every coming work each time it is drawn, so the day is checked without a date formatter.
    public static func isComing(_ item: TMDBCatalog.Item, today: String) -> Bool {
        guard let date = item.date, AirSchedule.isDate(date) else { return false }
        return date >= today
    }

    /// What the full list can be narrowed to (#10622).
    public enum Kind: String, CaseIterable, Hashable, Sendable { case movie, series, variety, anime }

    /// A work's kind by TMDB's genre numbers. Animated and documentary films stay movies, as their cards say.
    public static func kind(of item: TMDBCatalog.Item) -> Kind {
        guard item.mediaType == .tv else { return .movie }
        if item.genreIDs.contains(16) { return .anime }
        return item.genreIDs.contains(10764) || item.genreIDs.contains(10767) ? .variety : .series
    }

    /// The kinds `items` has, in their own order: none when there is only one to choose.
    public static func kinds(_ items: [TMDBCatalog.Item]) -> [Kind] {
        let present = Set(items.map { kind(of: $0) })
        return present.count > 1 ? Kind.allCases.filter { present.contains($0) } : []
    }

    /// `items` of one kind, in their order; all of them for nil.
    public static func items(_ items: [TMDBCatalog.Item], of kind: Kind?) -> [TMDBCatalog.Item] {
        guard let kind else { return items }
        return items.filter { Self.kind(of: $0) == kind }
    }

    /// What a batch reservation (#10832) still has to add: the works not already reserved, each once, in list order.
    /// A film is reserved by favoriting it and a series by following it, so the two id sets are kept apart: film 1
    /// being a favorite says nothing about series 1. Reserving the result and asking again takes nothing, which is
    /// what makes the batch add-only and idempotent rather than a loop of toggles.
    public static func unreserved(_ items: [TMDBCatalog.Item], followedShows: Set<Int>, followedTitles: Set<Int>) -> [TMDBCatalog.Item] {
        var seen = Set<String>()
        return items.filter { item in
            seen.insert(item.key).inserted
                && !(item.mediaType == .movie ? followedTitles.contains(item.id) : followedShows.contains(item.id))
        }
    }
}

/// The days the favorited films open, for their reminder (#9110). Kept beside the favorites and not in them, so the list's
/// sync and backups keep their shape; each device reads the days from Coming Soon itself.
public enum FilmReleases {
    static let storageKey = "filmReleaseDates"

    public static func load(from defaults: UserDefaults = .standard) -> [Int: String] {
        defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([Int: String].self, from: $0) } ?? [:]
    }

    /// `dates` with the days `items` give the `favorites`, without what is no longer a favorite. `replacing` false keeps a
    /// day already known: Coming Soon's is the viewer's country's, a title page's the world's first.
    public static func updated(_ dates: [Int: String], from items: [TMDBCatalog.Item], favorites: Set<Int>, replacing: Bool = true) -> [Int: String] {
        var next = dates.filter { favorites.contains($0.key) }
        for item in items where item.mediaType == .movie && favorites.contains(item.id) {
            guard let date = item.date, AirSchedule.isDate(date), replacing || next[item.id] == nil else { continue }
            next[item.id] = date
        }
        return next
    }

    public static func save(_ dates: [Int: String], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(dates), forKey: storageKey)
    }

    public struct Reminder: Equatable, Sendable { public let id: Int, name: String, date: Date }

    /// The reminders to hand the system, soonest first: each film's own day at `FollowUpdates.alertHour` where the viewer
    /// is, and none for a day whose hour has passed. The system keeps 64 for an app, 40 of them the series'.
    public static func reminders(_ titles: [FollowedTitle], dates: [Int: String], now: Date, timeZone: TimeZone = .current, limit: Int = 15) -> [Reminder] {
        let found = titles.compactMap { title -> Reminder? in
            guard let day = dates[title.id], let noon = AirSchedule.date(day, timeZone: timeZone) else { return nil }
            let date = noon.addingTimeInterval(TimeInterval(FollowUpdates.alertHour - 12) * 3600)
            return date > now ? Reminder(id: title.id, name: title.name, date: date) : nil
        }
        return Array(found.sorted { ($0.date, $0.id) < ($1.date, $1.id) }.prefix(limit))
    }
}

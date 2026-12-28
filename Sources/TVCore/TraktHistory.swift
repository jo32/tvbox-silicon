import Foundation

/// The signed-in account as Settings › Trakt shows it: the profile picture and how much was watched.
public struct TraktOverview: Sendable, Equatable {
    public var avatar: URL?
    public var movies: Int?
    public var shows: Int?
    public var episodes: Int?
}

/// One line of the account's watch history: a movie or an episode, and when it was watched.
public struct TraktWatch: Sendable, Equatable, Identifiable {
    /// Trakt's number for this viewing: the same episode seen twice has two.
    public var id: Int
    public var date: Date
    public var isMovie: Bool
    /// The movie's or the series' TMDB number.
    public var tmdb: Int?
    /// As Trakt has it, in English.
    public var title: String
    public var year: Int?
    public var season: Int?
    public var number: Int?
    public var poster: URL?

    /// The movie or series, whichever episode it was.
    public var work: String { (isMovie ? "movie:" : "tv:") + (tmdb.map(String.init) ?? title) }

    init?(_ row: [String: Any]) {
        guard let id = (row["id"] as? NSNumber)?.intValue, let date = Self.date(row["watched_at"]) else { return nil }
        let type = row["type"] as? String
        guard type == "movie" || type == "episode", let work = row[type == "movie" ? "movie" : "show"] as? [String: Any],
              let title = work["title"] as? String, !title.isEmpty else { return nil }
        self.id = id; self.date = date; self.title = title
        isMovie = type == "movie"
        year = work["year"] as? Int
        tmdb = (work["ids"] as? [String: Any])?["tmdb"] as? Int
        let episode = row["episode"] as? [String: Any]
        season = episode?["season"] as? Int
        number = episode?["number"] as? Int
        poster = Trakt.picture(((work["images"] as? [String: Any])?["poster"] as? [String])?.first)
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }

    /// Each movie or series once, the one watched last first.
    public static func latest(_ history: [TraktWatch]) -> [TraktWatch] {
        var seen: Set<String> = []
        return history.filter { seen.insert($0.work).inserted }
    }

    /// By day, the newest first.
    public static func days(_ history: [TraktWatch], calendar: Calendar = .current) -> [(day: Date, watches: [TraktWatch])] {
        Dictionary(grouping: history) { calendar.startOfDay(for: $0.date) }
            .map { (day: $0.key, watches: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }
}

extension Trakt {
    /// Trakt names its pictures without a scheme ("walter-r2.trakt.tv/images/…").
    static func picture(_ address: String?) -> URL? {
        guard let address, !address.isEmpty else { return nil }
        return URL(string: address.contains("://") ? address : "https://" + address)
    }
}

public extension Notification.Name {
    /// Trakt took something that was watched: its history is another one now.
    static let traktHistoryChanged = Notification.Name("trakt.historyChanged")
    /// Bangumi took an episode, a film or a chapter.
    static let bangumiProgressChanged = Notification.Name("bangumi.progressChanged")
}

extension TraktAccount {
    public static let historyPage = 50

    /// The picture and the totals. A part Trakt doesn't answer is left out; throws only when signed out.
    public func overview() async throws -> TraktOverview {
        // One after the other: both may need the token refreshed, and signed out is told by the first.
        let settings = try await send("users/settings", method: "GET", json: nil)
        var overview = TraktOverview()
        if let user = Self.object(settings.data)?["user"] as? [String: Any], let images = user["images"] as? [String: Any],
           let avatar = images["avatar"] as? [String: Any] {
            overview.avatar = Trakt.picture(avatar["full"] as? String)
        }
        if let (data, status) = try? await send("users/me/stats", method: "GET", json: nil), status == 200, let stats = Self.object(data) {
            func watched(_ key: String) -> Int? { (stats[key] as? [String: Any])?["watched"] as? Int }
            overview.movies = watched("movies")
            overview.shows = watched("shows")
            overview.episodes = watched("episodes")
        }
        return overview
    }

    /// A page of the watch history, the newest first. `isLast`: nothing older follows.
    public func history(page: Int = 1) async throws -> (watches: [TraktWatch], isLast: Bool) {
        let (data, status) = try await send("sync/history", query: [
            URLQueryItem(name: "extended", value: "images"), URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(Self.historyPage)),
        ], method: "GET", json: nil)
        guard status == 200, let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw Failure.server(status) }
        return (rows.compactMap(TraktWatch.init), rows.count < Self.historyPage)
    }

    private static func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
}

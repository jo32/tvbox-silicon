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
    static let countedPages = 40

    /// The picture and the totals. A part Trakt doesn't answer is left out; throws only when signed out.
    public func overview() async throws -> TraktOverview {
        // One after the other: both may need the token refreshed, and signed out is told by the first.
        let settings = try await send("users/settings", method: "GET", json: nil)
        var overview = TraktOverview()
        let user = Self.object(settings.data)?["user"] as? [String: Any]
        if let images = user?["images"] as? [String: Any], let avatar = images["avatar"] as? [String: Any] {
            overview.avatar = Trakt.picture(avatar["full"] as? String)
        }
        // Trakt documents the totals under the account's own name (`users/{username}/stats`); `me` is not a
        // documented alias there, and the all-zero answer it gave is #10775. The settings just read carry the
        // name, so ask under it and keep `me` only for an answer without one. The log line (path shape, status,
        // counts; no name, no token) tells an alias that answers zeros from totals Trakt has yet to catch up.
        let name = (user?["username"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let path = name.map { "users/\($0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? $0)/stats" } ?? "users/me/stats"
        let shape = name == nil ? "users/me/stats" : "users/{username}/stats"
        let answer = try? await send(path, method: "GET", json: nil)
        if let answer, answer.status == 200, let stats = Self.object(answer.data) {
            func watched(_ key: String) -> Int? { (stats[key] as? [String: Any])?["watched"] as? Int }
            overview.movies = watched("movies")
            overview.shows = watched("shows")
            overview.episodes = watched("episodes")
            func count(_ value: Int?) -> String { value.map(String.init) ?? "-" }
            Diagnostics.shared.record(.info, "trakt",
                "stats \(shape) status=200 movies=\(count(overview.movies)) shows=\(count(overview.shows)) episodes=\(count(overview.episodes))")
        } else {
            Diagnostics.shared.record(.warning, "trakt", "stats \(shape) status=\(answer.map { String($0.status) } ?? "none")")
        }
        // Trakt answers zeros for some accounts that have a history (#10775, under either path): then the history is counted.
        if [overview.movies, overview.shows, overview.episodes].allSatisfy({ ($0 ?? 0) == 0 }), let counted = try await countedHistory() {
            overview.movies = counted.movies; overview.shows = counted.shows; overview.episodes = counted.episodes
        }
        return overview
    }

    /// The totals counted from the whole history, each movie, series and episode once. Nil when it is empty, longer than
    /// `countedPages`, or a page of it doesn't come: a part of it would be a wrong total.
    private func countedHistory() async throws -> (movies: Int, shows: Int, episodes: Int)? {
        var viewings: Set<Int> = [], movies: Set<String> = [], shows: Set<String> = [], episodes: Set<String> = []
        for page in 1...Self.countedPages {
            try Task.checkCancellation()
            guard let answer = try? await send("sync/history", query: [
                URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "limit", value: "250"),
            ], method: "GET", json: nil), answer.status == 200,
                  let rows = try? JSONSerialization.jsonObject(with: answer.data) as? [[String: Any]] else { return nil }
            // Trakt may send fewer rows than asked for, so only a page with nothing new is the end.
            let fresh = rows.compactMap(TraktWatch.init).filter { viewings.insert($0.id).inserted }
            if fresh.isEmpty {
                guard !viewings.isEmpty else { return nil }
                Diagnostics.shared.record(.info, "trakt", "stats counted from history viewings=\(viewings.count) movies=\(movies.count) shows=\(shows.count) episodes=\(episodes.count)")
                return (movies.count, shows.count, episodes.count)
            }
            for watch in fresh {
                if watch.isMovie { movies.insert(watch.work); continue }
                shows.insert(watch.work)
                episodes.insert("\(watch.work):\(watch.season ?? -1):\(watch.number ?? -1)")
            }
        }
        return nil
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

import Foundation

/// Anime on Bangumi: which of its entries an episode belongs to. Bangumi has an entry for each season (often for each half of
/// one) where TMDB has one series, so the day an episode aired is what tells them apart.
extension Bangumi {
    /// An episode or a film as TMDB has it.
    public struct Viewing: Sendable, Equatable {
        /// The work's own name first.
        public var names: [String]
        public var isMovie: Bool
        /// yyyy-MM-dd, the day it aired or opened.
        public var date: String?
        public var season: Int
        public var number: Int
        /// Its place among the episodes of all seasons.
        public var absolute: Int

        public init(names: [String], isMovie: Bool = false, date: String?, season: Int = 1, number: Int = 1, absolute: Int? = nil) {
            self.names = names; self.isMovie = isMovie; self.date = date
            self.season = season; self.number = number; self.absolute = absolute ?? number
        }

        /// Nil for what isn't animation, and for specials, which TMDB and Bangumi count differently.
        public init?(_ item: TraktScrobble.Item, details: TMDBMatch.Details) {
            let animated = details.genreItems.map { $0.contains { $0.id == 16 } } ?? details.genres.contains { ["动画", "動畫", "アニメーション", "애니메이션", "Animation"].contains($0) }
            guard animated else { return nil }
            let names = [details.originalName, details.name].filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            switch item {
            case .movie: self.init(names: names, isMovie: true, date: details.date)
            case .episode(_, let season, let number):
                guard season > 0, number > 0 else { return nil }
                let before = details.seasons.reduce(0) { $0 + ($1.number > 0 && $1.number < season ? $1.episodeCount : 0) }
                let episode = details.season?.number == season ? details.season?.episodes.first { $0.number == number } : nil
                // Some seasons count on from the one before on TMDB too.
                let countsOn = season > 1 && (details.season?.episodes.first?.number ?? 1) > 1
                self.init(names: names, date: episode?.airDate, season: season, number: number, absolute: countsOn ? number : before + number)
            }
        }
    }

    struct Episode: Sendable, Equatable {
        var id: Int
        /// Within its entry, from 1.
        var number: Double
        /// As the show counts it, often on across seasons.
        var sort: Double
        var date: String
        init?(_ object: [String: Any]) {
            guard let id = object["id"] as? Int else { return nil }
            self.id = id
            sort = (object["sort"] as? NSNumber)?.doubleValue ?? 0
            number = (object["ep"] as? NSNumber)?.doubleValue ?? sort
            date = object["airdate"] as? String ?? ""
        }
    }

    /// Days since 1970 of "2024-4-5"; nil for anything else.
    static func day(_ text: String?) -> Int? {
        let parts = (text ?? "").split(separator: "-").map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], year > 1900, (1...12).contains(month), (1...31).contains(day) else { return nil }
        // Counted from March, so the leap day comes last.
        let y = month > 2 ? year : year - 1, m = (month + 9) % 12
        return 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + day - 1 - 719_468
    }

    private static func isNamed(_ subject: Subject, _ viewing: Viewing) -> Bool {
        let wanted = viewing.names.map(TitleMatch.normalize)
        return subject.names.contains { wanted.contains(TitleMatch.normalize($0)) }
    }

    /// The entries that may have this episode, likeliest first: those named for the series that had started by then, television
    /// before the shorts that go with it, the newest first.
    static func seasons(of viewing: Viewing, in subjects: [Subject]) -> [Subject] {
        let wanted = viewing.names.map(TitleMatch.normalize).filter { $0.count > 1 }
        let aired = day(viewing.date)
        return subjects.filter { subject in
            guard subject.platform != "剧场版", subject.names.contains(where: { name in let own = TitleMatch.normalize(name); return wanted.contains { own.hasPrefix($0) } }) else { return false }
            guard let aired, let start = day(subject.date) else { return aired == nil || subject.date == nil }
            return start <= aired + 1
        }
        .sorted { a, b in
            func rank(_ s: Subject) -> (Int, Int, Int) { (s.platform == "TV" ? 1 : 0, day(s.date) ?? 0, isNamed(s, viewing) ? 1 : 0) }
            return rank(a) > rank(b)
        }
    }

    /// The film: the same name, opened within a year of TMDB's date (which may be another country's).
    static func film(_ viewing: Viewing, in subjects: [Subject]) -> Subject? {
        guard let opened = day(viewing.date) else { return nil }
        return subjects.filter { isNamed($0, viewing) && $0.chapters <= 1 }
            .compactMap { subject in day(subject.date).map { (subject, abs($0 - opened)) } }
            .filter { $0.1 <= 366 }.min { $0.1 < $1.1 }?.0
    }

    /// The episode among an entry's. Aired that day (a late show counts to the next one) and with its number, or alone on that
    /// day. `isSure` is false when only the day agrees: a series' shorts can air with it.
    static func episode(_ viewing: Viewing, in episodes: [Episode]) -> (id: Int, isSure: Bool)? {
        guard let aired = day(viewing.date) else { return nil }
        func away(_ episode: Episode) -> Int { day(episode.date).map { abs($0 - aired) } ?? .max }
        let near = episodes.filter { away($0) <= 1 }.sorted { away($0) < away($1) }
        let numbers = [Double(viewing.number), Double(viewing.absolute)]
        if let hit = near.first(where: { $0.number == numbers[0] || numbers.contains($0.sort) }) { return (hit.id, true) }
        let same = near.filter { away($0) == 0 }
        if same.count == 1 { return (same[0].id, false) }
        return near.count == 1 ? (near[0].id, false) : nil
    }

    /// Without a day to go by, or where a service showed it earlier than television: the first season under the very same name.
    static func firstSeason(_ viewing: Viewing, subject: Subject, episodes: [Episode]) -> Int? {
        guard viewing.season == 1, subject.platform == "TV" || subject.platform == "WEB", isNamed(subject, viewing),
              let episode = episodes.first(where: { $0.number == Double(viewing.number) }) else { return nil }
        if let aired = day(viewing.date), let there = day(episode.date), abs(aired - there) > 10 { return nil }
        return episode.id
    }
}

extension BangumiClient {
    /// Marks an episode, or a film, as watched. A series not collected yet starts being watched; one its viewer finished or gave
    /// up there stays so. True when there is nothing left to tell: sent, there already, or not on Bangumi.
    @discardableResult
    public func watched(_ viewing: Bangumi.Viewing) async throws -> Bool {
        guard user != nil else { throw Failure.signedOut }
        // TMDB may write the work's own name otherwise than Bangumi ("ワンピース", "ONE PIECE"): then its translated one finds it.
        for name in viewing.names.prefix(2) where try await watched(viewing, searching: name) { return true }
        Diagnostics.shared.record(.debug, "bangumi", "no entry for S\(viewing.season)E\(viewing.number)")
        return true
    }

    /// False when nothing under this name is it.
    private func watched(_ viewing: Bangumi.Viewing, searching name: String) async throws -> Bool {
        // Bangumi's search ranks loosely; what aired later can't be it.
        var filter: [String: Any] = ["type": [2]]
        if !viewing.isMovie, let day = Bangumi.day(viewing.date) {
            let limit = Date(timeIntervalSince1970: Double(day + 2) * 86400)
            filter["air_date"] = ["<" + limit.formatted(.iso8601.year().month().day())]
        }
        let body = try JSONSerialization.data(withJSONObject: ["keyword": name, "filter": filter])
        let (data, status) = try await call("v0/search/subjects", query: "limit=20", method: "POST", json: body, token: nil)
        guard status == 200, let rows = Self.object(data)?["data"] as? [[String: Any]] else { throw Failure.server(status) }
        let subjects = rows.compactMap(Bangumi.Subject.init)

        if viewing.isMovie {
            guard let film = Bangumi.film(viewing, in: subjects) else { return false }
            let old = try await collection(film.id)
            if old?.status == .finished || old?.status == .dropped { return true }
            try await write(film.id, ["type": Bangumi.Status.finished.rawValue], isNew: old == nil)
            return true
        }

        var likely: (subject: Int, episode: Int)?
        for subject in Bangumi.seasons(of: viewing, in: subjects).prefix(5) {
            let episodes = try await episodes(subject.id, around: viewing.absolute)
            if let hit = Bangumi.episode(viewing, in: episodes) {
                if hit.isSure { likely = (subject.id, hit.id); break }
                if likely == nil { likely = (subject.id, hit.id) }
            } else if likely == nil, let id = Bangumi.firstSeason(viewing, subject: subject, episodes: episodes) { likely = (subject.id, id) }
        }
        guard let likely else { return false }
        let old = try await collection(likely.subject)
        if old?.status == .finished || old?.status == .dropped { return true }
        if old?.status != .reading { try await write(likely.subject, ["type": Bangumi.Status.reading.rawValue], isNew: old == nil) }
        let mark = try JSONSerialization.data(withJSONObject: ["episode_id": [likely.episode], "type": 2] as [String: Any])
        guard let user else { throw Failure.signedOut }
        let (_, answer) = try await call("v0/users/-/collections/\(likely.subject)/episodes", method: "PATCH", json: mark, token: user.token)
        try check(answer)
        return true
    }

    /// An entry's episodes, specials aside: 200 of them around the one asked for, in a series with more.
    private func episodes(_ id: Int, around place: Int) async throws -> [Bangumi.Episode] {
        func page(_ offset: Int) async throws -> [Bangumi.Episode] {
            let (data, status) = try await call("v0/episodes", query: "subject_id=\(id)&type=0&limit=200&offset=\(offset)", token: user?.token)
            // Asked for past its end.
            if offset > 0, status == 400 || status == 404 { return [] }
            guard status == 200, let rows = Self.object(data)?["data"] as? [[String: Any]] else { throw Failure.server(status) }
            return rows.compactMap(Bangumi.Episode.init)
        }
        if place > 150 {
            let around = try await page(place - 100)
            if !around.isEmpty { return around }
        }
        return try await page(0)
    }
}

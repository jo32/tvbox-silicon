import Foundation

// MARK: Who watched a title
// Signed-in people share the titles they watch that matched TMDB (a movie, or a show as a whole), with a name and a
// picture; Discover's covers show the latest three and the title's Audience page lists everyone
// (yingxia-accounts src/social.ts). Nothing goes out in Incognito, from other profiles, or once sharing is off.

public enum Audience {
    /// One person in a title's audience.
    public struct Person: Codable, Hashable, Sendable {
        /// Their public profile's ID (`Audience.profile`); it never reveals the account. Nil from a server from before.
        public var id: String?
        public var name: String
        public var avatar: URL?
        /// Unix seconds of their latest report; only on the Audience page.
        public var last: Double?
        /// Percent of the movie, or of the episode they watched last.
        public var progress: Double?
        public var season: Int?
        public var episode: Int?
        /// "pro", "core" or "member" (Pro wins for someone who is both): Pro is marked in gold with a crown, Core in
        /// violet with sparkles, as on the member card.
        public var tier: String?
        public var isPro: Bool { tier == "pro" }
        public var isCore: Bool { tier == "core" }

        public init(id: String? = nil, name: String, avatar: URL?, last: Double? = nil, progress: Double? = nil, season: Int? = nil,
                    episode: Int? = nil, tier: String? = nil) {
            self.id = id; self.name = name; self.avatar = avatar; self.last = last; self.progress = progress
            self.season = season; self.episode = episode; self.tier = tier
        }

        /// The name, or a stand-in for an account without one.
        public var shownName: String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? L10n.text("Yingxia Viewer") : trimmed
        }
        public var finished: Bool { (progress ?? 0) >= 90 }
    }

    /// A cover's line-up: how many watched, and the latest three.
    public struct Summary: Codable, Hashable, Sendable {
        public var count: Int
        public var people: [Person]
        public init(count: Int, people: [Person]) { self.count = count; self.people = people }
    }

    /// One page of a title's whole audience, newest first.
    public struct Page: Codable, Sendable {
        public var work: String
        public var count: Int
        public var people: [Person]
        public var next: Int?
    }

    /// Someone's public profile, opened from an audience: their member card, how they earned their points, and the
    /// titles they watched lately (only while they share what they watch).
    public struct Profile: Codable, Sendable {
        public struct Points: Codable, Sendable, Equatable {
            public var total: Int
            public var days: Int
            public var sent: Int
            public var fixed: Int
            public var adopted: Int
            public var pullRequests: Int
        }
        public struct Watched: Codable, Sendable, Hashable {
            public var work: String
            public var last: Double
            public var progress: Double?
            public var season: Int?
            public var episode: Int?

            /// The TMDB title the work names; nil for one this app doesn't know.
            public var title: (type: TMDBMatch.MediaType, id: Int)? {
                let parts = work.split(separator: ":")
                guard parts.count == 2, let type = TMDBMatch.MediaType(rawValue: String(parts[0])), let id = Int(parts[1]) else { return nil }
                return (type, id)
            }
        }
        public struct WatchedList: Codable, Sendable {
            public var count: Int
            public var items: [Watched]
        }

        public var id: String
        public var name: String
        public var avatar: URL?
        /// "pro", "core" or "member".
        public var tier: String
        /// When Pro or Core ends; nil for life (or a member).
        public var tierUntil: Double?
        public var memberSince: Double?
        public var providers: [String]
        public var points: Points
        /// False when they hide what they watched; `watched` is nil then.
        public var history: Bool?
        public var watched: WatchedList?
    }

    public enum ProfileFailure: Error { case notShared, historyHidden }

    /// A person's public profile; `ProfileFailure.notShared` once they stopped sharing (or there is no such person).
    public static func profile(_ id: String, session: URLSession = .shared) async throws -> Profile {
        let (data, response) = try await session.data(from: AccountService.base.appending(path: "v1/people/\(id)"))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(Profile.self, from: data)
        case 404: throw ProfileFailure.notShared
        default: throw AccountService.Failure.failed
        }
    }

    /// One page of everything the person watched, newest first (`offset` from the page before's `next`).
    public struct History: Codable, Sendable {
        public var count: Int
        public var items: [Profile.Watched]
        public var next: Int?
    }

    public static func history(_ id: String, offset: Int = 0, session: URLSession = .shared) async throws -> History {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/people/\(id)/watched"), resolvingAgainstBaseURL: false)!
        if offset > 0 { parts.queryItems = [URLQueryItem(name: "offset", value: String(offset))] }
        let (data, response) = try await session.data(from: parts.url!)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(History.self, from: data)
        case 404: throw ProfileFailure.notShared
        case 403: throw ProfileFailure.historyHidden
        default: throw AccountService.Failure.failed
        }
    }

    /// `movie:<id>` or `tv:<id>`: the key a TMDB item already has (`TMDBCatalog.Item.key`).
    public static func work(_ type: TMDBMatch.MediaType, id: Int) -> String { "\(type.rawValue):\(id)" }

    public static let worksPerRequest = 40

    private struct Batch: Decodable { let works: [String: Summary] }

    /// The line-ups of up to 40 titles at once; titles nobody watched are missing from the answer.
    public static func summaries(_ works: [String], session: URLSession = .shared) async throws -> [String: Summary] {
        let list = Array(Set(works)).sorted().prefix(worksPerRequest)
        guard !list.isEmpty else { return [:] }
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/audience"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "works", value: list.joined(separator: ","))]
        let (data, response) = try await session.data(from: parts.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Batch.self, from: data).works
    }

    /// Everyone who watched the title, a page at a time (`offset` from the page before's `next`).
    public static func page(_ work: String, offset: Int = 0, session: URLSession = .shared) async throws -> Page {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/audience/\(work)"), resolvingAgainstBaseURL: false)!
        if offset > 0 { parts.queryItems = [URLQueryItem(name: "offset", value: String(offset))] }
        let (data, response) = try await session.data(from: parts.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Page.self, from: data)
    }

    /// What the player reports for a TMDB match: the title as a whole, and the episode in TMDB's numbering.
    public static func report(for item: TraktScrobble.Item) -> (work: String, season: Int?, episode: Int?) {
        switch item {
        case .movie(let id): (work(.movie, id: id), nil, nil)
        case .episode(let show, let season, let number): (work(.tv, id: show), season, number)
        }
    }
}

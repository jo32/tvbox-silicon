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

        /// The three of `count` people a cover shows after `turn` turns, front to back, as places in the newest-first list.
        /// Three or fewer never turn. The newest three show first, then the rest come in at the front one by one, round
        /// and round.
        public static func shown(of count: Int, turn: Int) -> [Int] {
            guard count > 3 else { return Array(0..<max(0, count)) }
            let order = [2, 1, 0] + Array(3..<count)
            return (0..<3).map { order[(turn + 2 - $0) % count] }
        }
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
            public var title: (type: TMDBMatch.MediaType, id: Int)? { Audience.title(of: work) }
        }
        /// A song they played lately.
        public struct Listened: Codable, Sendable, Hashable {
            public var key: String
            public var last: Double
            public var plays: Int
            public var info: MusicCommunity.Info
        }
        public struct ListenedList: Codable, Sendable {
            public var count: Int
            public var items: [Listened]
        }
        /// A novel or comic they read lately, and the chapter they reached.
        public struct Read: Codable, Sendable, Hashable, Identifiable {
            public var key: String
            /// "novel" or "comic".
            public var kind: String
            public var title: String
            public var author: String?
            public var cover: URL?
            public var last: Double
            public var chapter: Int?
            public var chapters: Int?
            public var id: String { key }
            public var isNovel: Bool { kind == "novel" }
        }
        public struct ReadList: Codable, Sendable {
            public var count: Int
            public var items: [Read]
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
        /// The newest 30 songs and books; nil when `history` is false, and from a server from before.
        public var listened: ListenedList?
        public var read: ReadList?
        /// The titles they recommend with a note, newest first (the newest 30); shown whatever `history` says. Nil from a
        /// server from before.
        public var recommendations: RecommendationList?
    }

    /// A title someone recommends, with what they wrote about it. One per person and title: recommending it again
    /// changes the note and keeps the ID (and so the link).
    public struct Recommendation: Codable, Hashable, Sendable, Identifiable {
        /// Ten letters and digits; the web page is `shareURL(recommendation:)`.
        public var id: String
        /// `movie:<TMDB id>` or `tv:<TMDB show id>`.
        public var work: String
        /// At most `Recommendation.noteLimit` characters; may be empty.
        public var note: String
        /// Unix seconds.
        public var created: Double
        public var updated: Double?

        public static let noteLimit = 500

        public init(id: String, work: String, note: String, created: Double, updated: Double? = nil) {
            self.id = id; self.work = work; self.note = note; self.created = created; self.updated = updated
        }

        public var title: (type: TMDBMatch.MediaType, id: Int)? { Audience.title(of: work) }
    }

    public struct RecommendationList: Codable, Sendable {
        public var count: Int
        public var items: [Recommendation]
        public init(count: Int, items: [Recommendation]) { self.count = count; self.items = items }
    }

    /// One page of everything a person recommends, newest first.
    public struct RecommendationPage: Codable, Sendable {
        public var count: Int
        public var items: [Recommendation]
        public var next: Int?
    }

    /// The TMDB title a work (`movie:603`, `tv:1399`) names; nil for one this app doesn't know.
    public static func title(of work: String) -> (type: TMDBMatch.MediaType, id: Int)? {
        let parts = work.split(separator: ":")
        guard parts.count == 2, let type = TMDBMatch.MediaType(rawValue: String(parts[0])), let id = Int(parts[1]) else { return nil }
        return (type, id)
    }

    // MARK: Sharing on the web
    // The website renders a person's profile (`/u/<id>`: what they watched and recommend) and one recommendation with
    // its note (`/r/<id>`) from the accounts server, so links open in any browser and unfurl in chat apps.

    public static var website: URL {
        #if DEBUG
        // QA: `-qaWebsite <url>`, a preview of the website.
        if let url = UserDefaults.standard.string(forKey: "qaWebsite").flatMap(URL.init(string:)) { return url }
        #endif
        return URL(string: "https://yingxia.getmegaportal.com")!
    }

    /// A person's public page; `person` is their profile ID (`Account.Social.id`, `Audience.Person.id`).
    public static func shareURL(person: String) -> URL { website.appending(path: "u/\(person)") }

    /// A recommendation's page, with the title, the note and who wrote it.
    public static func shareURL(recommendation: String) -> URL { website.appending(path: "r/\(recommendation)") }

    /// One page of everything the person recommends, newest first (`offset` from the page before's `next`).
    public static func recommendations(_ id: String, offset: Int = 0, fresh: Bool = false,
                                       session: URLSession = .shared) async throws -> RecommendationPage {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/people/\(id)/recommendations"), resolvingAgainstBaseURL: false)!
        var query: [URLQueryItem] = []
        if offset > 0 { query.append(URLQueryItem(name: "offset", value: String(offset))) }
        if fresh { query.append(URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970 * 1000)))) }
        if !query.isEmpty { parts.queryItems = query }
        var request = URLRequest(url: parts.url!)
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 16_000_000)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(RecommendationPage.self, from: data)
        case 404: throw ProfileFailure.notShared
        default: throw AccountService.Failure.failed
        }
    }

    public enum ProfileFailure: Error { case notShared, historyHidden }

    /// A person's public profile; `ProfileFailure.notShared` once they stopped sharing (or there is no such person).
    /// `fresh`: past the copies the edge and this device keep for two minutes, for the viewer's own just after a change.
    public static func profile(_ id: String, fresh: Bool = false, session: URLSession = .shared) async throws -> Profile {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/people/\(id)"), resolvingAgainstBaseURL: false)!
        if fresh { parts.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970 * 1000)))] }
        var request = URLRequest(url: parts.url!)
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 16_000_000)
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
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!)), session: session, maximumBytes: 16_000_000)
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
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Batch.self, from: data).works
    }

    /// Everyone who watched the title, a page at a time (`offset` from the page before's `next`).
    public static func page(_ work: String, offset: Int = 0, session: URLSession = .shared) async throws -> Page {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/audience/\(work)"), resolvingAgainstBaseURL: false)!
        if offset > 0 { parts.queryItems = [URLQueryItem(name: "offset", value: String(offset))] }
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Page.self, from: data)
    }

    /// What people watch on Yingxia lately: the works the most sharing people watched, hottest first.
    public struct Popular: Codable, Sendable {
        public struct Entry: Codable, Hashable, Sendable {
            public var work: String
            /// How many people watched it in the last `days`.
            public var count: Int
            public init(work: String, count: Int) { self.work = work; self.count = count }
            public var title: (type: TMDBMatch.MediaType, id: Int)? { Audience.title(of: work) }
        }
        public var days: Int
        public var works: [Entry]
    }

    /// The most watched titles of the last `days` (1-30), hottest first, at most 30 (yingxia-accounts GET /v1/popular).
    /// `reload`: past the device's HTTP cache (pull to refresh).
    public static func popular(days: Int = 7, reload: Bool = false, session: URLSession = .shared) async throws -> Popular {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/popular"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "days", value: String(days))]
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Popular.self, from: data)
    }

    /// The titles people write about most on Yingxia lately (recommendation notes), each with its newest notes.
    public struct Commented: Codable, Sendable {
        /// One note on a title, and who wrote it.
        public struct Note: Codable, Hashable, Sendable, Identifiable {
            /// The recommendation's ID (for reporting it).
            public var id: String
            public var note: String
            /// Unix seconds.
            public var created: Double
            public var updated: Double?
            public var person: Person
            public init(id: String, note: String, created: Double, updated: Double? = nil, person: Person) {
                self.id = id; self.note = note; self.created = created; self.updated = updated; self.person = person
            }
        }
        public struct Entry: Codable, Hashable, Sendable {
            public var work: String
            /// How many notes it got in the last `days`.
            public var count: Int
            /// The newest notes (at most 10, of any age), newest first.
            public var notes: [Note]
            public init(work: String, count: Int, notes: [Note]) { self.work = work; self.count = count; self.notes = notes }
            public var title: (type: TMDBMatch.MediaType, id: Int)? { Audience.title(of: work) }
        }
        public var days: Int
        public var works: [Entry]
    }

    /// The 20 titles with the most notes of the last `days` (1-90), most first (yingxia-accounts GET /v1/commented).
    /// `reload`: past the device's HTTP cache (pull to refresh).
    public static func commented(days: Int = 30, reload: Bool = false, session: URLSession = .shared) async throws -> Commented {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/commented"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "days", value: String(days))]
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Commented.self, from: data)
    }

    /// One page of the notes people wrote on a title, newest first (yingxia-accounts GET /v1/works/<work>/notes): the
    /// title's page shows them. Counted as on Most Commented (text, not hidden, the writer shares what they watch).
    public struct Notes: Codable, Sendable {
        public var work: String
        /// Every note on the title, not just this page's.
        public var count: Int
        public var notes: [Commented.Note]
        /// The offset of the next page; nil on the last.
        public var next: Int?
        public init(work: String, count: Int, notes: [Commented.Note], next: Int?) {
            self.work = work; self.count = count; self.notes = notes; self.next = next
        }
    }

    /// The notes on `work` (`movie:<id>` or `tv:<id>`), 30 a page (`offset` from the page before's `next`).
    /// `reload`: past the device's HTTP cache (after the viewer changed their own).
    public static func notes(_ work: String, offset: Int = 0, reload: Bool = false, session: URLSession = .shared) async throws -> Notes {
        var parts = URLComponents(url: AccountService.base.appending(path: "v1/works/\(work)/notes"), resolvingAgainstBaseURL: false)!
        if offset > 0 { parts.queryItems = [URLQueryItem(name: "offset", value: String(offset))] }
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountService.Failure.failed }
        return try JSONDecoder().decode(Notes.self, from: data)
    }

    /// What the player reports for a TMDB match: the title as a whole, and the episode in TMDB's numbering.
    public static func report(for item: TraktScrobble.Item) -> (work: String, season: Int?, episode: Int?) {
        switch item {
        case .movie(let id): (work(.movie, id: id), nil, nil)
        case .episode(let show, let season, let number): (work(.tv, id: show), season, number)
        }
    }
}

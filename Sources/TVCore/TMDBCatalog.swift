import Foundation

/// TMDB catalogs served by the same credential-holding Worker as title matching.
public enum TMDBCatalog {
    public enum Feed: String, Codable, CaseIterable, Sendable {
        case trending, movies, television, onTheAir, nowPlaying, upcoming, topMovies, topTelevision, animation, chinese, korean, variety
        case family, kids, netflix, disney, appleTV, hbo, primeVideo, paramountPlus, warner, universal, paramount, sony, waltDisney
        /// Discover's featured carousel: IMDb's popular charts mixed with Douban's hot lists, as TMDB titles (#631).
        case featured
    }

    public struct Item: Codable, Hashable, Sendable, Identifiable {
        public let id: Int
        public let mediaType: TMDBMatch.MediaType
        public let name: String
        public let originalName: String
        public let year: Int?
        public let date: String?
        public let overview: String
        public let poster: URL?
        public let backdrop: URL?
        public let rating: Double?
        /// How many votes `rating` comes from. Absent in older caches.
        public var votes: Int?
        public let genreIDs: [Int]
        /// Other sites' scores (IMDb, Trakt, Rotten Tomatoes…), when the Worker has them. Absent in older caches.
        public var ratings: ExternalRatings?
        public var key: String { "\(mediaType.rawValue):\(id)" }
        /// As shown, in the app's script (`ContentText`): TMDB is asked for zh-TW, but a title with no
        /// Traditional translation falls back to Simplified, and Discover showed it as it came.
        public var displayName: String { ContentText.display(name) }
        public var displayOverview: String { ContentText.display(overview) }

        public init(id: Int, mediaType: TMDBMatch.MediaType, name: String, originalName: String, year: Int?, overview: String,
                    poster: URL?, backdrop: URL?, rating: Double?, genreIDs: [Int], date: String? = nil, ratings: ExternalRatings? = nil,
                    votes: Int? = nil) {
            self.id = id; self.mediaType = mediaType; self.name = name; self.originalName = originalName
            self.year = year; self.overview = overview; self.poster = poster; self.backdrop = backdrop
            self.rating = rating; self.genreIDs = genreIDs; self.date = date; self.ratings = ratings
            self.votes = votes
        }
    }

    public struct Page: Codable, Sendable {
        public let items: [Item]
        public let page: Int
        public let totalPages: Int
    }
}

extension TMDBCatalog.Item {
    /// This title as a fresh list brings it, keeping the kept list's name when the fresh answer has no
    /// translation for it: TMDB then answers with the original name, and a shelf that showed the kept
    /// Chinese name flipped to English half a second in, refresh answering the same (#10754). Everything
    /// else is the fresh title's; a fresh translation of its own replaces as before.
    public func keepingKeptName(from kept: TMDBCatalog.Item?) -> TMDBCatalog.Item {
        guard name == originalName, !name.hasChinese, let kept, kept.key == key, kept.name.hasChinese else { return self }
        return TMDBCatalog.Item(id: id, mediaType: mediaType, name: kept.name, originalName: originalName,
                                year: year, overview: overview, poster: poster, backdrop: backdrop,
                                rating: rating, genreIDs: genreIDs, date: date, ratings: ratings, votes: votes)
    }
}

extension Array where Element == TMDBCatalog.Item {
    /// A fresh list with kept names held as above, matched by key; order and new titles as they came.
    public func keepingKeptNames(from kept: [TMDBCatalog.Item]) -> [TMDBCatalog.Item] {
        guard !kept.isEmpty else { return self }
        let byKey = Dictionary(kept.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return map { $0.keepingKeptName(from: byKey[$0.key]) }
    }
}

extension TMDBCatalog.Page {
    /// A fresh page keeping the kept page's names as above (#10754).
    public func keepingKeptNames(from kept: TMDBCatalog.Page?) -> TMDBCatalog.Page {
        guard let kept else { return self }
        return TMDBCatalog.Page(items: items.keepingKeptNames(from: kept.items), page: page, totalPages: totalPages)
    }
}

private extension String {
    var hasChinese: Bool {
        unicodeScalars.contains { (0x3400...0x4DBF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
    }
}

extension TMDBCatalog {
    public struct Person: Codable, Sendable, Identifiable {
        public let id: Int
        public let name: String
        public let profile: URL?
        public let works: [Item]
    }

    public struct Brand: Codable, Sendable, Identifiable {
        public let feed: Feed
        public let name: String
        public let logo: URL?
        public var id: Feed { feed }
    }

    public struct Collections: Codable, Sendable {
        public let people: [Person]
        public let networks: [Brand]
        public let companies: [Brand]

        public init(people: [Person], networks: [Brand], companies: [Brand]) {
            self.people = people; self.networks = networks; self.companies = companies
        }

        /// A brand whose feed this build doesn't know is skipped, not a failure of the whole answer: up to 1.8.57
        /// one new brand from the Worker blanked people, networks and studios alike (#8057).
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            people = try values.decode([Person].self, forKey: .people)
            networks = try values.decode([Lenient<Brand>].self, forKey: .networks).compactMap(\.value)
            companies = try values.decode([Lenient<Brand>].self, forKey: .companies).compactMap(\.value)
        }

        private struct Lenient<Value: Decodable>: Decodable {
            let value: Value?
            init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
        }
    }

    /// `reload`: past the device's HTTP cache (pull to refresh).
    public static func collections(language: String = TMDBMatch.language, reload: Bool = false, session: URLSession = .shared) async throws -> Collections {
        var parts = URLComponents(url: TMDBMatch.base.appending(path: "catalog/collections"), resolvingAgainstBaseURL: false)!
        // `brands=2`: this build skips brands it doesn't know, so the Worker may send the later ones (Prime Video, Paramount+, Disney).
        parts.queryItems = [URLQueryItem(name: "language", value: language), URLQueryItem(name: "brands", value: "2")]
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy, timeoutInterval: 30)), session: session, maximumBytes: 16_000_000)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Collections.self, from: data)
    }

    /// `reload`: past the device's HTTP cache (pull to refresh).
    public static func page(_ feed: Feed, page: Int = 1, language: String = TMDBMatch.language, reload: Bool = false, session: URLSession = .shared) async throws -> Page {
        var parts = URLComponents(url: TMDBMatch.base.appending(path: "catalog"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "feed", value: feed.rawValue), URLQueryItem(name: "page", value: String(page)),
                            URLQueryItem(name: "language", value: language)]
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.cachePolicy = reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
        ServerPass.sign(&request)
        let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 16_000_000)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw TMDBMatch.Failure(code: "http", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(Page.self, from: data)
    }
}

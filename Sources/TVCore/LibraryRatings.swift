import Foundation
import Observation

/// Other sites' scores for the viewer's own titles (followed series, favorited movies), which are kept without any, so
/// Discover's rows of them showed none. The Worker's `POST /v1/ratings` answers for up to 60 at once from what it has
/// kept for the lists (Trakt's, and Douban's for titles nobody else scores) and asks those sites for a few more each
/// time; titles still without scores are asked again shortly, then after 10 minutes. Answers are kept a day, on disk.
@MainActor @Observable public final class LibraryRatings {
    public static let shared = LibraryRatings()

    public struct Title: Codable, Hashable, Sendable {
        public let type: TMDBMatch.MediaType
        public let id: Int
        public let name: String
        public let originalName: String
        public let year: Int?
        public var key: String { "\(type.rawValue):\(id)" }
        public init(type: TMDBMatch.MediaType, id: Int, name: String, originalName: String = "", year: Int? = nil) {
            self.type = type; self.id = id; self.name = name; self.originalName = originalName; self.year = year
        }
    }

    public private(set) var ratings: [String: ExternalRatings] = [:]
    @ObservationIgnored private var checked: [String: Date] = [:]
    @ObservationIgnored private var asking: Set<String> = []
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let base: URL
    @ObservationIgnored var retryDelay: Duration = .seconds(4)

    static let keep: TimeInterval = 86400
    static let missKeep: TimeInterval = 600
    static let limit = 60

    private struct Saved: Codable { var ratings: [String: ExternalRatings]; var checked: [String: Date] }

    public convenience init(file: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appending(path: "library-ratings.json"),
                            session: URLSession = .shared) {
        self.init(file: file, session: session, base: TMDBMatch.base)
    }

    init(file: URL?, session: URLSession, base: URL) {
        self.file = file; self.session = session; self.base = base
        if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            ratings = saved.ratings; checked = saved.checked
        }
    }

    public func ratings(_ type: TMDBMatch.MediaType, _ id: Int) -> ExternalRatings? { ratings["\(type.rawValue):\(id)"] }

    /// Asks for the titles not asked lately; twice when some come back without scores, as the Worker fetches them.
    public func load(_ titles: [Title], now: Date = .now) async {
        var due: [Title] = []
        for title in titles where !asking.contains(title.key) && !due.contains(title) {
            if let at = checked[title.key], now.timeIntervalSince(at) < (ratings[title.key] == nil ? Self.missKeep : Self.keep) { continue }
            due.append(title)
        }
        due = Array(due.prefix(Self.limit))
        guard !due.isEmpty else { return }
        asking.formUnion(due.map(\.key))
        defer { asking.subtract(due.map(\.key)) }
        for attempt in 0..<2 {
            guard let answer = try? await fetch(due) else { return }
            for title in due {
                checked[title.key] = now
                if let value = answer[title.key] ?? nil { ratings[title.key] = value }
            }
            save()
            guard attempt == 0, due.contains(where: { ratings[$0.key] == nil }) else { break }
            try? await Task.sleep(for: retryDelay)
            if Task.isCancelled { break }
        }
    }

    private func fetch(_ titles: [Title]) async throws -> [String: ExternalRatings?] {
        struct Body: Encodable { let titles: [Title] }
        struct Answer: Decodable { let ratings: [String: ExternalRatings?] }
        var request = URLRequest(url: base.appending(path: "ratings"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONEncoder().encode(Body(titles: titles))
        ServerPass.sign(&request)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Answer.self, from: data).ratings
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(Saved(ratings: ratings, checked: checked)) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

extension FollowedShow {
    /// Its own kind: the list holds films too (#9110), and a film and a series that share a TMDB id are scored apart.
    public var ratingTitle: LibraryRatings.Title {
        .init(type: mediaType, id: id, name: name, originalName: originalName, year: year)
    }
}

extension FollowedTitle {
    public var ratingTitle: LibraryRatings.Title { .init(type: .movie, id: id, name: name, originalName: originalName, year: year) }
}

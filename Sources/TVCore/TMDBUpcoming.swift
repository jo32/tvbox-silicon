import Foundation

/// What is coming out, films and series together, and how soon (#9110): the Worker's `GET /v1/catalog/upcoming`, which
/// asks TMDB's discover for each region's release dates and air dates. A catalog rail has no date readers plan around,
/// so this is a shape of its own rather than another `Catalog.Feed`.
public struct TMDBUpcoming: Codable, Sendable {
    public let items: [TMDBCatalog.Item]
    /// The window the answer covers, "yyyy-MM-dd", and the country whose dates these are.
    public let from: String
    public let to: String
    public let region: String

    public init(items: [TMDBCatalog.Item], from: String, to: String, region: String) {
        self.items = items; self.from = from; self.to = to; self.region = region
    }
}

extension TMDBUpcoming {
    /// The country whose dates the list is in, from the app's language: the same choice the airing calendar makes
    /// (`TMDBCalendar.Region.preferred`), in ISO codes TMDB knows.
    public static var preferredRegion: String { region(for: L10n.resolvedLanguage()) }

    /// The region of a language, named so a kept answer can be found again by the language it was asked in.
    public static func region(for language: String) -> String {
        switch language {
        case "zh-Hans": "CN"
        case "zh-Hant": "HK"
        case "ja": "JP"
        case "ko": "KR"
        default: "US"
        }
    }

    /// `reload`: past the device's HTTP cache (pull to refresh).
    public static func list(region: String = preferredRegion, language: String = TMDBMatch.language, reload: Bool = false,
                            session: URLSession = .shared) async throws -> TMDBUpcoming {
        var parts = URLComponents(url: TMDBMatch.base.appending(path: "catalog/upcoming"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "region", value: region), URLQueryItem(name: "language", value: language)]
        var request = URLRequest(url: parts.url!, timeoutInterval: 30)
        request.cachePolicy = reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
        ServerPass.sign(&request)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw TMDBMatch.Failure(code: "http", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return try JSONDecoder().decode(TMDBUpcoming.self, from: data)
    }
}

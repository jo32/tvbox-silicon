import Foundation

/// This week's airing calendar from our Worker (Services/tmdb-match, `GET /v1/calendar`): anime from Bangumi, series
/// from TMDB, each with fallbacks there (AniList, bangumi-data; TVmaze) and the last good copy when all fail.
/// Days run Monday to Sunday in China time (`timeZone`); `airsAt` is an exact time where the source knows it.
public enum TMDBCalendar {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable { case anime, tv }

    /// Series by where they're made (the Worker's REGIONS).
    public enum Region: String, Codable, CaseIterable, Hashable, Sendable {
        case all, cn, hktw, us, jp, kr, gb
        /// Discover's chosen series region is a local profile preference; older installs keep All.
        public static let preferenceKey = "discover.airingSeriesRegion"
        public static func saved(in defaults: UserDefaults) -> Region {
            defaults.string(forKey: preferenceKey).flatMap(Region.init(rawValue:)) ?? .all
        }
        /// Keep the old All cache name; never seed a filtered shelf with another region's answer.
        public var discoverCacheList: String { "calendar.tv.\(rawValue)" }

        /// The viewer's own, by the app's language.
        public static var preferred: Region {
            switch L10n.resolvedLanguage() {
            case "zh-Hans": .cn
            case "zh-Hant": .hktw
            case "ja": .jp
            case "ko": .kr
            default: .us
            }
        }
    }

    public struct Link: Codable, Hashable, Sendable {
        public let site: String
        public let name: String
        public let url: URL
    }

    public struct Work: Codable, Hashable, Sendable {
        public let type: TMDBMatch.MediaType
        public let id: Int
        public let season: Int?
    }

    public struct Item: Codable, Hashable, Sendable, Identifiable {
        public let title: String
        public let originalTitle: String
        public let cover: URL?
        /// ISO 8601 with milliseconds, as the Worker writes it; `airDate` parses it.
        public let airsAt: String?
        public let episode: Int?
        public let season: Int?
        public let rating: Double?
        public let network: String?
        /// The start of the synopsis (TV), when the source has one.
        public let overview: String?
        /// bgm.tv subject.
        public let bangumi: Int?
        /// The TMDB work, which the Discover detail page opens.
        public let tmdb: Work?
        public let links: [Link]
        /// Other sites' scores for the TMDB work, when the Worker has them.
        public var ratings: ExternalRatings? = nil

        public var airDate: Date? {
            airsAt.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }
        }
        /// Two Bangumi subjects can share a TMDB series (a dub, a split season), so Bangumi's ID comes first.
        public var id: String {
            if let bangumi { return "bgm:\(bangumi)" }
            if let tmdb { return "tmdb:\(tmdb.type.rawValue):\(tmdb.id)" }
            return "\(title)|\(airsAt ?? "")"
        }
        /// Where it airs, as the source names it: the network, or the first site that streams it (#5840).
        public var platform: String? {
            [network, links.first?.name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
        public var bangumiPage: URL? { bangumi.flatMap { URL(string: "https://bgm.tv/subject/\($0)") } }
    }

    public struct Day: Codable, Hashable, Sendable, Identifiable {
        /// YYYY-MM-DD in `Week.timeZone`.
        public let date: String
        /// 1 = Monday … 7 = Sunday.
        public let weekday: Int
        public let items: [Item]
        public var id: String { date }

        /// The day's platforms, those with the most titles first and then by name (#5840).
        public var platforms: [String] {
            Dictionary(grouping: items.compactMap(\.platform), by: \.self)
                .sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.map(\.key)
        }
        /// The day's titles on one platform; all of them for nil, or for a platform this day doesn't have.
        public func items(on platform: String?) -> [Item] {
            guard let platform, items.contains(where: { $0.platform == platform }) else { return items }
            return items.filter { $0.platform == platform }
        }
    }

    public struct Credit: Codable, Hashable, Sendable {
        public let name: String
        public let url: URL
    }

    public struct Week: Codable, Sendable {
        public let kind: Kind
        /// Where the list came from: bangumi, anilist, bangumi-data, tmdb or tvmaze.
        public let source: String
        /// Not the kind's first choice.
        public let fallback: Bool
        /// Every source failed: this is an older copy moved onto this week.
        public let stale: Bool
        public let timeZone: String
        public let days: [Day]
        /// Shown with the calendar, as the sources' licenses ask.
        public let attribution: [Credit]

        /// Today's day of the week, in the calendar's time zone.
        public func today(_ now: Date = Date()) -> Day? {
            days.first { $0.date == dayString(now) }
        }

        /// Whether this week still covers today. A week cached before the Monday rollover no longer does,
        /// so a view that kept one should fetch a fresh copy instead of showing last week's titles.
        public func current(_ now: Date = Date()) -> Bool {
            days.contains { $0.date == dayString(now) }
        }

        /// YYYY-MM-DD for `now`, in the calendar's time zone.
        private func dayString(_ now: Date) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
            let parts = calendar.dateComponents([.year, .month, .day], from: now)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        }
    }

    /// Debug builds can point the calendar alone at a local Worker: `-qaCalendar http://127.0.0.1:8799/v1/`.
    static var base: URL {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "qaCalendar"), let url = URL(string: value) { return url }
        #endif
        return TMDBMatch.base
    }

    /// `region` is for series; anime ignores it. `reload`: past the device's HTTP cache (pull to refresh).
    public static func week(_ kind: Kind, region: Region = .preferred, language: String = TMDBMatch.language, reload: Bool = false,
                            session: URLSession = .shared) async throws -> Week {
        var parts = URLComponents(url: base.appending(path: "calendar"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "kind", value: kind.rawValue), URLQueryItem(name: "language", value: language)]
        if kind == .tv { parts.queryItems!.append(URLQueryItem(name: "region", value: region.rawValue)) }
        let (data, response) = try await session.data(for: ServerPass.signed(URLRequest(url: parts.url!, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy,
                                                                      timeoutInterval: 30)))
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw TMDBMatch.Failure(code: "http", message: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        #if DEBUG
        // A Worker under `wrangler dev --remote` sees the production host, so the covers it serves name that host.
        if base != TMDBMatch.endpoint, let text = String(data: data, encoding: .utf8) {
            let local = text.replacingOccurrences(of: TMDBMatch.endpoint.absoluteString + "cover/", with: base.absoluteString + "cover/")
            return try JSONDecoder().decode(Week.self, from: Data(local.utf8))
        }
        #endif
        return try JSONDecoder().decode(Week.self, from: data)
    }
}

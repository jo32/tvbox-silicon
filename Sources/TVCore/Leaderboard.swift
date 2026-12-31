import Foundation

/// The points leaderboards of Settings › Points Leaderboard (#6855; the private yingxia-accounts repo src/leaderboard.ts):
/// the 50 people with the most points, all time or in the last 30 days, and with a session the viewer's own rank.
/// People are listed by default and can leave in Settings › Account. A row carries only what audiences already show: a
/// display name, the picture, Pro or Core, and the profile ID.
public struct Leaderboard: Codable, Sendable, Equatable {
    public enum Period: String, Codable, Sendable, CaseIterable, Identifiable {
        case allTime = "all"
        /// The last 30 days, today included (days start at midnight UTC+8, as points do).
        case lastMonth = "30d"
        public var id: String { rawValue }
    }

    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        /// 1 for the most points; people with the same points share a rank (1, 1, 3).
        public var rank: Int
        /// Their public profile's ID (a hash; it never reveals the account).
        public var id: String
        public var name: String
        public var avatar: URL?
        /// "pro", "core" or "member".
        public var tier: String?
        public var points: Int
        /// Whether their profile opens (they share what they watch).
        public var profile: Bool?

        public init(rank: Int, id: String, name: String, avatar: URL? = nil, tier: String? = nil, points: Int, profile: Bool? = nil) {
            self.rank = rank; self.id = id; self.name = name; self.avatar = avatar; self.tier = tier; self.points = points; self.profile = profile
        }

        public var opensProfile: Bool { profile ?? false }
        /// As an audience lists them: the picture, the stand-in name and the Pro or Core ring.
        public var person: Audience.Person { Audience.Person(id: opensProfile ? id : nil, name: name, avatar: avatar, tier: tier) }
    }

    /// The viewer: their points in the period, and their rank (nil when they left the leaderboards or have no points).
    public struct Me: Codable, Sendable, Equatable {
        public var id: String
        public var points: Int
        public var rank: Int?
        public var shown: Bool
        public init(id: String, points: Int, rank: Int?, shown: Bool) { self.id = id; self.points = points; self.rank = rank; self.shown = shown }
    }

    public var period: Period
    /// 30 for the last 30 days; nil for all time.
    public var days: Int?
    /// How many people are ranked (the list shows the first 50).
    public var count: Int
    /// Unix seconds when the server counted the list (it keeps it for 10 minutes).
    public var updated: Double?
    public var people: [Entry]
    public var me: Me?

    public init(period: Period, days: Int? = nil, count: Int, updated: Double? = nil, people: [Entry], me: Me? = nil) {
        self.period = period; self.days = days; self.count = count; self.updated = updated; self.people = people; self.me = me
    }

    /// The viewer's row, shown pinned under the list: only when they have a rank and aren't in the list already.
    public var pinnedMe: Me? {
        guard let me, me.rank != nil, !people.contains(where: { $0.id == me.id }) else { return nil }
        return me
    }

    /// The viewer's place among everyone ranked, as "23 of 4812" (#8491); nil without a place. Everyone ranked is who has
    /// points in the period and shows on the leaderboards, which isn't everyone who uses the app.
    public var standing: String? {
        guard let me, me.shown, let rank = me.rank, count >= rank else { return nil }
        return L10n.text("%lld of %lld", rank, count)
    }

    /// Whether a row is the viewer's own.
    public func isMine(_ entry: Entry) -> Bool { me?.id == entry.id }

    public static func address(_ period: Period) -> URL {
        AccountService.base.appending(path: "v1/leaderboard").appending(queryItems: [URLQueryItem(name: "period", value: period.rawValue)])
    }

    /// The list, with the viewer's rank when `token` is a session.
    public static func fetch(_ period: Period, token: String?, session: URLSession = .shared) async throws -> Leaderboard {
        var request = URLRequest(url: address(period), timeoutInterval: 20)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: session, maximumBytes: 8_000_000)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw TVError.http(http.statusCode) }
        return try JSONDecoder().decode(Leaderboard.self, from: data)
    }
}

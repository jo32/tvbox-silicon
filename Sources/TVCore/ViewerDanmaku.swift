import CryptoKit
import Foundation

/// Danmaku Yingxia's viewers send each other (yingxia-accounts src/danmaku.ts): a short comment at a moment of a film or
/// episode. Anyone reads them; sending, reporting and deleting need a Yingxia account. The server shows no names.
public enum ViewerDanmaku {
    /// Show other viewers' comments, on by default.
    public static let enabledKey = "danmakuViewers"
    /// The server has them: remembered, so Settings offers the switch only once it does.
    public static let openKey = "danmakuViewersOpen"
    /// The color last sent in.
    public static let colorKey = "danmakuSendColor"
    private static let hiddenKey = "danmakuHiddenPeople"
    public static let textLimit = 50
    /// White, then Bilibili's usual ones.
    public static let colors: [UInt32] = [0xFFFFFF, 0xFE0302, 0xFF7204, 0xFFD302, 0x00CD00, 0x89D5FF, 0xCC0273]

    public static var note: String {
        L10n.text("Shows what other Yingxia viewers sent to the same video, without their names. To find it, the title's TMDB number and a fingerprint of its name and episode are sent to Yingxia's server, never the source or its address.")
    }

    public static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    public struct Comment: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        /// Seconds into the video.
        public let at: Double
        public let text: String
        public let color: UInt32
        /// Whose it is: a hash, the same for everything one person sends, that leads to no account.
        public let by: String
        public init(id: String, at: Double, text: String, color: UInt32, by: String) {
            self.id = id; self.at = at; self.text = text; self.color = color; self.by = by
        }
    }

    /// How the server knows a video: its TMDB number when it is matched, and a fingerprint of its plain title, season and
    /// episode, as many titles aren't. Neither names the source, a file or an address.
    public struct Video: Sendable, Equatable {
        public var title: String?
        public var work: String?
        public init(title: String?, work: String?) { self.title = title; self.work = work }

        /// Nil when the names say too little to tell the video from others: a drive folder called "4K".
        public init?(_ context: PlaybackHistoryContext, hint: DanmakuQuery.Hint? = nil, media: PlaybackSkipLookup.Media? = nil) {
            title = Self.fingerprint(DanmakuQuery(context, hint: hint), episodeName: context.episodeName)
            work = media.flatMap { media in
                guard let id = media.tmdbID, id > 0 else { return nil }
                if media.isMovie { return "movie:\(id)" }
                guard let season = media.season, let episode = media.episode else { return nil }
                return "tv:\(id)/\(season)/\(episode)"
            }
            if title == nil, work == nil { return nil }
        }

        static func fingerprint(_ query: DanmakuQuery, episodeName: String) -> String? {
            let name = CatalogDanmakuMatcher.normalized(query.title)
            guard query.hasTitle, !name.isEmpty else { return nil }
            let part: String
            if query.isMovie { part = "movie" }
            else if let episode = query.episode { part = "s\(query.season ?? 1)e\(episode)\(query.part)\(query.cut)" }
            else {
                // A special named in words only.
                let episode = CatalogDanmakuMatcher.normalized(episodeName)
                guard !episode.isEmpty else { return nil }
                part = "s\(query.season ?? 1):\(episode)"
            }
            return SHA256.hash(data: Data("danmaku\n\(name)\n\(part)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        }

        /// With the video page's TMDB match (`TMDBMatchStore.key`) when it has one.
        public static func lookUp(_ context: PlaybackHistoryContext, matchKey: String?) async -> Self? {
            guard TMDBMatch.enabled, let matchKey else { return Self(context) }
            let choice = await TMDBMatchStore.shared.choice(for: matchKey)
            let answer = await TMDBMatchStore.shared.kept(for: matchKey)
            let media = PlaybackSkipLookup.Media.match(answer: answer, choice: choice).flatMap {
                PlaybackSkipLookup.Media(match: $0, details: answer?.details, episodeName: context.episodeName, duration: 1)
            }
            return Self(context, hint: DanmakuQuery.Hint(answer: answer, choice: choice), media: media)
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case tooLong, refused, duplicate, tooFast, muted(until: Date), signedOut, failed
        public var errorDescription: String? {
            switch self {
            case .tooLong: L10n.text("Keep it to %lld characters.", textLimit)
            case .refused: L10n.text("This can't be sent. Links, contact details and ads aren't allowed.")
            case .duplicate: L10n.text("You've already sent this to this video.")
            case .tooFast: L10n.text("You're sending too quickly. Wait a moment and try again.")
            case .muted(let until): L10n.text("You can't send danmaku until %@, because several of your comments were reported.", until.formatted(date: .abbreviated, time: .omitted))
            case .signedOut: L10n.text("You've been signed out. Sign in again.")
            case .failed: L10n.text("Couldn't reach the server. Please try again.")
            }
        }
    }

    private struct Answer: Decodable { let comments: [Comment] }
    private struct Sent: Decodable { let comment: Comment }
    private struct Refusal: Decodable { let error: String; let until: Double? }

    /// The video's comments by time, or nil when the server has none of this (yet, or switched off).
    public static func comments(for video: Video) async throws -> [Comment]? {
        var address = URLComponents(url: AccountService.base.appending(path: "v1/danmaku"), resolvingAgainstBaseURL: false)!
        address.queryItems = [video.title.map { URLQueryItem(name: "title", value: $0) }, video.work.map { URLQueryItem(name: "work", value: $0) }].compactMap { $0 }
        let request = URLRequest(url: address.url!, timeoutInterval: 15)
        let (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: URLSession.shared, maximumBytes: 8_000_000)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return try JSONDecoder().decode(Answer.self, from: data).comments
        case 404: return nil
        default: throw Failure.failed
        }
    }

    public static func send(_ text: String, at time: Double, color: UInt32, to video: Video, token: String) async throws -> Comment {
        var body: [String: Any] = ["text": text, "at": max(0, time), "color": Int(color)]
        body["title"] = video.title; body["work"] = video.work
        return try JSONDecoder().decode(Sent.self, from: try await call("v1/me/danmaku", "POST", body, token)).comment
    }

    public static func delete(_ id: String, token: String) async throws { _ = try await call("v1/me/danmaku/\(id)", "DELETE", nil, token) }

    /// Enough people's reports hide a comment from everyone.
    public static func report(_ id: String, token: String) async throws { _ = try await call("v1/danmaku/\(id)/report", "POST", [:], token) }

    private static func call(_ path: String, _ method: String, _ body: [String: Any]?, _ token: String) async throws -> Data {
        var request = URLRequest(url: AccountService.base.appending(path: path), timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedHTTPData.load(ServerPass.signed(request), session: URLSession.shared, maximumBytes: 8_000_000) } catch { throw Failure.failed }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return data }
        let refusal = try? JSONDecoder().decode(Refusal.self, from: data)
        throw failure(status: status, code: refusal?.error ?? "", until: refusal?.until)
    }

    static func failure(status: Int, code: String, until: Double? = nil) -> any Error {
        switch (status, code) {
        // The account store signs out on this one and asks again.
        case (401, _): AccountService.Failure.signedOut
        case (400, "text_too_long"): Failure.tooLong
        case (400, "text_refused"), (400, "bad_text"): Failure.refused
        case (403, "muted"): Failure.muted(until: Date(timeIntervalSince1970: until ?? Date().timeIntervalSince1970 + 86_400))
        case (409, _): Failure.duplicate
        case (429, _): Failure.tooFast
        default: Failure.failed
        }
    }

    // MARK: Whether the server has them

    private static let closedKey = "danmakuViewersClosedAt"
    /// Told there are none (`comments(for:)` nil), the app leaves the server alone for a while instead of asking with
    /// every video.
    public static func mayAsk(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let closed = defaults.object(forKey: closedKey) as? Date else { return true }
        return !(0..<6 * 3600).contains(now.timeIntervalSince(closed))
    }
    public static func answered(open: Bool, now: Date = Date(), defaults: UserDefaults = .standard) {
        if open { defaults.removeObject(forKey: closedKey) } else { defaults.set(now, forKey: closedKey) }
        if defaults.bool(forKey: openKey) != open { defaults.set(open, forKey: openKey) }
    }

    // MARK: People hidden on this device

    public static var hiddenPeople: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue.sorted().suffix(500)), forKey: hiddenKey) }
    }

    /// The comments as the player draws them. `mine` are the ones sent from here, which get a frame.
    public static func rendered(_ comments: [Comment], mine: Set<String>, hidden: Set<String>) -> [Danmaku] {
        comments.filter { mine.contains($0.id) || !hidden.contains($0.by) }.sorted { $0.at < $1.at }.map {
            Danmaku(time: $0.at, position: .scroll, color: $0.color, text: $0.text,
                    viewer: .init(id: $0.id, by: $0.by, mine: mine.contains($0.id)))
        }
    }

    /// Two tracks, each by time, as one by time; at the same moment the first one's comes first.
    public static func merge(_ first: [Danmaku], _ second: [Danmaku]) -> [Danmaku] {
        guard !second.isEmpty else { return first }
        guard !first.isEmpty else { return second }
        var merged: [Danmaku] = []
        merged.reserveCapacity(first.count + second.count)
        var index = 0
        for comment in first {
            while index < second.count, second[index].time < comment.time { merged.append(second[index]); index += 1 }
            merged.append(comment)
        }
        merged.append(contentsOf: second[index...])
        return merged
    }
}

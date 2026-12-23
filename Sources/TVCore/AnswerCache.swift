import Foundation

/// The last good answer of a list the app fetches (Discover's hero, shelves and calendars), kept on disk so a page
/// shows it at once on the next visit and asks for a new one in the background (stale-while-revalidate).
///
/// Answers live in `MediaCache` (kind `catalog`, scope `answers`): files in Caches, bounded and evicted with the rest of
/// that cache, emptied by Settings › Clear Local Cache, never in UserDefaults (Apple TV ends an app whose defaults grow
/// past about 1 MB). Each is its JSON, compressed with LZFSE, after the time it was fetched. Nothing is held in memory
/// here: a page keeps what it shows, as before.
public final class AnswerCache: Sendable {
    public static let shared = AnswerCache()

    /// A kept answer and when it was fetched.
    public struct Kept<Value> {
        public let value: Value
        public let fetched: Date
        public func age(_ now: Date = Date()) -> TimeInterval { now.timeIntervalSince(fetched) }
    }

    /// What `refresh` did.
    public enum Outcome<Value> {
        /// The kept answer is younger than asked: nothing was fetched.
        case fresh
        /// A new answer, now kept.
        case fetched(Value)
        /// The fetch failed: the kept answer, if any, stays as it was.
        case failed
    }

    static let scope = "answers"
    /// The most one answer may take on disk, compressed.
    static let largest = 2 * 1024 * 1024
    private static let magic = Data("YXA1".utf8)

    private let media: MediaCache
    /// How long an answer stays on disk after it was fetched, shown or not.
    private let keep: TimeInterval

    public init(media: MediaCache = .shared, keep: TimeInterval = 30 * 86400) {
        self.media = media; self.keep = keep
    }

    /// A key from its parts (the list, and everything its answer depends on: language, region, server).
    public static func key(_ parts: String...) -> String { parts.joined(separator: "|") }

    /// The kept answer, however old (up to `keep`); nil when there is none or it no longer decodes.
    public func kept<Value: Decodable>(_ type: Value.Type = Value.self, for key: String) -> Kept<Value>? {
        guard let data = media.data(for: key, kind: .catalog, scope: Self.scope) else { return nil }
        return Self.decode(type, data)
    }

    /// Keeps `value` as the answer for `key`, for `keep` (the cache's own unless given). A ticket taken before the fetch
    /// keeps an answer fetched while the cache was being cleared from coming back.
    @discardableResult
    public func store<Value: Encodable>(_ value: Value, for key: String, fetched: Date = Date(), keep: TimeInterval? = nil,
                                        ticket: MediaCache.Ticket? = nil) -> Bool {
        guard let data = Self.encode(value, fetched: fetched), data.count <= Self.largest else { return false }
        // The entry expires `keep` after now: an answer stored with an old fetch time (`.distantPast`, to be asked for
        // again) still stays to be shown until then.
        return media.store(data, for: key, kind: .catalog, scope: Self.scope, ttl: keep ?? self.keep, ticket: ticket ?? media.ticket())
    }

    public func remove(_ key: String) { media.remove(key, kind: .catalog, scope: Self.scope) }

    /// Asks `fetch` for a new answer unless the kept one is younger than `freshFor` (`force` always asks), and keeps
    /// what it answers. A failure leaves the kept answer as it was, for the page to go on showing.
    public func refresh<Value: Codable & Sendable>(_ key: String, freshFor: TimeInterval, force: Bool = false, now: Date = Date(),
                                                   fetch: @Sendable () async throws -> Value) async -> Outcome<Value> {
        if !force, let fetched = fetchedDate(key), now.timeIntervalSince(fetched) < freshFor, fetched <= now { return .fresh }
        let ticket = media.ticket()
        do {
            let value = try await fetch()
            store(value, for: key, fetched: Date(), ticket: ticket)
            return .fetched(value)
        } catch {
            return .failed
        }
    }

    /// When the kept answer was fetched, without decoding it.
    func fetchedDate(_ key: String) -> Date? {
        guard let data = media.data(for: key, kind: .catalog, scope: Self.scope) else { return nil }
        return Self.header(data)
    }

    // MARK: Format: "YXA1", the fetch time (seconds since 1970, a little-endian Double), then the LZFSE-compressed JSON.

    static func encode<Value: Encodable>(_ value: Value, fetched: Date) -> Data? {
        guard let json = try? JSONEncoder().encode(value), let packed = try? (json as NSData).compressed(using: .lzfse) as Data else { return nil }
        var data = magic
        withUnsafeBytes(of: fetched.timeIntervalSince1970.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        data.append(packed)
        return data
    }

    static func header(_ data: Data) -> Date? {
        guard data.count > magic.count + 8, data.prefix(magic.count) == magic else { return nil }
        var bits: UInt64 = 0
        for (index, byte) in data.dropFirst(magic.count).prefix(8).enumerated() { bits |= UInt64(byte) << (8 * UInt64(index)) }
        return Date(timeIntervalSince1970: Double(bitPattern: bits))
    }

    static func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) -> Kept<Value>? {
        guard let fetched = header(data),
              let json = try? (Data(data.dropFirst(magic.count + 8)) as NSData).decompressed(using: .lzfse) as Data,
              let value = try? JSONDecoder().decode(type, from: json) else { return nil }
        return Kept(value: value, fetched: fetched)
    }
}

extension AnswerCache {
    /// A Discover list's key: the list, the language its answer is in, and the server it came from.
    public static func discoverKey(_ list: String, language: String = TMDBMatch.language) -> String {
        key("discover", list, language, TMDBMatch.base.absoluteString)
    }

    /// Watch Now's kept rows and their indexes are written one after another: an older index must not land last.
    public static let watchNowWriter = DispatchQueue(label: "watchnow.answers", qos: .utility)

    /// A subscription address may carry a signature or credentials; hash it before it enters a Watch Now key or the
    /// index of kept keys, as saved Watch Now rows already do (`WatchNowLayout.subscriptionID`).
    public static func watchNowOrigin(_ origin: String) -> String {
        if origin.count == 64 && origin.allSatisfy(\.isHexDigit) { return origin }
        return PluginChecksum.sha256(Data(origin.utf8))
    }

    /// A kept Watch Now category row for `profile`, keyed by the category's own key after its origin was hashed.
    public static func watchNowRowKey(_ profile: String, _ key: String) -> String {
        self.key("watchnow|rows", profile, key)
    }
    /// The index of kept category row keys for `profile`, oldest first.
    public static func watchNowRowsIndex(_ profile: String) -> String {
        self.key("watchnow|rows", profile, "index")
    }
    /// A kept Watch Now source home for `profile`, keyed by the home's own key after its origin was hashed.
    public static func watchNowHomeKey(_ profile: String, _ key: String) -> String {
        self.key("watchnow|homes", profile, key)
    }
    /// The index of kept source home keys for `profile`, oldest first.
    public static func watchNowHomesIndex(_ profile: String) -> String {
        self.key("watchnow|homes", profile, "index")
    }
    /// The Recommendations row's source home: the source's public home, keyed by subscription origin and date, not
    /// by profile, matching the existing in-memory model.
    public static func watchNowRecommendationsKey(_ origin: String, subscriptionDate: Date, site: String) -> String {
        self.key("watchnow|recommendations", watchNowOrigin(origin), String(Int(subscriptionDate.timeIntervalSince1970)), site)
    }
}

extension AnswerCache.Kept: Sendable where Value: Sendable {}
extension AnswerCache.Outcome: Sendable where Value: Sendable {}

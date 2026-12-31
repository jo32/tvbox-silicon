import CryptoKit
import Foundation
import Observation

public struct PosterResource: Hashable, Sendable, Codable {
    public let url: URL
    public let headers: [String: String]
    public static func artworkScope(_ url: URL) -> String { "artwork:" + url.absoluteString }
    /// A cover a script made itself, `data:image/…` (#4449): decoded where it is, never fetched or cached on disk.
    public static func isInline(_ url: URL) -> Bool { url.scheme?.lowercased() == "data" }
    /// The longest inline cover accepted, as text.
    static let inlineLimit = 8_000_000
    /// A cover as history, favorites and downloads keep it: an inline one is left out, since its hundreds of KB would
    /// be written with every save of the list and push it past iCloud's 256 KB a value (`CloudSync.valueLimit`).
    public static func storable(_ url: URL) -> URL? { isInline(url) ? nil : url }
    public var cacheKey: String {
        // An inline cover's address is the picture itself, often hundreds of KB: its digest names it in the decoded
        // image cache and among the loads in flight (#4449).
        if Self.isInline(url) {
            return "data:sha256:" + SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        return url.absoluteString + headers.sorted { $0.key < $1.key }.map { "\n\($0.key.lowercased()):\($0.value)" }.joined()
    }
    public init(url: URL, headers: [String: String] = [:]) {
        // An inline cover has no host to send headers to, nor a token in a query to strip.
        if Self.isInline(url) { self.url = url; self.headers = [:]; return }
        // A media server's token never names a cover, in the cache or anywhere: it is sent as a header when fetched.
        // A source's proxy address is the source's to read whole (SpiderProxy).
        self.url = SpiderProxy.handles(url) ? url : MediaServerArtwork.stripped(url)
        var headers = headers
        // Douban's image hosts refuse covers without a Douban Referer (HTTP 418, or 403 with another site's);
        // many sources and the Douban lists on Discover show them.
        if url.host()?.hasSuffix(".doubanio.com") == true, !headers.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }) {
            headers["Referer"] = "https://movie.douban.com/"
        }
        self.headers = headers
    }
    /// Base64 without the spaces and line breaks it may be wrapped with, byte by byte: a cover can be megabytes of text,
    /// and most come unwrapped, so those are returned as they are.
    static func withoutWhitespace(_ text: String) -> String {
        func blank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }
        guard text.utf8.contains(where: blank) else { return text }
        return String(decoding: text.utf8.filter { !blank($0) }, as: UTF8.self)
    }

    public init?(address: String, origin: URL) {
        // As other TVBox clients do, a `data:image/…` cover is shown: a script that decrypts a site's encrypted covers
        // can hand them over no other way (#4449). Base64 may come wrapped over several lines.
        if address.prefix(64).trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("data:image/") {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.utf8.count <= Self.inlineLimit, let comma = text.firstIndex(of: ",") else { return nil }
            let base64 = text[..<comma].lowercased().hasSuffix(";base64")
            guard let url = URL(string: base64 ? Self.withoutWhitespace(text) : text) else { return nil }
            self.init(url: url); return
        }
        // TVBox appends transport headers to artwork URLs. Do not send that suffix as part of the URL.
        let pattern = #"@(Headers|Cookie|Referer|User-Agent)="#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let text = address as NSString
        let matches = regex.matches(in: address, range: NSRange(location: 0, length: text.length))
        let endpoint = matches.first.map { text.substring(to: $0.range.location) } ?? address
        guard let url = try? WebAddress.resolve(endpoint, relativeTo: origin) else { return nil }
        var headers: [String: String] = [:]
        for (index, match) in matches.enumerated() {
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : text.length
            let value = text.substring(with: NSRange(location: start, length: end - start))
            let name = text.substring(with: match.range(at: 1))
            if name.lowercased() == "headers", let data = value.data(using: .utf8),
               let values = try? JSONDecoder().decode([String: String].self, from: data) {
                headers.merge(values) { _, new in new }
            } else if name.lowercased() != "headers" { headers[name] = value }
        }
        self.init(url: url, headers: headers.filter { $0.key.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil && !$0.value.contains("\r") && !$0.value.contains("\n") })
    }
}

public struct Recommendation: Identifiable, Hashable, Sendable, Codable {
    public enum Destination: Hashable, Sendable, Codable {
        case search(String)
        case detail(Video)
    }
    public let id: String
    public let name: String
    public let poster: PosterResource?
    public let remarks: String
    public let destination: Destination

    public init?(json: [String: JSONValue], origin: URL, isIndex: Bool) {
        let title = HTMLText.name(json["vod_name"]?.string ?? "")
        guard !title.isEmpty else { return nil }
        let video = Video(json: json, origin: origin)
        // Index actions are provider controls, not title recommendations.
        if (isIndex || video == nil), !(json["action"]?.string ?? "").isEmpty { return nil }
        name = title
        poster = json["vod_pic"]?.string.flatMap { PosterResource(address: $0, origin: origin) }
        remarks = json["vod_remarks"]?.string ?? ""
        // An index source's titles are searched for across sources; its lists (folders) still open (#3739).
        if let video, !isIndex || video.isFolder {
            id = "video:" + video.id; destination = .detail(video)
        } else {
            id = "search:" + title; destination = .search(title)
        }
    }
}

/// A source's home as kept on disk for Watch Now (#8845): its picks and its categories, shared by the Recommendations
/// row (`RecommendationModel`) and the added source rows (`WatchNowHomes`).
public struct RecommendationHome: Codable, Sendable {
    public let items: [Recommendation]
    public let categories: [Category]
    public init(items: [Recommendation], categories: [Category]) {
        self.items = items; self.categories = categories
    }
}

/// Rows on Watch Now that only repeat a row above them (#8361), as the Music page's shelves already drop a shelf
/// repeating an earlier one. Only an exact repeat goes: a row holding anything of its own, or only part of an
/// earlier row, stays, and an empty row (still loading, or nothing to show) is left to its own empty handling.
public enum DuplicateRows {
    /// What a cover opens. A plugin can reuse a folder's ID for several different actions.
    private enum Cover: Hashable {
        case search(String), video(String), folder(String), action(String, String)

        init(_ destination: Recommendation.Destination) {
            switch destination {
            case .search(let keyword): self = .search(keyword)
            case .detail(let video):
                if let action = video.action { self = .action(video.id, action) }
                else if video.isFolder { self = .folder(video.id) }
                else { self = .video(video.id) }
            }
        }
    }

    /// An index source's picks and category covers search for the same titles even when their video IDs differ
    /// (#11328). Its folders and plugin settings still open directly.
    public static func keepingCategories(picks: [Recommendation], categories: [[Video]], isIndex: Bool) -> [Int] {
        let rows = categories.map { videos in
            videos.prefix(20).map { video in
                Cover(isIndex && video.namesTitle ? .search(video.name) : .detail(video))
            }
        }
        return uniqueRows([picks.map { Cover($0.destination) }] + rows).dropFirst().map { $0 - 1 }
    }

    /// The indices of `rows` to keep, in order.
    public static func keepingFirst(_ rows: [[String]]) -> [Int] {
        uniqueRows(rows)
    }

    /// Count each cover: two films can share a search term.
    private static func uniqueRows<Key: Hashable>(_ rows: [[Key]]) -> [Int] {
        var shown: [[Key: Int]] = []
        return rows.enumerated().compactMap { index, row in
            let ids = row.reduce(into: [Key: Int]()) { $0[$1, default: 0] += 1 }
            guard !ids.isEmpty else { return index }
            defer { shown.append(ids) }
            return shown.contains(ids) ? nil : index
        }
    }
}

@MainActor @Observable public final class RecommendationModel {
    public private(set) var items: [Recommendation] = []
    /// The source's own categories, browsable beside its recommendations.
    public private(set) var categories: [Category] = []
    public private(set) var site: Site?
    public private(set) var busy = false
    public private(set) var error: String?
    /// Counts resets that dropped a load or what it showed. A view keys its load on it, so a subscription rebuilt
    /// while the home was loading (built-in sources fetched at launch) loads it again rather than staying blank (#810).
    public private(set) var resets = 0
    private struct Cached {
        let items: [Recommendation]
        let categories: [Category]
        let date: Date
    }
    private var cache: [String: Cached] = [:]
    private var identity: String?
    private var generation = UUID()
    @ObservationIgnored private let answers: AnswerCache?
    @ObservationIgnored private var restoring: Task<Void, Never>?
    private var restored = false

    /// `answers: nil` for tests and QA's isolated data, which keep nothing on disk.
    public init(answers: AnswerCache? = nil) { self.answers = answers }

    /// Reads the kept homes once, shared by the app's preload and the page's own loads. Each home enters the in-memory
    /// cache as it is decoded, so the page can show it at once while older ones refresh in the background.
    public func restore(_ keys: [String]) async {
        guard let answers, !restored, !keys.isEmpty else { return }
        if let restoring { return await restoring.value }
        let task = Task { await read(keys) }
        restoring = task
        await task.value
    }
    private func read(_ keys: [String]) async {
        guard let answers else { return }
        // A subscription may list one source key twice.
        let kept = await Task.detached(priority: .userInitiated) {
            Dictionary(keys.compactMap { key in answers.kept(RecommendationHome.self, for: key).map { (key, $0) } },
                       uniquingKeysWith: { first, _ in first })
        }.value
        // `reset()` came while the disk was read: these are the previous subscription's.
        guard !Task.isCancelled else { return }
        // Only into the cache: which source the page opens on is `load`'s to say.
        for (key, answer) in kept where cache[key] == nil {
            cache[key] = Cached(items: answer.value.items, categories: answer.value.categories, date: answer.fetched)
        }
        restored = true
        restoring = nil
    }

    public func reset() {
        // An empty model counts no reset, so a view that resets it for want of a source doesn't load again and again.
        if identity != nil || busy { resets += 1 }
        restoring?.cancel(); restoring = nil; restored = false
        generation = UUID(); identity = nil; cache = [:]
        items = []; categories = []; site = nil; busy = false; error = nil
    }

    public func load(client: CatalogClient, subscriptionDate: Date, force: Bool = false) async {
        let key = AnswerCache.watchNowRecommendationsKey(client.origin.absoluteString, subscriptionDate: subscriptionDate, site: client.site.key)
        let token = UUID(); generation = token
        if identity != key { items = []; categories = [] }
        identity = key; site = client.site; error = nil; busy = true
        await restore([key])
        // Reset, or another load, while the disk was read.
        guard generation == token else { return }
        guard !Task.isCancelled else { busy = false; return }
        if let cached = cache[key] {
            // An older home shows too, until the source answers.
            items = cached.items; categories = cached.categories
            if !force, Date().timeIntervalSince(cached.date) < 600 { busy = false; return }
        }
        do {
            let result = try await client.recommendationPage()
            try Task.checkCancellation()
            guard generation == token else { return }
            items = result.items; categories = result.categories; busy = false
            let date = Date()
            cache[key] = Cached(items: result.items, categories: result.categories, date: date)
            keep(RecommendationHome(items: result.items, categories: result.categories), for: key, fetched: date)
            if cache.count > 4, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key { cache[oldest] = nil }
        } catch {
            guard generation == token else { return }
            busy = false
            guard !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "recommendations \(client.reportContext)", error)
            self.error = error.localizedDescription
        }
    }

    private func keep(_ home: RecommendationHome, for key: String, fetched: Date) {
        guard let answers else { return }
        Task.detached { answers.store(home, for: key, fetched: fetched) }
    }
}

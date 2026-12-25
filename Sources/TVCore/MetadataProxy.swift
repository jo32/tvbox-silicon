import Foundation

/// Settings › "Load Pictures and Info Through Yingxia": TMDB, Douban and Bangumi pictures, and the Douban, Wikidata
/// and IMDb lookups the app makes itself, go through the yingxia-tmdb Worker's /v1/proxy/ instead of straight to
/// those hosts, for networks that block or crawl them (#237). On unless turned off; when the Worker can't answer, the
/// app asks the host itself (`data(for:session:)`, PosterLoader). Only these hosts: video,
/// sources, drives and sign-ins never go through it, and the Worker relays nothing else (Services/tmdb-match/src/proxy.ts).
public enum MetadataProxy {
    public static let key = "metadataProxy"
    /// The header the Worker puts on its relayed answers (proxy.ts `MARK`).
    static let mark = "x-yingxia-proxy"
    public static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// The address to fetch `url` from: the Worker's copy when the setting is on and the Worker relays its host.
    public static func route(_ url: URL) -> URL {
        enabled ? relayed(url) ?? url : url
    }

    public static func route(_ url: URL?) -> URL? { url.map { route($0) } }

    /// Returns once the setting is no longer `tried` (`enabled` as `url` was last asked for), so what failed one way can
    /// be asked for the other. False for an address the setting doesn't touch, and when the task is cancelled.
    public static func changed(from tried: Bool, for url: URL) async -> Bool {
        guard relayed(url) != nil else { return false }
        var changes = NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification).map { _ in }.makeAsyncIterator()
        while enabled == tried {
            guard await changes.next() != nil else { return false }
        }
        return !Task.isCancelled
    }

    /// `request` sent to `route(_:)`'s address, with its method, headers and body.
    public static func route(_ request: URLRequest) -> URLRequest {
        guard let url = request.url else { return request }
        var request = request
        request.url = route(url)
        return request
    }

    /// `request`'s answer through the Worker when the setting is on, and straight from its host when the Worker gives
    /// none: unreachable, its own failure (5xx or 429), or an answer without its mark (a Worker from before the
    /// relay, a captive portal), so pictures and lookups never depend on it alone.
    public static func data(for request: URLRequest, session: URLSession = .shared) async throws -> (Data, URLResponse) {
        let routed = route(request)
        guard routed.url != request.url else { return try await session.data(for: request) }
        if let (data, response) = try? await session.data(for: routed),
           let http = response as? HTTPURLResponse, http.value(forHTTPHeaderField: mark) != nil,
           http.statusCode < 500, http.statusCode != 429 { return (data, response) }
        try Task.checkCancellation()
        return try await session.data(for: request)
    }

    /// How long the Worker has a picture to itself before its own host is asked as well: a second and a half, and no
    /// time at all for ten minutes after a host answered first. On one viewer's network the Worker was slow for every
    /// cover while the host was quick, so each new cover of a shelf waited (#9556).
    public final class Pace: @unchecked Sendable {
        public static let shared = Pace()
        static let standard: Duration = .seconds(1.5), memory: Duration = .seconds(600)
        private let lock = NSLock()
        private var hostWon: ContinuousClock.Instant?
        public init() {}
        func patience(now: ContinuousClock.Instant = .now) -> Duration {
            lock.withLock { hostWon.map { now - $0 < Self.memory } == true ? .zero : Self.standard }
        }
        /// The Worker answering first says it is quick again.
        func answered(byHost: Bool, now: ContinuousClock.Instant = .now) { lock.withLock { hostWon = byHost ? now : nil } }
    }

    /// A picture from the Worker (`relay`), or from its own host once the Worker fails or has taken `patience` (`pace`'s): a
    /// request that stalled there held its cover back for the whole 25 s timeout before the host was asked (#9556).
    /// The first to answer wins and the other is called off; when both fail, the host's error is thrown.
    public static func first(patience: Duration? = nil, pace: Pace = .shared, relay: @escaping @Sendable () async throws -> Data,
                             host: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let patience = patience ?? pace.patience()
        enum Event: Sendable { case relay(Data?), waited, host(Result<Data, Error>) }
        return try await withThrowingTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            var asked = false, relayFailed = false, failure: Error?
            func askHost() {
                guard !asked else { return }
                asked = true
                group.addTask { do { return .host(.success(try await host())) } catch { return .host(.failure(error)) } }
            }
            group.addTask { .relay(try? await relay()) }
            group.addTask { try? await Task.sleep(for: patience); return .waited }
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .relay(let data?): pace.answered(byHost: false); return data
                case .relay(nil): relayFailed = true; askHost()
                case .waited: askHost()
                case .host(.success(let data)): pace.answered(byHost: true); return data
                case .host(.failure(let error)): failure = error
                }
                if relayFailed, let failure { throw failure }
            }
            throw failure ?? URLError(.timedOut)
        }
    }

    static func relays(_ host: String) -> Bool {
        switch host {
        case "images.tmdb.org", "image.tmdb.org", "lain.bgm.tv", "m.douban.com", "www.douban.com", "query.wikidata.org",
             "api.graphql.imdb.com", "raw.githubusercontent.com", "streambridge-studio-markers.vercel.app": return true
        default:
            // img1.doubanio.com … img9.doubanio.com
            guard host.hasSuffix(".doubanio.com") else { return false }
            let name = host.dropLast(".doubanio.com".count)
            return name.hasPrefix("img") && name.count > 3 && name.dropFirst(3).allSatisfy(\.isASCII) && name.dropFirst(3).allSatisfy(\.isNumber)
        }
    }

    /// `url` as `base`'s proxy/<host><path>?<query>, or nil for a host the Worker doesn't relay.
    static func relayed(_ url: URL, base: URL = TMDBMatch.base) -> URL? {
        guard ["https", "http"].contains(url.scheme?.lowercased()), url.port == nil, url.user == nil,
              let host = url.host()?.lowercased(), relays(host),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        // GitHub's raw files: only the badge pack users shared (xijing-club's pppboom) and its pictures.
        guard host != "raw.githubusercontent.com" || path.hasPrefix("/zxxlxj/rex-m/") else { return nil }
        let query = parts.percentEncodedQuery.map { "?" + $0 } ?? ""
        var root = base.absoluteString
        if !root.hasSuffix("/") { root += "/" }
        return URL(string: root + "proxy/" + host + path + query)
    }
}

import Foundation

/// The local proxy of JavaScript sources, as FongMi's `getProxy()`: a spider hands out
/// `http://127.0.0.1:9978/proxy?do=js&siteKey=<key>&…` addresses, an encrypted site's posters say, and its
/// `proxy(params)` answers them with the real bytes. Nothing listens there on Apple devices: the app gives such an
/// address to the source that made it (`CatalogClient.spiderProxy`) when the picture is shown, so a page of posters is
/// listed at once and each one is fetched and decrypted only when it comes on screen, then cached like any other.
/// The player reads a playlist behind such an address through `SpiderPlayback`.
public enum SpiderProxy {
    /// Whether `url` is a JavaScript source's proxy address (`do=js`), on any loopback host and port.
    public static func handles(_ url: URL) -> Bool {
        guard LoopbackPlaylist.isLoopback(url), ["/proxy", "/proxy/"].contains(url.path(percentEncoded: false)) else { return false }
        return LoopbackPlaylist.parameters(url.query(percentEncoded: true) ?? "").first { $0.name == "do" }?.value == "js"
    }

    /// The bytes behind a JavaScript source's proxy address, or nil when `url` is not one. The source is the one the
    /// address names (`siteKey`), else, for an address a script wrote out itself, the JavaScript source that answered
    /// last, as FongMi does.
    public static func data(for url: URL) async throws -> Data? {
        guard handles(url) else { return nil }
        let query = url.query(percentEncoded: true) ?? ""
        let client = try client(for: query), answer = try await answer(query)
        if let location = answer.redirect { return try await client.http.get(location).0 }
        guard (200..<300).contains(answer.status) else { throw TVError.http(answer.status) }
        return answer.body
    }

    /// What the source a proxy address's `query` names answers it with.
    static func answer(_ query: String) async throws -> LoopbackPlaylist.Answer {
        let client = try client(for: query)
        do { return try await client.spiderProxy(query) }
        catch {
            if !(error is CancellationError) {
                Diagnostics.shared.record(.warning, "spider.proxy", "source=\(client.site.key) failed: \(error.localizedDescription)")
            }
            throw error
        }
    }

    private static func client(for query: String) throws -> CatalogClient {
        guard let client = routes.client(LoopbackPlaylist.parameters(query).first { $0.name == "siteKey" }?.value) else { throw TVError.invalidURL }
        return client
    }

    /// Remembers `client`'s source as the one its proxy addresses go to: called for every request a JavaScript source
    /// answers, so its addresses work as soon as its list is shown.
    static func note(_ client: CatalogClient) { routes.note(client) }

    private static let routes = Routes()

    /// The JavaScript sources that answered, by the key their scripts were given (`siteKey`), and the last of them.
    private final class Routes: @unchecked Sendable {
        private let lock = NSLock()
        private var sources: [String: CatalogClient] = [:]
        private var last: CatalogClient?
        func note(_ client: CatalogClient) {
            lock.withLock { sources[client.site.sourceKey] = client; last = client }
        }
        /// The source `key` names; with no key, the last one. A key no source answered under is no one's.
        func client(_ key: String?) -> CatalogClient? {
            lock.withLock {
                guard let key else { return last }
                return sources[key]
            }
        }
    }
}

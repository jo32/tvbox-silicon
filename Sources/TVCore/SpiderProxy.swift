import Foundation

/// The local proxy of JavaScript sources, as FongMi's `getProxy()`: a spider hands out
/// `http://127.0.0.1:9978/proxy?do=js&siteKey=<key>&…` addresses, an encrypted site's posters say, and its
/// `proxy(params)` answers them with the real bytes. Nothing listens there on Apple devices: the app gives such an
/// address to the source that made it (`CatalogClient.spiderProxy`) when the picture is shown, so a page of posters is
/// listed at once and each one is fetched and decrypted only when it comes on screen, then cached like any other.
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
        let key = LoopbackPlaylist.parameters(query).first { $0.name == "siteKey" }?.value
        guard let client = routes.client(key) else { throw TVError.invalidURL }
        let answer: LoopbackPlaylist.Answer
        do { answer = try await client.spiderProxy(query) }
        catch {
            if !(error is CancellationError) {
                Diagnostics.shared.record(.warning, "spider.proxy", "source=\(client.site.key) failed: \(error.localizedDescription)")
            }
            throw error
        }
        if let location = answer.location, (300..<400).contains(answer.status) || answer.body.isEmpty {
            return try await client.http.get(location).0
        }
        guard (200..<300).contains(answer.status) else { throw TVError.http(answer.status) }
        return answer.body
    }

    /// Remembers `client`'s source as the one its proxy addresses go to: called for every request a JavaScript source
    /// answers, so its addresses work as soon as its list is shown.
    static func note(_ client: CatalogClient) { routes.note(client) }

    private static let routes = Routes()

    /// The JavaScript sources that answered, by the key their scripts were given (`siteKey`) and the
    /// subscription they came from, and the last of them. Two subscriptions can carry the same script
    /// under the same key with different sign-ins; keying by `siteKey` alone let the later one silently
    /// replace the earlier, so the earlier source's proxy addresses were answered with the later
    /// subscription's client (and its credentials).
    private final class Routes: @unchecked Sendable {
        private let lock = NSLock()
        private var sources: [String: [CatalogClient]] = [:]
        private var last: CatalogClient?
        func note(_ client: CatalogClient) {
            lock.withLock {
                var clients = sources[client.site.sourceKey] ?? []
                clients.removeAll { $0.origin == client.origin }
                clients.append(client)
                sources[client.site.sourceKey] = clients
                last = client
            }
        }
        /// The source `key` names; with no key, the last one. A key no source answered under is no one's.
        /// An address carries only `siteKey`, so when several subscriptions share it the most recently
        /// noted one answers — the address itself cannot say more — but noting one no longer destroys
        /// the others' routes.
        func client(_ key: String?) -> CatalogClient? {
            lock.withLock {
                guard let key else { return last }
                return sources[key]?.last
            }
        }
    }
}

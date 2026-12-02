import Foundation

/// One entry of a subscription's top-level `hosts` list: `original=alias`. TVBox players resolve
/// the original name to the alias's addresses instead (a hand-written CNAME), which revives
/// operator live sources whose own names no longer resolve or are polluted.
public struct HostRedirect: Hashable, Sendable {
    public let pattern: String
    public let target: String
    public init(pattern: String, target: String) { self.pattern = pattern; self.target = target }
}

/// One entry of a subscription's top-level `doh` list: a DNS-over-HTTPS provider the configuration
/// names. Parsed and kept with the subscription, but not yet in effect: iOS gives an app no DNS
/// hook, so a provider could only answer behind a custom `URLProtocol`, which is a change of its
/// own. `ips` are the provider's own addresses, for reaching it before its name resolves.
public struct DohProvider: Hashable, Sendable {
    public let name: String
    public let url: String
    public let ips: [String]
    public init(name: String, url: String, ips: [String] = []) { self.name = name; self.url = url; self.ips = ips }
}

/// The current subscription's `hosts` redirects, shared by the requests the app makes for it.
///
/// iOS has no DNS hook like OkHttp's `Dns`, so a redirect is applied the one way the platform
/// allows: the address's host is swapped for the alias before the request is sent. The alias's
/// certificate is then the one checked, which keeps TLS verification whole — the Android players
/// turn verification off instead. For the entries real configurations carry (an operator name and
/// the CDN alias serving the same streams) the stream that answers is the same one.
public final class HostRedirects: @unchecked Sendable {
    public static let shared = HostRedirects()
    private let lock = NSLock()
    private var current: [HostRedirect] = []
    public init() {}

    /// The merged subscription changed; its redirects are the ones in force from now on.
    public func update(_ redirects: [HostRedirect]) { lock.withLock { current = redirects } }

    /// `url` with its host redirected, when the current subscription's table names it.
    public func rewrite(_ url: URL) -> URL { Self.rewrite(url, using: lock.withLock { current }) }

    /// The alias for `host`: an exact entry wins; otherwise the first entry the host contains, or
    /// fully matches as a regular expression — the order TVBox players (FongMi's `OkDns`) use.
    public static func target(for host: String, in redirects: [HostRedirect]) -> String? {
        let host = host.lowercased()
        if let exact = redirects.first(where: { $0.pattern == host }) { return exact.target }
        for redirect in redirects {
            if host.contains(redirect.pattern) { return redirect.target }
            if let expression = try? NSRegularExpression(pattern: redirect.pattern),
               let match = expression.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)),
               match.range.location == 0, match.range.length == host.utf16.count { return redirect.target }
        }
        return nil
    }

    /// `url` with its host replaced by the alias the table gives it; `url` itself when no entry
    /// applies. Only the host changes: scheme, port, path and query stay as they were, so signed
    /// addresses keep their signatures.
    public static func rewrite(_ url: URL, using redirects: [HostRedirect]) -> URL {
        guard !redirects.isEmpty, let host = url.host(), !host.isEmpty,
              let target = target(for: host, in: redirects),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.host = target
        return components.url ?? url
    }
}

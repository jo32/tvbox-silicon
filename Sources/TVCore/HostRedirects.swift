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
/// names. The viewer picks one in Sources › Manage › DNS over HTTPS, and `EncryptedDNS` puts it in
/// force. `ips` are the provider's own addresses, for reaching it before its name resolves.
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
    private let compiler = DispatchQueue(label: "HostRedirects.compile", qos: .utility)
    private var current = Rules([])
    public init() {}

    /// Install changes immediately: a request made during warm-up uses the same ordered one-shot matcher.
    /// Rebuilding the subscription (for example, renaming a source) often leaves the redirects unchanged.
    public func update(_ redirects: [HostRedirect]) {
        let next = Rules(redirects)
        let changed = lock.withLock {
            guard current.redirects != redirects else { return false }
            current = next
            return true
        }
        guard changed, !redirects.isEmpty else { return }
        // Skip queued work for replaced subscriptions. A slow compilation can never publish over a later update.
        compiler.async { [weak self, weak next] in
            guard let self, let next else { return }
            let compiled = Rules(next.redirects, precompile: true)
            self.lock.withLock {
                if self.current === next { self.current = compiled }
            }
        }
    }

    /// `url` with its host redirected, when the current subscription's table names it.
    public func rewrite(_ url: URL) -> URL {
        let rules = lock.withLock { current }
        return rules.rewrite(url)
    }

    /// An exact entry wins; otherwise the first substring or whole-host regex match wins.
    public static func target(for host: String, in redirects: [HostRedirect]) -> String? {
        Rules(redirects).target(for: host)
    }

    /// Replace only the host, preserving the scheme, port, path and signed query.
    public static func rewrite(_ url: URL, using redirects: [HostRedirect]) -> URL {
        Rules(redirects).rewrite(url)
    }

    private final class Rules: Sendable {
        let redirects: [HostRedirect]
        // One-shot lookups compile only the patterns they reach. The shared table also caches invalid patterns.
        let expressions: [NSRegularExpression?]?

        init(_ redirects: [HostRedirect], precompile: Bool = false) {
            self.redirects = redirects
            expressions = precompile ? redirects.map { try? NSRegularExpression(pattern: $0.pattern) } : nil
        }

        func target(for host: String) -> String? {
            let host = host.lowercased()
            if let exact = redirects.first(where: { $0.pattern == host }) { return exact.target }
            let range = NSRange(host.startIndex..., in: host)
            for (index, rule) in redirects.enumerated() {
                if host.contains(rule.pattern) { return rule.target }
                let expression: NSRegularExpression?
                if let expressions { expression = expressions[index] }
                else { expression = try? NSRegularExpression(pattern: rule.pattern) }
                if expression?.firstMatch(in: host, range: range)?.range == range { return rule.target }
            }
            return nil
        }

        func rewrite(_ url: URL) -> URL {
            guard !redirects.isEmpty, let host = url.host(), !host.isEmpty, let target = target(for: host),
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            components.host = target
            return components.url ?? url
        }
    }
}

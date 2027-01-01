import Foundation

/// A cookie the viewer gives Python and JavaScript sources' requests, beside Source Variables: the hosts send it with
/// every request to its site or the site's subdomains, in place of a cookie of the same name the source sends itself.
/// It is for every subscription or for one; one for a subscription replaces the same one for every subscription. Kept
/// in the Keychain: cookies are sign-ins.
public struct SourceCookie: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The site, as `SourceCookies.domain` writes it: `haijiao.com`, never `.haijiao.com` or `www.haijiao.com`.
    public var domain: String
    public var name: String
    public var value: String
    /// The subscription (its config address, as `DriveAccess` keys it) it is for; nil for every subscription.
    public var config: String?

    public init(id: UUID = UUID(), domain: String, name: String, value: String, config: String?) {
        self.id = id; self.domain = domain; self.name = name; self.value = value; self.config = config
    }
}

/// One cookie read from what the viewer pasted, before it is merged into the saved ones.
public struct PastedCookie: Equatable, Sendable {
    public var domain: String
    public var name: String
    public var value: String

    public init(domain: String, name: String, value: String) {
        self.domain = domain; self.name = name; self.value = value
    }
}

public enum SourceCookieInputError: LocalizedError, Equatable {
    case noSite
    case noCookies

    public var errorDescription: String? {
        switch self {
        case .noSite: L10n.text("Enter the site these cookies are for, for example haijiao.com.")
        case .noCookies: L10n.text("No cookies found. Paste name=value pairs, a Cookie header, a cookies.txt file or a JSON export.")
        }
    }
}

public enum SourceCookies {
    /// Posted after a save.
    public static let changed = Notification.Name("SourceCookiesChanged")
    static let vault = SecretVault(store: SecretStores.app, account: "source-cookies", legacyFile: nil)
    /// The key a call's `drives` carry the cookies under, to the hosts (host.py, host.mjs, prelude.js), which take it out
    /// before `ENV` sees the rest. `@` keeps it apart from every Source Variable's name.
    public static let payloadKey = "@cookies"

    /// Throws when the Keychain can't be read. A copy that reads but is damaged is set aside and starts
    /// empty, as AList's servers are (`AListServers.loadOrThrow`): read as empty with no copy kept, the
    /// next save of one cookie would replace every saved sign-in.
    public static func load() throws -> [SourceCookie] {
        guard let data = try vault.read() else { return [] }
        do { return try JSONDecoder().decode([SourceCookie].self, from: data) } catch {
            if vault.setAside(data) { Diagnostics.shared.record(.error, "secrets", "saved source cookies damaged, set aside: \(error)") }
            return []
        }
    }

    public static func save(_ cookies: [SourceCookie]) throws {
        try vault.write(cookies.isEmpty ? nil : try JSONEncoder().encode(cookies))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// `pasted` added to `cookies` for `config`: a cookie of the same site and name there takes the new value, a new one
    /// is added, and every other cookie stays.
    public static func merge(_ pasted: [PastedCookie], into cookies: [SourceCookie], config: String?) -> [SourceCookie] {
        var merged = cookies
        for cookie in pasted {
            if let index = merged.firstIndex(where: { $0.config == config && $0.domain == cookie.domain && $0.name == cookie.name }) {
                merged[index].value = cookie.value
            } else {
                merged.append(SourceCookie(domain: cookie.domain, name: cookie.name, value: cookie.value, config: config))
            }
        }
        return merged
    }

    /// `cookies` without the ones kept for `configs`: a removed subscription's own cookies go, every
    /// subscription's (`config` nil) and other subscriptions' stay.
    public static func removing(_ configs: Set<String>, from cookies: [SourceCookie]) -> [SourceCookie] {
        cookies.filter { $0.config.map { !configs.contains($0) } ?? true }
    }

    /// Forgets the cookies kept for `configs`, when there are any.
    public static func forget(configs: Set<String>) {
        guard !configs.isEmpty, let cookies = try? load() else { return }
        let kept = removing(configs, from: cookies)
        if kept.count != cookies.count { try? save(kept) }
    }

    /// `cookies` with the ones kept for `configs` rekeyed to `config`, as when the viewer points a subscription
    /// at another address: its own cookies follow it instead of being orphaned under the old address. A cookie
    /// the new address already has for the same site and name wins and the moved one is dropped, never
    /// overwriting it; every subscription's (`config` nil) and other subscriptions' stay. `keepingOriginals`
    /// copies instead of moving, for an old address another subscription still answers from.
    public static func moving(_ configs: Set<String>, to config: String, keepingOriginals: Bool = false,
                              from cookies: [SourceCookie]) -> [SourceCookie] {
        guard !configs.isEmpty else { return cookies }
        var taken = Set(cookies.filter { $0.config == config }.map { $0.domain + "\t" + $0.name })
        var moved: [SourceCookie] = []
        for cookie in cookies {
            guard let own = cookie.config, configs.contains(own), own != config else {
                moved.append(cookie)
                continue
            }
            if keepingOriginals { moved.append(cookie) }
            guard taken.insert(cookie.domain + "\t" + cookie.name).inserted else { continue }
            var copy = cookie
            copy.config = config
            if keepingOriginals { copy.id = UUID() }
            moved.append(copy)
        }
        return moved
    }

    /// Rekeys the cookies kept for `configs` to `config`, when there are any.
    public static func move(configs: Set<String>, to config: String, keepingOriginals: Bool = false) {
        guard !configs.isEmpty, let cookies = try? load() else { return }
        let moved = moving(configs, to: config, keepingOriginals: keepingOriginals, from: cookies)
        if moved != cookies { try? save(moved) }
    }

    /// The sites with cookies for `config` (nil: every subscription), by name.
    public static func sites(in cookies: [SourceCookie], config: String?) -> [String] {
        Array(Set(cookies.filter { $0.config == config }.map(\.domain))).sorted()
    }

    /// What the sources of the subscription at `config` send, as the hosts read it: a JSON list of
    /// `[domain, name, value]`, every subscription's cookies with this one's over them, a site before its subdomains so
    /// that the closer site's cookie of a name is sent. Nil when there are none.
    static func payload(for config: String, in cookies: [SourceCookie]) -> String? {
        var chosen: [String: SourceCookie] = [:]
        for cookie in cookies where cookie.config == nil && !cookie.value.isEmpty { chosen[cookie.domain + "\t" + cookie.name] = cookie }
        for cookie in cookies where cookie.config == config && !cookie.value.isEmpty { chosen[cookie.domain + "\t" + cookie.name] = cookie }
        guard !chosen.isEmpty else { return nil }
        let list = chosen.values
            .sorted { ($0.domain.count, $0.domain, $0.name) < ($1.domain.count, $1.domain, $1.name) }
            .map { [$0.domain, $0.name, $0.value] }
        guard let data = try? JSONSerialization.data(withJSONObject: list) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// A site as cookies are kept for it, from an address or a domain: `https://www.Haijiao.com/x` and `.haijiao.com`
    /// give `haijiao.com`. Nil when it isn't one.
    public static func domain(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.contains("://") { text = URL(string: text)?.host?.lowercased() ?? "" }
        if let cut = text.firstIndex(where: { $0 == "/" || $0 == ":" || $0 == "?" || $0 == "#" }) { text = String(text[..<cut]) }
        if text.hasPrefix("*.") { text.removeFirst(2) }
        while text.hasPrefix(".") { text.removeFirst() }
        while text.hasSuffix(".") { text.removeLast() }
        if text.hasPrefix("www."), text.dropFirst(4).contains(".") { text.removeFirst(4) }
        guard !text.isEmpty, text.count <= 253, !text.hasPrefix("-"),
              text.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "." || $0 == "-" }),
              !text.contains("..") else { return nil }
        return text
    }

    /// Reads one or many cookies from what the viewer pasted:
    /// - `name=value` pairs split by `;` or new lines, a `Cookie:` header, or `Set-Cookie` lines (their attributes dropped);
    /// - a line may start with its own site: `example.com a=1; b=2`;
    /// - a Netscape cookies.txt file (curl, yt-dlp, browser extensions);
    /// - a JSON export (Cookie-Editor, EditThisCookie): a list of `{name, value, domain}`, or an object of name to value.
    /// `site` is for cookies that name none. A later cookie of the same site and name replaces an earlier one.
    public static func parse(_ text: String, site: String?) throws -> [PastedCookie] {
        let fallback = site.flatMap(domain)
        var found: [PastedCookie] = []
        var missingSite = false
        func add(_ name: String, _ value: String, _ own: String?) {
            let name = name.trimmingCharacters(in: .whitespaces)
            var value = value.trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            guard isValidName(name), !value.isEmpty, !value.contains(where: { $0 == ";" || $0.isNewline }) else { return }
            guard let site = own.flatMap(domain) ?? fallback else { missingSite = true; return }
            found.removeAll { $0.domain == site && $0.name == name }
            found.append(PastedCookie(domain: site, name: name, value: value))
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{"),
           let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) {
            var list = json as? [Any]
            if let object = json as? [String: Any] {
                if let cookies = object["cookies"] as? [Any] { list = cookies }
                else { for (name, value) in object.sorted(by: { $0.key < $1.key }) { if let value = value as? String { add(name, value, nil) } } }
            }
            for case let item as [String: Any] in list ?? [] {
                guard let name = item["name"] as? String else { continue }
                let value = item["value"] as? String ?? (item["value"] as? NSNumber)?.stringValue ?? ""
                add(name, value, item["domain"] as? String ?? item["host"] as? String)
            }
        } else {
            for raw in trimmed.split(whereSeparator: \.isNewline) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                let fields = line.components(separatedBy: "\t")
                if fields.count == 7, ["TRUE", "FALSE"].contains(fields[1].uppercased()) {
                    // cookies.txt: domain, subdomains, path, secure, expiry, name, value; `#HttpOnly_` marks HttpOnly ones.
                    var site = fields[0]
                    if site.hasPrefix("#HttpOnly_") { site.removeFirst("#HttpOnly_".count) }
                    add(fields[5], fields[6], site)
                    continue
                }
                if line.isEmpty || line.hasPrefix("#") { continue }
                var own: String?
                let isSetCookie = line.lowercased().hasPrefix("set-cookie:")
                for header in ["set-cookie:", "cookie:"] where line.lowercased().hasPrefix(header) {
                    line = String(line.dropFirst(header.count)).trimmingCharacters(in: .whitespaces)
                }
                // `example.com a=1; b=2`: a first word without `=` names the line's site.
                if let space = line.firstIndex(where: \.isWhitespace), !line[..<space].contains("="), domain(String(line[..<space])) != nil {
                    own = String(line[..<space])
                    line = line[space...].trimmingCharacters(in: .whitespaces)
                }
                for (index, part) in line.split(separator: ";").enumerated() {
                    guard let equals = part.firstIndex(of: "=") else { continue }
                    let name = String(part[..<equals]).trimmingCharacters(in: .whitespaces)
                    // A Set-Cookie line's first pair is the cookie, the rest its attributes; elsewhere skip attribute names.
                    if isSetCookie ? index > 0 : attributes.contains(name.lowercased()) { continue }
                    add(name, String(part[part.index(after: equals)...]), own)
                }
            }
        }
        if found.isEmpty { throw missingSite ? SourceCookieInputError.noSite : SourceCookieInputError.noCookies }
        if missingSite { throw SourceCookieInputError.noSite }
        return found
    }

    /// The attributes a `Set-Cookie` header adds after the cookie, which aren't cookies.
    private static let attributes: Set<String> = ["path", "domain", "expires", "max-age", "samesite", "priority", "partitioned"]

    /// A cookie name: printable ASCII without spaces, `=`, `;`, `,` or quotes.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 256 && name.unicodeScalars.allSatisfy {
            $0.value > 32 && $0.value < 127 && !"=;,\"\\".unicodeScalars.contains($0)
        }
    }
}

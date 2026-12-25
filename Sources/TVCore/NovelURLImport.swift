import Foundation

/// Adding a book by its page address (#7640), as Legado does: the pasted address is read by the
/// switched-on book source for that site, so a book whose search is broken still reaches the shelf.
/// Only the address handling lives here; reading the book is the store's, through the same
/// `details()` / `chapters()` a search result goes through.
public enum NovelURLImport {
    /// Query names that carry a sign-in secret. A pasted address holding one is refused rather than
    /// kept: the shelf stores the book's address, and a token in it would sit there in plain text.
    private static let secretNames = ["token", "password", "passwd", "secret", "session", "cookie", "apikey", "api_key"]

    /// The pasted text as an address to keep: HTTP or HTTPS only, any userinfo (`user:pass@`) and
    /// fragment dropped, and no sign-in token in the query. Anything else is refused in words.
    public static func sanitized(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace),
              var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else {
            throw TVError.unsupported(L10n.text("Enter a valid HTTP or HTTPS URL."))
        }
        let names = (parts.queryItems ?? []).map { $0.name.lowercased() }
        let fragment = (parts.fragment ?? "").lowercased()
        guard !names.contains(where: { name in
                  secretNames.contains { name.contains($0) } || name == "auth" || name.hasPrefix("auth_") || name.hasSuffix("_auth")
              }),
              !secretNames.contains(where: { fragment.contains($0 + "=") }) else {
            throw TVError.unsupported(L10n.text("That address carries a sign-in token. Paste the book's plain page address instead; tokens aren't kept."))
        }
        parts.scheme = scheme
        parts.user = nil
        parts.password = nil
        parts.fragment = nil
        guard let address = parts.string else {
            throw TVError.unsupported(L10n.text("Enter a valid HTTP or HTTPS URL."))
        }
        return address
    }

    /// The sources that can read an address, best first: the same host, then the same site under a
    /// `www.` / `m.` prefix, then a parent or child host, then the same last two labels. A source's
    /// key is its site's address (`bookSourceUrl`), which is what the pasted host is matched against.
    /// Order within a rank is the list's own, so the viewer's source order still decides ties.
    public static func sources(for address: String, in sources: [NovelSource]) -> [NovelSource] {
        guard let host = URLComponents(string: address)?.host?.lowercased() else { return [] }
        return sources.enumerated()
            .compactMap { index, source in rank(host, against: source).map { (rank: $0, index: index, source: source) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.source)
    }

    private static func rank(_ host: String, against source: NovelSource) -> Int? {
        guard let site = siteHost(source.key) else { return nil }
        if site == host { return 0 }
        if bare(site) == bare(host) { return 1 }
        if host.hasSuffix("." + site) || site.hasSuffix("." + host) { return 2 }
        let labels = host.split(separator: ".").suffix(2).joined(separator: ".")
        if labels.contains("."), site == labels || site.hasSuffix("." + labels) { return 3 }
        return nil
    }

    /// A source key's host. Keys are addresses, but a few lists write one without its scheme.
    private static func siteHost(_ key: String) -> String? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URLComponents(string: trimmed)?.host { return host.lowercased() }
        return URLComponents(string: "https://" + trimmed)?.host?.lowercased()
    }

    /// The host without the prefix a site serves the same pages under.
    private static func bare(_ host: String) -> String {
        for prefix in ["www.", "m.", "mobile.", "wap."] where host.hasPrefix(prefix) {
            return String(host.dropFirst(prefix.count))
        }
        return host
    }
}

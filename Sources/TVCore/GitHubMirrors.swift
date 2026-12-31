import Foundation

/// raw.githubusercontent.com, where many TVBox subscriptions and plugins live, is slow or blocked on many
/// networks in mainland China. When GitHub can't be reached, the same public file comes from a mirror.
/// Callers keep the GitHub address as the file's origin, so relative paths in a configuration still
/// resolve against GitHub (and come back here).
final class GitHubMirrors: @unchecked Sendable {
    static let shared = GitHubMirrors()
    /// Tried in order after GitHub. jsDelivr serves the repository's own files (a branch is cached for up
    /// to 12 hours); the prefix proxies are community services that come and go, so keep this list current.
    /// gh-proxy.org is gh-proxy.com's newer domain; listing both helps when a network blocks one of them.
    static let cdns = ["gcore.jsdelivr.net", "fastly.jsdelivr.net"]
    static let proxies = ["gh-proxy.org", "gh-proxy.com", "ghfast.top"]
    /// How long each address may stay silent before the next one is tried.
    static let patience: TimeInterval = 10
    private let lock = NSLock()
    private var preferred = 0
    private var gitHubFailed: Date?
    /// Every proxy stayed silent for a fresh fetch then: for ten minutes the everyday order holds, so refreshing many
    /// lists doesn't wait on the same dead proxies for each.
    private var proxiesFailed: Date?

    /// The file on raw.githubusercontent.com, also when a configuration wraps it in its own proxy
    /// (`https://proxy.example/https://raw.githubusercontent.com/...`, or without the inner `https://` as
    /// ghp.ci-style proxies take it), and a repository file's page on github.com (`/<owner>/<repo>/raw|blob/…`)
    /// behind such a proxy. Nil for anything else, and for addresses with a query, which can carry access tokens
    /// that must not reach a mirror.
    static func gitHubFile(_ url: URL) -> URL? {
        guard url.query == nil, url.fragment == nil, url.user == nil else { return nil }
        if url.scheme == "https", url.host() == "raw.githubusercontent.com" { return url }
        let text = url.absoluteString
        if let match = text.range(of: #"^https?://[^/]+/(https?:/+)?raw\.githubusercontent\.com/"#, options: .regularExpression) {
            return URL(string: "https://raw.githubusercontent.com/" + text[match.upperBound...])
        }
        if let match = text.firstMatch(of: #/^https?://(?:[^/]+/(?:https?:/+)?)?github\.com/([^/]+)/([^/]+)/(?:raw|blob)/(.+)$/#) {
            return URL(string: "https://raw.githubusercontent.com/\(match.1)/\(match.2)/\(match.3)")
        }
        return nil
    }

    /// Whether `url` is a repository file's page on github.com (`raw` or `blob`), or a proxy
    /// wrapping a `blob` page: addresses whose own answer is a web page, not the file.
    static func isFilePage(_ url: URL) -> Bool {
        if url.host() == "github.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            return parts.count >= 4 && ["raw", "blob"].contains(parts[2])
        }
        return url.absoluteString.firstMatch(of: #/^https?://[^/]+/(?:https?:/+)?github\.com/[^/]+/[^/]+/blob/.+$/#) != nil
    }

    static func mirrors(of file: URL) -> [URL] {
        var parts = file.path(percentEncoded: true).split(separator: "/").map(String.init)
        if parts.count >= 6, parts[2] == "refs", ["heads", "tags"].contains(parts[3]) { parts.removeSubrange(2...3) }
        var urls: [URL] = []
        if parts.count >= 4 {
            let path = "\(parts[0])/\(parts[1])@\(parts[2])/" + parts[3...].joined(separator: "/")
            urls += cdns.compactMap { URL(string: "https://\($0)/gh/\(path)") }
        }
        return urls + proxies.compactMap { URL(string: "https://\($0)/\(file.absoluteString)") }
    }

    /// GitHub couldn't be reached. Its own answers (a 404, say) are final and never retried elsewhere. A "bad URL" is one
    /// too: URLSession calls a good address that when DNS blocks its host with 0.0.0.0 (the mirrors were never asked).
    static func unreachable(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .secureConnectionFailed,
                .badURL, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
                .serverCertificateNotYetValid].contains(code)
    }

    /// Runs `load` for `url`, and for a GitHub file that fails, again for GitHub and its mirrors: the
    /// configuration's own proxy first, then GitHub (skipped for ten minutes after it failed), then the
    /// mirrors starting with the one that last worked. Throws GitHub's error when every address fails.
    /// `fresh` is the viewer asking for the file as it is now (#10650): jsDelivr holds a branch file at
    /// its edge for up to 12 hours and does not revalidate on request, so the proxies, which fetch
    /// GitHub as they answer, go first and jsDelivr stays as the fallback that keeps the file reachable.
    func fetch<T: Sendable>(_ url: URL, timeout: TimeInterval, fresh: Bool = false,
                            _ load: @Sendable (URL, TimeInterval) async throws -> T) async throws -> T {
        guard let file = Self.gitHubFile(url) else { return try await load(url, timeout) }
        let mirrors = Self.mirrors(of: file)
        let (start, skipGitHub) = lock.withLock { (preferred, gitHubFailed.map { Date().timeIntervalSince($0) < 600 } ?? false) }
        let starting = mirrors.indices.map { mirrors[(start + $0) % mirrors.count] }
        let live = fresh && !lock.withLock { proxiesFailed.map { Date().timeIntervalSince($0) < 600 } ?? false }
        let rotated = live ? starting.filter { !Self.cdns.contains($0.host() ?? "") }
            + starting.filter { Self.cdns.contains($0.host() ?? "") } : starting
        // A github.com file page is never fetched as itself: a `blob` page answers 200 with the
        // page's HTML, which would be taken for the file (a Tachiyomi repository's `index.json`
        // pasted from the browser failed exactly so), and a `raw` page only redirects to `file`.
        // A proxy wrapping a `blob` page serves that same HTML, so it is skipped too; a proxy
        // wrapping the raw file itself is still tried first, as a configuration chose it.
        var order = file == url || Self.isFilePage(url) ? [] : [url]
        order += skipGitHub ? rotated + [file] : [file] + rotated
        var first: Error?
        var gitHub: Error?
        for candidate in order {
            try Task.checkCancellation()
            do {
                let value = try await load(candidate, min(timeout, Self.patience))
                lock.withLock {
                    if live, Self.cdns.contains(candidate.host() ?? "") { proxiesFailed = Date() }
                    // A fresh fetch answering through a proxy does not make it the everyday mirror.
                    if candidate == file { gitHubFailed = nil }
                    else if !fresh, let index = mirrors.firstIndex(of: candidate) { preferred = index }
                }
                return value
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                if candidate == file {
                    guard Self.unreachable(error) else { throw error }
                    lock.withLock { gitHubFailed = Date() }
                    // The address is fine, so "bad URL" is never the reason given: a mirror's own failure is.
                    if (error as? URLError)?.code == .badURL { continue }
                    gitHub = error
                }
                first = first ?? error
            }
        }
        throw gitHub ?? first ?? URLError(.cannotConnectToHost)
    }
}

import Foundation

/// A Komga server read as a comic source: its libraries are the categories, its series the
/// comics, and a series' books the chapters, over Komga's REST API (`/api/v1`). The server's
/// address is the installed source's origin; its account — a user name and password, or an
/// API key with no user name — is kept in its own Keychain document (`KomgaAccounts`),
/// apart from the per-source store scripts can read (`MangaSourceData`), never in the
/// source list, under a key naming both the
/// profile that added it and the server, so profiles never share an account and removing
/// the source (or the profile) takes its account with it. An address typed without a
/// scheme means HTTPS. The account is sent only to that server's own origin: covers and
/// pages carry it only when their address is on the same origin, and a redirect to another
/// origin goes without it. Reading a book reports its page back to the server
/// (`read-progress`).
enum KomgaSource {
    /// One server: where it answers (a path prefix for a reverse proxy stays), and the
    /// account it asks for. An empty user name means `secret` is an API key.
    struct Server: Sendable {
        var address: URL
        var username: String
        var secret: String

        /// The account headers, for an address on this server's own origin only; any
        /// other address — another host, a subdomain, the same host over plain HTTP —
        /// gets none.
        func headers(for url: URL) -> [String: String] {
            guard KomgaSource.sameOrigin(url, address) else { return [:] }
            if !username.isEmpty {
                return ["Authorization": "Basic " + Data("\(username):\(secret)".utf8).base64EncodedString()]
            }
            return secret.isEmpty ? [:] : ["X-API-Key": secret]
        }

        func url(_ path: String, query: [URLQueryItem] = []) -> URL? {
            var base = address.absoluteString
            while base.hasSuffix("/") { base.removeLast() }
            guard var parts = URLComponents(string: base + path) else { return nil }
            if !query.isEmpty { parts.queryItems = query }
            return parts.url
        }
    }

    // MARK: Addresses and origins

    /// The server address as typed: no scheme means HTTPS, an explicit `http://` stays
    /// (a server on the home network may have nothing else; the form says what that
    /// sends). Anything but HTTP(S), a missing host, or an account embedded in the
    /// address itself is refused, so no credential is ever kept in the source list.
    static func address(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host() != nil,
              url.user() == nil, url.password() == nil else { return nil }
        return URL(string: normalized(url)) ?? url
    }

    /// One spelling of a server address — lower-case scheme and host, no default port,
    /// no trailing slash, no query — so the same server always names the same source
    /// and the same account, however it was typed.
    static func normalized(_ address: URL) -> String {
        guard var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) else {
            return address.absoluteString
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string ?? address.absoluteString
    }

    /// Whether two addresses share an origin (`MangaHTTP.sameOrigin`): scheme, host
    /// and port. A path prefix (a reverse proxy's) is not part of it.
    static func sameOrigin(_ one: URL, _ other: URL) -> Bool { MangaHTTP.sameOrigin(one, other) }

    // MARK: Keys

    /// The installed source's key for a server address: adding the same server again
    /// updates its account instead of listing it twice.
    static func key(for address: URL) -> String {
        "komga-" + String(PluginChecksum.sha256(Data(normalized(address).utf8)).prefix(12))
    }

    /// Where a server's account is kept: one entry per profile and server, so the same
    /// server added in two profiles holds two accounts that never meet, and one
    /// profile's removal leaves the other's alone.
    static func credentialKey(scope: String, address: URL) -> String {
        "komga-account-" + String(PluginChecksum.sha256(Data((scope + "\n" + normalized(address)).utf8)).prefix(24))
    }

    static func credentialKey(profileRoot: URL, address: URL) -> String {
        credentialKey(scope: MangaSources.profileScope(root: profileRoot), address: address)
    }

    /// The server an installed Komga source names, with the open profile's account for
    /// it. A source that arrived from another device or profile has the address but no
    /// account here yet; re-adding the server fills it in.
    static func server(for key: String) throws -> Server {
        guard let installed = MangaSources.shared.installed(key), installed.isKomga, let address = installed.origin else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        let account = KomgaAccounts.account(
            credentialKey(profileRoot: MangaSources.shared.root, address: address)) ?? []
        return Server(address: address, username: account.first ?? "",
                      secret: account.count > 1 ? account[1] : "")
    }

    /// What the reader shows for the source: every series as the explore page, the
    /// server's libraries as its categories. A server that doesn't answer still
    /// describes itself; the explore page then says why it is empty.
    static func sourceInfo(_ installed: MangaInstalledSource, libraries: [(id: String, name: String)]) -> MangaSourceInfo {
        MangaSourceInfo(
            name: installed.name, key: installed.key, version: installed.version,
            explore: [MangaSourceInfo.ExplorePage(title: L10n.text("Series"), type: "singlePage", paged: true)],
            categoryTitle: L10n.text("Library"),
            categoryParts: libraries.isEmpty ? [] : [MangaSourceInfo.CategoryPart(
                name: "", itemType: "category", categories: libraries.map(\.name),
                params: libraries.map { Optional($0.id) })],
            hasCategoryComics: !libraries.isEmpty, canSearch: true,
            hasImageConfig: true, hasThumbnailConfig: true)
    }

    // MARK: Requests

    /// The session Komga requests go through: no cookies kept or sent, no stored
    /// credentials, and a redirect to another origin stripped of the account
    /// (`KomgaRedirects`). The shared session would carry the custom API-key header
    /// across hosts and keep whatever cookies the server set.
    private static let session: URLSession = {
        // Nothing on disk: one profile's answers would otherwise be there for another's account.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: KomgaRedirects.shared, delegateQueue: nil)
    }()

    /// A redirect's request as it may go: unchanged on the same origin, without the
    /// account headers on any other. Foundation drops `Authorization` itself when the
    /// host changes, but not a custom header, and not on an HTTPS-to-HTTP step down.
    /// Every header that names a secret goes (`BackupScrubber.isSecretHeader`), not only
    /// the two spellings this account uses, as the comic image loader has it.
    static func redirected(_ request: URLRequest, from original: URL?) -> URLRequest {
        guard let original, let target = request.url, !sameOrigin(target, original) else { return request }
        var stripped = request
        for name in (stripped.allHTTPHeaderFields ?? [:]).keys where BackupScrubber.isSecretHeader(name) {
            stripped.setValue(nil, forHTTPHeaderField: name)
        }
        return stripped
    }

    private static func request(_ server: Server, _ path: String, query: [URLQueryItem] = [],
                                  method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        guard let url = server.url(path, query: query) else { throw TVError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = method
        for (name, value) in server.headers(for: url) { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 401 || code == 403 {
                throw TVError.unsupported(L10n.text("The Komga server did not accept this account. Check the user name and password, or the API key."))
            }
            throw TVError.http(code)
        }
        return data
    }

    private static func json(_ server: Server, _ path: String, query: [URLQueryItem] = []) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await request(server, path, query: query))
    }

    /// Whether a server answers like Komga and accepts the account: its libraries.
    static func libraries(_ server: Server) async throws -> [(id: String, name: String)] {
        libraries(from: try await json(server, "/api/v1/libraries"))
    }

    static func libraries(from value: Any) -> [(id: String, name: String)] {
        (value as? [[String: Any]] ?? []).compactMap { item in
            guard let id = MangaValue.string(item["id"]), !id.isEmpty else { return nil }
            return (id, MangaValue.string(item["name"]) ?? id)
        }
    }

    /// A page of series, newest title order Komga sorts by; `library` narrows to one
    /// library (a category), `search` is the reader's keyword.
    static func series(_ server: Server, source: String, library: String? = nil,
                       search: String? = nil, page: Int) async throws -> MangaPage {
        var query = [URLQueryItem(name: "page", value: String(max(page - 1, 0))),
                     URLQueryItem(name: "size", value: "50"),
                     URLQueryItem(name: "sort", value: "metadata.titleSort,asc")]
        if let library, !library.isEmpty { query.append(URLQueryItem(name: "library_id", value: library)) }
        if let search, !search.isEmpty { query.append(URLQueryItem(name: "search", value: search)) }
        return seriesPage(from: try await json(server, "/api/v1/series", query: query),
                          server: server, source: source, requested: page)
    }

    static func seriesPage(from value: Any, server: Server, source: String, requested: Int) -> MangaPage {
        let item = value as? [String: Any] ?? [:]
        let comics = (item["content"] as? [[String: Any]] ?? []).compactMap { comic(from: $0, server: server, source: source) }
        let totalPages = MangaValue.int(item["totalPages"]) ?? 1
        let last = (item["last"] as? Bool) ?? (requested >= totalPages)
        return MangaPage(comics: comics, next: !last && !comics.isEmpty ? .page(requested + 1) : nil)
    }

    static func comic(from item: [String: Any], server: Server, source: String) -> MangaComic? {
        guard let id = MangaValue.string(item["id"]), !id.isEmpty else { return nil }
        let metadata = item["metadata"] as? [String: Any] ?? [:]
        let books = item["booksMetadata"] as? [String: Any] ?? [:]
        let title = MangaValue.string(metadata["title"]).flatMap { $0.isEmpty ? nil : $0 }
            ?? MangaValue.string(item["name"]) ?? id
        let count = MangaValue.int(item["booksCount"]) ?? 0
        let authors = (books["authors"] as? [[String: Any]] ?? [])
            .compactMap { MangaValue.string($0["name"]) }.filter { !$0.isEmpty }
        return MangaComic(id: id, sourceKey: source, title: title,
                          subtitle: authors.first ?? (count > 0 ? L10n.text("%lld chapters", count) : ""),
                          cover: server.url("/api/v1/series/\(id)/thumbnail")?.absoluteString ?? "",
                          tags: MangaValue.strings(metadata["genres"]) + MangaValue.strings(metadata["tags"]),
                          description: MangaValue.string(metadata["summary"]) ?? MangaValue.string(books["summary"]) ?? "")
    }

    /// A series and its books as chapters, in the order Komga numbers them. Every page
    /// of books is asked for: one page of a thousand would silently drop the chapters
    /// past it in a longer series. Each page goes to the same server through `json`, so
    /// the account headers keep their same-origin rule.
    static func details(_ server: Server, id: String, source: String) async throws -> MangaDetails {
        let seriesValue = try await json(server, "/api/v1/series/\(id)")
        var booksPages: [Any] = []
        var page = 0
        while true {
            let booksValue = try await json(server, "/api/v1/series/\(id)/books", query: [
                URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "size", value: "1000"),
                URLQueryItem(name: "sort", value: "metadata.numberSort,asc")])
            booksPages.append(booksValue)
            guard let next = nextBooksPage(after: booksValue, requested: page) else { break }
            page = next
        }
        return try details(series: seriesValue, booksPages: booksPages,
                           server: server, id: id, source: source)
    }

    /// The books page after `requested`, or nil when that page was the last: Komga's
    /// `last` says so outright, `totalPages` bounds it either way, and an empty page
    /// ends the walk rather than asking forever.
    static func nextBooksPage(after value: Any, requested: Int) -> Int? {
        let item = value as? [String: Any] ?? [:]
        let content = item["content"] as? [[String: Any]] ?? []
        if content.isEmpty || (item["last"] as? Bool) == true { return nil }
        if let totalPages = MangaValue.int(item["totalPages"]), totalPages > 0 {
            return requested + 1 < totalPages ? requested + 1 : nil
        }
        return (item["last"] as? Bool) == false ? requested + 1 : nil
    }

    static func details(series: Any, books: Any, server: Server, id: String, source: String) throws -> MangaDetails {
        try details(series: series, booksPages: [books], server: server, id: id, source: source)
    }

    static func details(series: Any, booksPages: [Any], server: Server, id: String, source: String) throws -> MangaDetails {
        guard let item = series as? [String: Any], let comic = comic(from: item, server: server, source: source) else {
            throw TVError.unsupported(L10n.text("The source returned no details for this comic."))
        }
        let metadata = item["metadata"] as? [String: Any] ?? [:]
        let booksMetadata = item["booksMetadata"] as? [String: Any] ?? [:]
        var tags: [(name: String, values: [String])] = []
        let authors = (booksMetadata["authors"] as? [[String: Any]] ?? [])
            .compactMap { MangaValue.string($0["name"]) }.filter { !$0.isEmpty }
        if !authors.isEmpty { tags.append((name: L10n.text("Author"), values: authors)) }
        let genres = MangaValue.strings(metadata["genres"]).filter { !$0.isEmpty }
        if !genres.isEmpty { tags.append((name: L10n.text("Genre"), values: genres)) }
        let status = MangaValue.string(metadata["status"]) ?? ""
        if !status.isEmpty { tags.append((name: L10n.text("Status"), values: [status])) }
        let content = booksPages.flatMap { ($0 as? [String: Any])?["content"] as? [[String: Any]] ?? [] }
        let chapters = content.compactMap { book -> MangaChapter? in
            guard let bookID = MangaValue.string(book["id"]), !bookID.isEmpty else { return nil }
            let bookMetadata = book["metadata"] as? [String: Any] ?? [:]
            let title = MangaValue.string(bookMetadata["title"]).flatMap { $0.isEmpty ? nil : $0 }
                ?? MangaValue.string(book["name"]) ?? bookID
            return MangaChapter(id: bookID, title: title)
        }
        return MangaDetails(comic: comic, tags: tags,
                            groups: chapters.isEmpty ? [] : [MangaChapterGroup(title: "", chapters: chapters)],
                            uploader: authors.first ?? "",
                            url: server.url("/series/\(id)")?.absoluteString ?? "")
    }

    /// A book's page image addresses, in page order. A one-shot series reads its only
    /// book, which the chapter list already names, so `chapter` is the book.
    static func pages(_ server: Server, book: String) async throws -> [String] {
        pages(from: try await json(server, "/api/v1/books/\(book)/pages"), server: server, book: book)
    }

    static func pages(from value: Any, server: Server, book: String) -> [String] {
        let numbers = (value as? [[String: Any]] ?? [])
            .compactMap { MangaValue.int($0["number"]) }.sorted()
        return numbers.compactMap { server.url("/api/v1/books/\(book)/pages/\($0)")?.absoluteString }
    }

    /// Reports where reading stopped: Komga counts pages from 1, the reader from 0, and
    /// the last page completes the book.
    static func reportProgress(_ server: Server, book: String, page: Int, pageCount: Int) async throws {
        let completed = pageCount > 0 && page >= pageCount - 1
        _ = try await request(server, "/api/v1/books/\(book)/read-progress", method: "PATCH",
                              body: ["page": page + 1, "completed": completed])
    }
}

/// Keeps a Komga account on its own origin across redirects: the request a redirect
/// proposes goes through `KomgaSource.redirected`, against the address first asked.
private final class KomgaRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = KomgaRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(KomgaSource.redirected(request, from: task.originalRequest?.url))
    }
}

/// Komga accounts, in a Keychain document of their own (`komga-accounts`): one entry
/// per profile and server (`KomgaSource.credentialKey`), holding the user name and
/// secret (an empty user name means the secret is an API key). Deliberately not
/// `MangaSourceData`: that store answers scripts, which may name any key, so a Komga
/// secret kept there could be read back by a comic source script. Nothing here is
/// reachable from a script. An account an earlier build left in `MangaSourceData` is
/// moved here on first read and taken out of the script-readable store.
enum KomgaAccounts {
    private static let vault = SecretVault(store: SecretStores.app, account: "komga-accounts", legacyFile: nil)
    private static let lock = NSLock()

    private static func map() throws -> [String: [String]] {
        guard let data = try vault.read() else { return [:] }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: [String]] ?? [:]
    }

    private static func save(_ map: [String: [String]]) throws {
        try vault.write(map.isEmpty ? nil : JSONSerialization.data(withJSONObject: map, options: .sortedKeys))
    }

    static func account(_ key: String) -> [String]? {
        lock.withLock {
            do {
                var map = try map()
                if let saved = map[key] { return saved }
                // Moved out of the script-readable store, where an earlier build kept it.
                guard let legacy = MangaSourceData.shared.value(key, "account") as? [String] else { return nil }
                map[key] = legacy
                try save(map)
                MangaSourceData.shared.remove(key)
                return legacy
            } catch {
                Diagnostics.shared.record(.warning, "secrets", "komga account not read: \(error)")
                return nil
            }
        }
    }

    static func has(_ key: String) -> Bool { account(key) != nil }

    @discardableResult
    static func set(_ key: String, username: String, secret: String) -> Bool {
        lock.withLock {
            do {
                var map = try map()
                map[key] = [username, secret]
                try save(map)
                // No copy may stay where a script could read it.
                MangaSourceData.shared.remove(key)
                return true
            } catch {
                Diagnostics.shared.record(.warning, "secrets", "komga account not saved: \(error)")
                return false
            }
        }
    }

    static func remove(_ key: String) {
        lock.withLock {
            do {
                var map = try map()
                if map.removeValue(forKey: key) != nil { try save(map) }
            } catch {
                Diagnostics.shared.record(.warning, "secrets", "komga account not removed: \(error)")
            }
            MangaSourceData.shared.remove(key)
        }
    }
}

/// One progress report per book and page at a time: turning pages quickly reports each
/// page once, and a failed report is dropped rather than retried over the reader.
actor KomgaProgress {
    static let shared = KomgaProgress()
    private var sent: [String: Int] = [:]

    func report(source: String, book: String, page: Int, pageCount: Int) async {
        let mark = MangaSources.profileScope(root: MangaSources.shared.root) + "|" + source + "|" + book
        guard sent[mark] != page else { return }
        sent[mark] = page
        do {
            try await KomgaSource.reportProgress(try KomgaSource.server(for: source),
                                                 book: book, page: page, pageCount: pageCount)
        } catch {
            sent[mark] = nil
            Diagnostics.shared.record(.warning, "komga.progress",
                                      "source=\(source) book=\(book) page=\(page) failed: \(error.localizedDescription.prefix(200))")
        }
    }
}

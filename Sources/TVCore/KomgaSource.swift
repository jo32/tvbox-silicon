import Foundation

/// A Komga server read as a comic source: its libraries are the categories, its series the
/// comics, and a series' books the chapters, over Komga's REST API (`/api/v1`). The server's
/// address is the installed source's origin; its account — a user name and password, or an
/// API key with no user name — is kept with the other comic sources' sign-ins in the
/// Keychain (`MangaSourceData`), never in the source list. Covers and pages need the same
/// account, so their headers are answered as a Tachiyomi source's are, and reading a book
/// reports its page back to the server (`read-progress`).
enum KomgaSource {
    /// One server: where it answers (a path prefix for a reverse proxy stays), and the
    /// account it asks for. An empty user name means `secret` is an API key.
    struct Server: Sendable {
        var address: URL
        var username: String
        var secret: String

        var headers: [String: String] {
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

    /// The installed source's key for a server address: adding the same server again
    /// updates its account instead of listing it twice.
    static func key(for address: URL) -> String {
        "komga-" + String(PluginChecksum.sha256(Data(address.absoluteString.utf8)).prefix(12))
    }

    /// The server an installed Komga source names, with the account kept for it. A source
    /// that arrived from another device has the address but no account yet; re-adding the
    /// server fills it in.
    static func server(for key: String) throws -> Server {
        guard let installed = MangaSources.shared.installed(key), installed.isKomga, let address = installed.origin else {
            throw TVError.unsupported(L10n.text("This comic source is no longer installed."))
        }
        let account = MangaSourceData.shared.value(key, "account") as? [String] ?? []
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

    private static func request(_ server: Server, _ path: String, query: [URLQueryItem] = [],
                                  method: String = "GET", body: [String: Any]? = nil) async throws -> Data {
        guard let url = server.url(path, query: query) else { throw TVError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = method
        for (name, value) in server.headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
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
        let last = item["last"] as? Bool ?? requested >= totalPages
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

    /// A series and its books as chapters, in the order Komga numbers them.
    static func details(_ server: Server, id: String, source: String) async throws -> MangaDetails {
        let seriesValue = try await json(server, "/api/v1/series/\(id)")
        let booksValue = try await json(server, "/api/v1/series/\(id)/books", query: [
            URLQueryItem(name: "page", value: "0"), URLQueryItem(name: "size", value: "1000"),
            URLQueryItem(name: "sort", value: "metadata.numberSort,asc")])
        return try details(series: seriesValue, books: booksValue,
                           server: server, id: id, source: source)
    }

    static func details(series: Any, books: Any, server: Server, id: String, source: String) throws -> MangaDetails {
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
        let content = (books as? [String: Any])?["content"] as? [[String: Any]] ?? []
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

/// One progress report per book and page at a time: turning pages quickly reports each
/// page once, and a failed report is dropped rather than retried over the reader.
actor KomgaProgress {
    static let shared = KomgaProgress()
    private var sent: [String: Int] = [:]

    func report(source: String, book: String, page: Int, pageCount: Int) async {
        let mark = source + "|" + book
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

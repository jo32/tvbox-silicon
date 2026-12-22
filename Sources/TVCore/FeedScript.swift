import Foundation

/// A feed made by a script: a Python or JavaScript spider that answers with articles instead of videos, for sites that
/// have no RSS feed of their own. It is added like any feed, and runs on the runtimes the video sources use.
///
/// A comment line that says only `@feed` near the top marks it (`# @feed` in Python, `// @feed` in JavaScript);
/// without the mark, the same file is a video source. `homeContent` (`home` in JavaScript) returns a JSON Feed
/// (jsonfeed.org): `title` and `items`. An item without its text gets it when it is opened, from
/// `detailContent([id])` (`detail(id)`), which returns the item's `content_html` or `content_text`.
/// Categories, filters, pages and search are a video source's own: `class`, `filters` and `pagecount` beside the items,
/// `categoryContent(tid, pg, filter, extend)` (`category`) and `searchContent(key, quick, pg)` (`search`).
/// Docs/FEED_SCRIPTS.md is the guide for authors.
struct FeedScript: Sendable {
    let site: Site
    let origin: URL

    /// The script in `data`, or nil when it isn't marked as a feed. A private script is opened to look for the mark.
    init?(_ data: Data, origin: URL) {
        let sealed = PrivateScript.header(of: data)
        let text: String
        if sealed != nil {
            guard let opened = try? PrivateScript.open(String(decoding: data, as: UTF8.self)) else { return nil }
            text = String(opened.prefix(Self.markRange))
        } else {
            guard !data.starts(with: Data("PK".utf8)) else { return nil }
            text = String(decoding: data.prefix(Self.markRange), as: UTF8.self)
        }
        guard let mark = text.firstMatch(of: #/(?m)^[ \t\u{FEFF}]*(#|//|/?\*+)[ \t]*@feed[ \t]*\r?$/#) else { return nil }
        // A page about feed scripts is none: a web page, or Markdown that shows the mark in an example.
        guard text.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) != "<",
              text[..<mark.range.lowerBound].firstMatch(of: #/(?m)^[ \t]*```/#) == nil else { return nil }
        // The comment's own form names the language, whatever the address is called.
        let runtime = sealed?.runtime ?? (mark.1 == "#" ? .python : .javascript)
        let file = origin.deletingPathExtension().lastPathComponent
        let key = file.isEmpty || file == "/" ? "feed" : file
        let api = origin.absoluteString
        var site = Site(key: key, name: key, type: 3, api: api,
                        raw: ["key": .string(key), "name": .string(key), "type": .number(3), "api": .string(api)])
        if site.runtime != runtime { site.detectedRuntime = runtime }
        self.site = site
        self.origin = origin
    }

    private static let markRange = 8_192

    /// The feed the script in `data`, just downloaded from `origin`, answers with; nil when `data` is no feed script.
    static func read(_ data: Data, origin: URL, http: HTTPClient) async throws -> FeedDocument? {
        guard let script = FeedScript(data, origin: origin) else { return nil }
        await FeedScriptCopies.shared.use(data, for: origin)
        let answer = try await CatalogClient(site: script.site, origin: origin, http: http).scriptAnswer([:])
        try Task.checkCancellation()
        return try document(answer, base: origin)
    }

    /// One article's text as HTML, asked of the script when the article is opened.
    static func content(of id: String, feed: URL, http: HTTPClient) async throws -> String? {
        let data = try await PluginDownloads.shared.data(at: feed, http: http)
        guard let script = FeedScript(data, origin: feed) else { return nil }
        return content(try await CatalogClient(site: script.site, origin: feed, http: http).scriptAnswer(["ac": "detail", "ids": id]))
    }

    /// One page of a script's list.
    struct Page: Sendable {
        var items: [FeedDocument.Item]
        /// How many pages the list has, as the script says (`pagecount`), else 1.
        var pages: Int
    }

    /// A page of the script's feed (from its second: the first is `read`'s), of one of its categories, or of its search.
    /// Nil when it has no answer: a script without a search, say.
    static func page(_ request: FeedBrowser.Request, of feed: FeedSubscription, page: Int, http: HTTPClient) async throws -> Page? {
        let data = try await PluginDownloads.shared.data(at: feed.address, http: http)
        guard let script = FeedScript(data, origin: feed.address) else { return nil }
        let answer = try await CatalogClient(site: script.site, origin: feed.address, http: http)
            .scriptAnswer(parameters(request, page: page))
        return try self.page(answer, site: feed.site ?? feed.address)
    }

    /// What the runtimes are asked, as `CatalogClient.list` asks a video source. The feed's own list is the category "".
    static func parameters(_ request: FeedBrowser.Request, page: Int) -> [String: String] {
        var params = ["pg": String(page)]
        switch request {
        case .search(let words): params["wd"] = words; params["quick"] = "false"
        case .latest: params["ac"] = "detail"; params["t"] = ""
        case .category(let id, let choices):
            params["ac"] = "detail"; params["t"] = id
            params.merge(CatalogClient.filterParameters(choices, siteType: 3)) { _, new in new }
        }
        return params
    }

    static func page(_ json: [String: JSONValue], site: URL) throws -> Page? {
        guard let list = json["items"]?.array else {
            if let message = json["msg"]?.string, !message.isEmpty { throw TVError.unsupported(message) }
            return nil
        }
        let site = FeedParser.address(json["home_page_url"]?.string, base: site) ?? site
        return Page(items: items(list, site: site), pages: max(1, json["pagecount"]?.int ?? 1))
    }

    /// The home answer's `class` and `filters` as they are kept with the feed; nil without categories.
    private static func menu(_ json: [String: JSONValue]) -> String? {
        guard json["class"]?.array?.isEmpty == false else { return nil }
        let menu = json.filter { $0.key == "class" || $0.key == "filters" }
        // The list of feeds stays in memory: a menu this long is a mistake.
        guard let data = try? JSONEncoder().encode(menu), data.count <= 500_000 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func categories(menu: String?, origin: URL) -> [Category] {
        guard let menu, let json = try? JSONDecoder().decode([String: JSONValue].self, from: Data(menu.utf8)) else { return [] }
        var seen = Set<String>()
        // "" is the feed's own list.
        return CatalogPage(json: json, origin: origin).categories.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    // MARK: JSON Feed

    /// A JSON Feed as the RSS section keeps feeds. Relative addresses resolve against the feed's site, else the script.
    static func document(_ json: [String: JSONValue], base: URL) throws -> FeedDocument {
        let menu = menu(json)
        // A script can list its articles in categories only.
        guard let list = json["items"]?.array ?? (menu == nil ? nil : []) else {
            if let message = json["msg"]?.string, !message.isEmpty { throw TVError.unsupported(message) }
            throw TVError.unsupported(L10n.text("This feed script returned no articles."))
        }
        let link = FeedParser.address(json["home_page_url"]?.string, base: base)
        let site = link ?? base
        let summary = json["description"]?.string.map(HTMLText.plain)
        return FeedDocument(title: HTMLText.plain(json["title"]?.string ?? ""), link: link,
                            summary: summary?.isEmpty == false ? summary : nil,
                            image: FeedParser.address(json["icon"]?.string ?? json["favicon"]?.string, base: site),
                            items: items(list, site: site), author: author(json), isScript: true,
                            menu: menu, pages: json["pagecount"]?.int)
    }

    /// A JSON Feed's items; relative addresses resolve against `site`.
    private static func items(_ list: [JSONValue], site: URL) -> [FeedDocument.Item] {
        var seen = Set<String>()
        return list.compactMap { value -> FeedDocument.Item? in
            guard let item = value.object else { return nil }
            let title = HTMLText.plain(item["title"]?.string ?? "")
            let link = FeedParser.address(item["url"]?.string, base: site)
            let named = item["id"]?.string ?? ""
            let id = !named.isEmpty ? named : link?.absoluteString ?? title
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            let summary = item["summary"]?.string.map(HTMLText.plain)
            return FeedDocument.Item(id: id, title: title, link: link, author: author(item),
                                     published: date(item["date_published"]), updated: date(item["date_modified"]),
                                     summary: summary?.isEmpty == false ? summary : nil, content: content(item),
                                     image: FeedParser.address(item["image"]?.string ?? item["banner_image"]?.string, base: site))
        }
    }

    /// An item's text: its HTML, or its plain text as HTML. Nil when it has neither.
    static func content(_ item: [String: JSONValue]) -> String? {
        if let html = item["content_html"]?.string, !html.isEmpty { return html }
        guard let text = item["content_text"]?.string, !text.isEmpty else { return nil }
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return escaped.split(whereSeparator: \.isNewline).map { "<p>\($0)</p>" }.joined()
    }

    private static func author(_ json: [String: JSONValue]) -> String? {
        let name = (json["authors"]?.array?.first ?? json["author"])?.object?["name"]?.string
        return name?.isEmpty == false ? name : nil
    }

    /// JSON Feed's RFC 3339 date, any date an RSS feed writes, or a Unix time in seconds or milliseconds.
    private static func date(_ value: JSONValue?) -> Date? {
        guard let text = value?.string, !text.isEmpty else { return nil }
        if let number = Double(text) {
            guard number > 0 else { return nil }
            return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1_000 : number)
        }
        return FeedParser.date(text)
    }
}

/// Makes a script that was just downloaded the one that runs: the runtimes keep a copy of their own, and a running
/// JavaScript session keeps the code it started with.
private actor FeedScriptCopies {
    static let shared = FeedScriptCopies()
    private var digests: [URL: String] = [:]

    func use(_ data: Data, for url: URL) async {
        await PluginDownloads.shared.store(data, for: url)
        if ImportedFiles.isImported(url.absoluteString) == false {
            ScriptModuleCache.save(String(decoding: data, as: UTF8.self), to: ScriptModuleCache.file(for: url.absoluteString))
        }
        let digest = PluginChecksum.sha256(data)
        let changed = digests[url].map { $0 != digest } ?? false
        digests[url] = digest
        if changed { await ScriptRuntime.shared.forget(scriptURL: url) }
    }
}

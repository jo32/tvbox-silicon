import Foundation

/// One RSS/Atom feed the viewer subscribed to (#6035): where it lives and what it calls itself.
/// The title, site and picture are the channel's own, refreshed with its articles; a feed added
/// from an OPML list starts with the list's name for it and no articles until it is first fetched.
public struct FeedSubscription: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var title: String
    /// The site the feed belongs to (the channel link), when the feed names one.
    public var site: URL?
    public var summary: String?
    public var image: URL?
    public var added: Date
    /// When its articles were last fetched; nil while an OPML-added feed has never been fetched.
    public var updated: Date?
    /// How many of its cached articles are unread, kept with the list so counts need no article read; nil in a
    /// list saved before the count was kept, until `FeedLibrary` counts it.
    public var unread: Int?
    /// False while the viewer has turned this feed off: it is not refreshed, but its saved articles stay.
    /// Nil in a list saved before feeds could be turned off, which means on.
    public var enabled: Bool?
    /// Why the last refresh failed, kept so the feed can be found among many; nil after a success.
    public var lastError: String?
    /// When the last refresh failed.
    public var lastFailedAt: Date?
    /// The OPML folder the feed was imported under, as a path ("News / Tech"); nil for a feed
    /// added on its own, or imported before folders were kept, until its list is imported again.
    public var folder: String?
    /// Whether a script makes this feed (`FeedScript`); nil for an RSS or Atom feed.
    public var isScript: Bool?
    /// The script's categories with their filters, as its home answer gave them (`FeedScript.menu`).
    public var menu: String?
    /// How many pages the script's own list has; nil when it says nothing, which means one.
    public var pages: Int?
    /// The script lists its articles in categories only: it has no list of its own.
    public var categoriesOnly: Bool?
    /// The categories a script offers, in its order; decoded each time, so read once per use.
    public var categories: [Category] { FeedScript.categories(menu: menu, origin: address) }
    public var id: URL { address }
    public var isEnabled: Bool { enabled ?? true }
    public var isFailed: Bool { lastFailedAt != nil }
    /// Never fetched yet: an OPML import past the refresh limits, so no failure was ever recorded for it.
    public var isUnfetched: Bool { updated == nil }
    /// What the Couldn't refresh filter gathers: feeds whose last refresh failed and feeds never
    /// fetched at all, which otherwise have no mark and cannot be found among many.
    public var needsAttention: Bool { isFailed || isUnfetched }

    public init(address: URL, title: String, site: URL? = nil, summary: String? = nil, image: URL? = nil,
                added: Date = Date(), updated: Date? = nil, unread: Int? = nil,
                enabled: Bool? = nil, lastError: String? = nil, lastFailedAt: Date? = nil, folder: String? = nil) {
        self.address = address; self.title = title; self.site = site; self.summary = summary
        self.image = image; self.added = added; self.updated = updated; self.unread = unread
        self.enabled = enabled; self.lastError = lastError; self.lastFailedAt = lastFailedAt; self.folder = folder
    }
}

/// One cached article and whether it has been read. Its identity is the feed plus the item's own
/// key (`<guid>`, Atom `<id>`, else its link), so the same story in two feeds reads separately.
public struct FeedArticle: Hashable, Sendable, Identifiable {
    public var feed: URL
    public var item: FeedDocument.Item
    public var read: Bool
    public var id: String { Self.id(item.id, in: feed) }
    static func id(_ item: String, in feed: URL) -> String { feed.absoluteString + "\n" + item }

    public init(feed: URL, item: FeedDocument.Item, read: Bool = false) {
        self.feed = feed; self.item = item; self.read = read
    }
}

/// Which of a list's articles the RSS page shows (#6881): all of them, or only the unread ones, as
/// NetNewsWire's Unread feed does. Read state is asked per article, because the page's own changes
/// since the list was read count too.
public enum FeedArticleFilter {
    public static func shown(_ articles: [FeedArticle], unreadOnly: Bool,
                             isRead: (FeedArticle) -> Bool) -> [FeedArticle] {
        unreadOnly ? articles.filter { !isRead($0) } : articles
    }
}

/// One feed an OPML list names: the outline's name for it, the address to fetch (`xmlUrl`), and
/// the folder outlines it sits under, as a path ("News / Tech"), when it sits under any.
public struct FeedOutline: Hashable, Sendable {
    /// What an outline holds: an article feed, or a podcast when it says `type="podcast"`.
    /// Anything else (no type, `type="rss"`, a type this app doesn't know) is an article feed,
    /// as OPML lists have always been read.
    public enum Kind: String, Hashable, Sendable { case article, podcast }
    public var title: String
    public var address: URL
    public var folder: String?
    public var kind: Kind

    public init(title: String, address: URL, folder: String? = nil, kind: Kind = .article) {
        self.title = title; self.address = address; self.folder = folder; self.kind = kind
    }
}

/// Reads OPML subscription lists — the file feed readers exchange, and the one a feed directory
/// (plink.anyfeeder.com's `feeds-zh.opml`, say) offers for adding every feed it lists at once.
public enum OPMLParser {
    /// The feeds `data` lists, in list order, a feed listed twice kept once. Nil when the document
    /// is not OPML at all; an OPML file that lists no feed gives an empty array.
    public static func outlines(_ data: Data) -> [FeedOutline]? {
        // No entity expansion, as with feeds: the list is untrusted input.
        guard !String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        guard reader.isOPML else { return nil }
        return reader.outlines
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var isOPML = false
        private(set) var outlines: [FeedOutline] = []
        private var seen = Set<String>()
        private var depth = 0
        /// The names of the outlines enclosing the current one, outermost first; nil for an
        /// outline that names neither text nor title.
        private var enclosing: [String?] = []

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if depth == 0 { isOPML = element.lowercased() == "opml" }
            depth += 1
            // Outlines nest (a folder of feeds holds outlines of its own); every outline that
            // names a feed address counts, wherever it sits.
            guard isOPML, element.lowercased() == "outline" else { return }
            // Writers disagree on the attribute's case (`xmlUrl`, `xmlURL`); the name is the same.
            let fields = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) },
                                    uniquingKeysWith: { first, _ in first })
            let name = [fields["text"], fields["title"]]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            // An outline without a feed address is a folder: its name categorises the feeds
            // under it, nested folders as a path. Pushed either way, so a feed outline holding
            // outlines of its own categorises them too.
            defer { enclosing.append(name) }
            guard outlines.count < 5_000,
                  let text = fields["xmlurl"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let address = URL(string: text),
                  address.scheme == "http" || address.scheme == "https", address.host != nil,
                  seen.insert(address.absoluteString).inserted else { return }
            let folder = enclosing.compactMap { $0 }.joined(separator: " / ")
            let kind: FeedOutline.Kind = fields["type"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == "podcast" ? .podcast : .article
            outlines.append(FeedOutline(title: name ?? address.host() ?? text, address: address,
                                        folder: folder.isEmpty ? nil : folder, kind: kind))
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                    qualifiedName: String?) {
            depth -= 1
            if isOPML, element.lowercased() == "outline", !enclosing.isEmpty { enclosing.removeLast() }
        }
    }
}

/// The feeds the viewer subscribed to, their cached articles and which of them have been read
/// (#6035). A feed is added like any subscription (Add Subscription detects it, and an OPML list
/// adds every feed it names) and feeds the RSS section. Files, not UserDefaults: a feed's
/// articles run to hundreds of kilobytes, and tvOS defaults have a low ceiling.
///
/// Only the list of feeds, with each feed's unread count, stays in memory. Articles stay on disk: lists read a
/// light copy of a feed's articles (titles, dates, short summaries) when they show it, and the reader reads one
/// article's full text when it opens. An OPML directory can subscribe thousands of feeds, and holding every
/// one's articles and HTML from launch would cost hundreds of megabytes.
public final class FeedLibrary: @unchecked Sendable {
    public static let shared = FeedLibrary()

    /// Posted on the main queue when subscriptions, articles or read state change. `userInfo["articles"]` is false
    /// when only read state changed, which lists that already show the change need not read again.
    public static let changedNotification = Notification.Name("FeedLibrary.changed")

    /// The most articles kept per feed. A feed's own window is usually far smaller (plink's run
    /// about twenty); this keeps a prolific feed's cache bounded without dropping its recent past.
    public static let maxArticlesPerFeed = 200
    /// The most bytes one feed fetch accepts. A single feed is commonly a few hundred kilobytes
    /// (plink's are about 145 KB); a generous 10 MB covers the large ones without letting a
    /// mistaken address download without bound.
    public static let fetchLimit = 10_000_000
    /// Read keys kept per feed beyond the cached articles, so a story the cache dropped and the
    /// feed lists again does not come back unread.
    private static let maxReadKeysPerFeed = 1_000

    /// Where the RSS section keeps its files, as the Novels section keeps its own. QA runs with `-qaIsolatedData`
    /// keep feeds of their own beside it, so a test never reads or changes the viewer's.
    public static var defaultRoot: URL {
        let folder = UserDefaults.standard.bool(forKey: "qaIsolatedData") ? "com.tvbox.yingxia/Feeds-QA" : "com.tvbox.yingxia/Feeds"
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        return URL.cachesDirectory.appending(path: folder, directoryHint: .isDirectory)
        #else
        return URL.applicationSupportDirectory.appending(path: folder, directoryHint: .isDirectory)
        #endif
    }

    /// One feed's cached articles and read keys, newest first. Stored twice: in full (`Articles/`, for the
    /// reader) and as listing copies without the full text (`Lists/`, for lists and counts).
    private struct Cache: Codable {
        var items: [FeedDocument.Item] = []
        /// Read item keys, oldest marked first, so the cap drops the longest-read.
        var read: [String] = []

        var unread: Int {
            let read = Set(read)
            return items.count { !read.contains($0.id) }
        }
        var listing: Cache { Cache(items: items.map(\.listing), read: read) }
    }

    /// Guards `listed`; held only briefly, never across file work.
    private let lock = NSLock()
    /// Serialises the read-modify-write of article files, so two changes to one feed never lose either.
    private let fileLock = NSLock()
    private var listed: [FeedSubscription]
    /// Articles a script listed that aren't saved (`FeedBrowser`), in full, so the reader can open them: the ones
    /// listed last, by `FeedArticle.id`. An older one is asked of the script again when it is opened.
    private var visited: [String: FeedDocument.Item] = [:]
    private var visitedOrder: [String] = []
    private static let maxVisited = 400
    /// The starred articles (#6881) as lists show them, starred last first. Each is kept in full in `Starred/` too: its
    /// feed drops it in time, and a star is there to find the article again. Guarded by `lock`.
    private var starred: [Starred] = []
    private struct Starred: Codable {
        var feed: URL
        var item: FeedDocument.Item
        var id: String { FeedArticle.id(item.id, in: feed) }
    }
    private var starredFile: URL { root.appendingPathComponent("starred.json") }
    private func starredFile(_ id: String) -> URL {
        root.appendingPathComponent("Starred", isDirectory: true).appendingPathComponent(PluginChecksum.sha256(Data(id.utf8)) + ".json")
    }
    private let root: URL
    private var feedsFile: URL { root.appendingPathComponent("feeds.json") }
    private func file(_ address: URL, in folder: String) -> URL {
        root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(PluginChecksum.sha256(Data(address.absoluteString.utf8)) + ".json")
    }

    /// `root` is the RSS section's folder; tests pass their own.
    init(root: URL = FeedLibrary.defaultRoot) {
        self.root = root
        listed = Self.savedList(root.appendingPathComponent("feeds.json"))
        starred = Self.savedList(root.appendingPathComponent("starred.json"))
        // A list saved before it kept unread counts: count them once, off the main thread, a feed at a time.
        let uncounted = listed.filter { $0.unread == nil }.map(\.address)
        if !uncounted.isEmpty {
            Task.detached(priority: .utility) { [weak self] in self?.count(uncounted) }
        }
    }

    /// A saved list (`feeds.json`, `starred.json`): a file this build can't decode is set aside under a
    /// `.corrupt-` name before the empty list it reads as is saved back over it, as the download lists do
    /// (`DamagedFile`). No file, or an empty one, is an empty list.
    private static func savedList<Item: Decodable>(_ file: URL) -> [Item] {
        DamagedFile.list([Item].self, from: file) ?? []
    }

    private func count(_ feeds: [URL]) {
        var counts: [URL: Int] = [:]
        for address in feeds { counts[address] = listCache(address).unread }
        lock.withLock {
            for index in listed.indices where listed[index].unread == nil {
                listed[index].unread = counts[listed[index].address] ?? 0
            }
            saveLocked()
        }
        changed(articles: false)
    }

    public var subscriptions: [FeedSubscription] { lock.withLock { listed } }
    public var isEmpty: Bool { lock.withLock { listed.isEmpty } }
    public func subscription(_ address: URL) -> FeedSubscription? {
        lock.withLock { listed.first { $0.address == address } }
    }

    /// A feed's articles for a list, newest first: titles, dates and short summaries, without the full text
    /// (`item(_:in:)` reads that). Reads a file: call it off the main thread.
    public func articles(in feed: URL) -> [FeedArticle] {
        let cache = listCache(feed)
        let read = Set(cache.read)
        return cache.items.map { FeedArticle(feed: feed, item: $0.listing, read: read.contains($0.id)) }
    }

    /// The newest `limit` articles across every feed (or only the feeds in `among`), for lists. The feeds are
    /// read one at a time and only the newest `limit` are kept between them, so a large directory of feeds
    /// never sits in memory together.
    /// `unreadOnly`: only the unread ones (#6881), so older unread articles are found past a run of read ones.
    public func newestArticles(limit: Int, among: Set<URL>? = nil, unreadOnly: Bool = false) -> [FeedArticle] {
        var kept: [FeedArticle] = []
        for feed in subscriptions where feed.updated != nil && (among?.contains(feed.address) ?? true) {
            let articles = FeedArticleFilter.shown(articles(in: feed.address), unreadOnly: unreadOnly, isRead: \.read)
            kept = Array(Self.newestFirst(kept + articles).prefix(limit))
        }
        return kept
    }

    /// Every feed's cached articles together, newest first; undated ones keep their feed's order
    /// after the dated ones.
    public var allArticles: [FeedArticle] { newestArticles(limit: .max) }

    /// One article in full, as the reader shows it: read from the feed's file when it opens, never kept here.
    public func item(_ id: String, in feed: URL) -> FeedDocument.Item? {
        (try? Data(contentsOf: file(feed, in: "Articles")))
            .flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }?
            .items.first { $0.id == id } ?? lock.withLock { visited[FeedArticle.id(id, in: feed)] }
            ?? (try? Data(contentsOf: starredFile(FeedArticle.id(id, in: feed)))).flatMap { try? JSONDecoder().decode(Starred.self, from: $0).item }
    }

    // MARK: Starred articles

    public var starredIDs: Set<String> { lock.withLock { Set(starred.map(\.id)) } }

    /// The starred articles, starred last first, whether or not their feeds still have them. Reads files: call it off
    /// the main thread.
    public func starredArticles() -> [FeedArticle] {
        let kept = lock.withLock { starred }
        let read = Dictionary(uniqueKeysWithValues: Set(kept.map(\.feed)).map { ($0, Set(listCache($0).read)) })
        return kept.map { FeedArticle(feed: $0.feed, item: $0.item, read: read[$0.feed]?.contains($0.item.id) == true) }
    }

    /// Stars an article, keeping a copy of it, or takes the star and the copy away. Works on files: call it off the main thread.
    public func setStarred(_ on: Bool, _ article: FeedArticle) {
        let file = starredFile(article.id)
        fileLock.withLock {
            if on {
                let full = Starred(feed: article.feed, item: item(article.item.id, in: article.feed) ?? article.item)
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(full) { try? data.write(to: file, options: .atomic) }
            } else {
                try? FileManager.default.removeItem(at: file)
            }
            lock.withLock {
                starred.removeAll { $0.id == article.id }
                if on { starred.insert(Starred(feed: article.feed, item: article.item.listing), at: 0) }
                saveStarredLocked()
            }
        }
    }

    /// Callers hold `lock`.
    private func saveStarredLocked() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(starred) { try? data.write(to: starredFile, options: .atomic) }
    }

    /// A removed feed's starred articles go with its others. Callers hold `fileLock`.
    private func removeStarred(of feeds: Set<URL>) {
        let gone: [String] = lock.withLock {
            let gone = starred.filter { feeds.contains($0.feed) }.map(\.id)
            guard !gone.isEmpty else { return [] }
            starred.removeAll { feeds.contains($0.feed) }
            saveStarredLocked()
            return gone
        }
        for id in gone { try? FileManager.default.removeItem(at: starredFile(id)) }
    }

    /// Keeps articles a script just listed at hand for the reader, and returns them as lists show them. Reads a file:
    /// call it off the main thread.
    func visit(_ items: [FeedDocument.Item], in feed: URL) -> [FeedArticle] {
        let read = Set(listCache(feed).read)
        lock.withLock {
            for item in items {
                let key = FeedArticle.id(item.id, in: feed)
                var item = item
                if let kept = visited[key] { item.content = item.content ?? kept.content } else { visitedOrder.append(key) }
                visited[key] = item
            }
            for key in visitedOrder.prefix(max(0, visitedOrder.count - Self.maxVisited)) { visited[key] = nil }
            visitedOrder.removeFirst(max(0, visitedOrder.count - Self.maxVisited))
        }
        return items.map { FeedArticle(feed: feed, item: $0.listing, read: read.contains($0.id)) }
    }

    /// The saved articles whose title, author or short summary has `words`, newest first. Reads files: call it off the
    /// main thread.
    public func search(_ words: String, among: Set<URL>, limit: Int) -> [FeedArticle] {
        var found: [FeedArticle] = []
        for feed in subscriptions where feed.updated != nil && among.contains(feed.address) {
            if Task.isCancelled { return [] }
            let matches = articles(in: feed.address).filter { article in
                [article.item.title, article.item.author, article.item.summary].contains { $0?.localizedStandardContains(words) == true }
            }
            if !matches.isEmpty { found = Array(Self.newestFirst(found + matches).prefix(limit)) }
        }
        return found
    }

    /// One article's paragraphs for the reader. A script's feed can list articles without their text: it is asked for
    /// it the first time one is opened, and the text is kept with the article. When that fails, the summary shows.
    public func paragraphs(of id: String, in feed: URL, http: HTTPClient = HTTPClient()) async -> [String]? {
        let item = item(id, in: feed), isScript = subscription(feed)?.isScript == true
        // A script's article that is neither saved nor among the last listed is still the script's to give.
        guard item != nil || isScript else { return nil }
        guard item?.content == nil, isScript else { return item?.paragraphs }
        do {
            guard let content = try await FeedScript.content(of: id, feed: feed, http: http) else { return item?.paragraphs }
            keep(content, of: id, in: feed)
            return HTMLText.paragraphs(content)
        } catch {
            if !(error is CancellationError), !Task.isCancelled {
                Diagnostics.shared.failure("feed.article", "host=\(feed.host() ?? "-")", error)
            }
            return item?.paragraphs
        }
    }

    /// Keeps an article's text once it came; lists hold none, so nothing on screen changes.
    func keep(_ content: String, of id: String, in feed: URL) {
        lock.withLock { visited[FeedArticle.id(id, in: feed)]?.content = content }
        fileLock.withLock {
            let copy = starredFile(FeedArticle.id(id, in: feed))
            if var kept = (try? Data(contentsOf: copy)).flatMap({ try? JSONDecoder().decode(Starred.self, from: $0) }) {
                kept.item.content = content
                if let data = try? JSONEncoder().encode(kept) { try? data.write(to: copy, options: .atomic) }
            }
            var cache = fullCache(feed)
            guard let index = cache.items.firstIndex(where: { $0.id == id }) else { return }
            cache.items[index].content = content
            write(cache, for: feed)
        }
    }

    public func unreadCount(in feed: URL) -> Int { subscription(feed)?.unread ?? 0 }
    public var unreadCount: Int { subscriptions.reduce(0) { $0 + ($1.unread ?? 0) } }

    // MARK: Adding and removing

    /// Adds (or refreshes) a feed from a document already downloaded from `address`: its articles
    /// merge into the cache by item key, so read state survives and a story the feed still lists
    /// is updated in place. Adding a feed already subscribed is how it is refreshed by hand.
    @discardableResult
    public func add(_ address: URL, document: FeedDocument) -> FeedSubscription {
        let unread: Int = fileLock.withLock {
            var cache = fullCache(address)
            cache.items = Self.merged(existing: cache.items, incoming: document.items)
            write(cache, for: address)
            return cache.unread
        }
        let subscription: FeedSubscription = lock.withLock {
            var next = listed.first { $0.address == address } ?? FeedSubscription(address: address, title: "")
            if !document.title.isEmpty { next.title = document.title }
            if next.title.isEmpty { next.title = address.host() ?? address.absoluteString }
            if let site = document.link { next.site = site }
            if let summary = document.summary { next.summary = summary }
            if let image = document.image { next.image = image }
            next.isScript = document.isScript
            next.menu = document.menu
            next.pages = document.pages
            next.categoriesOnly = document.menu != nil && document.items.isEmpty ? true : nil
            next.updated = Date()
            next.unread = unread
            next.lastError = nil
            next.lastFailedAt = nil
            if let index = listed.firstIndex(where: { $0.address == address }) { listed[index] = next }
            else { listed.append(next) }
            saveLocked()
            return next
        }
        changed(articles: true)
        Diagnostics.shared.record(.info, "feed.add",
                                  "host=\(address.host() ?? "-") articles=\(document.items.count)")
        return subscription
    }

    /// Adds a feed an OPML list named, without fetching it: it carries the list's name and no
    /// articles until its first refresh. False when the feed is already subscribed, so importing
    /// a list again adds only what is new.
    @discardableResult
    public func add(_ address: URL, title: String) -> Bool {
        add([FeedOutline(title: title, address: address)]) == 1
    }

    /// Adds every feed an OPML list names, as `add(_:title:)` adds one, saving the list once. Returns how many
    /// were new. A feed already subscribed keeps its articles and place; importing its list again
    /// only fills in the folder it sits under, so feeds imported before folders were kept gain
    /// their category by re-importing.
    @discardableResult
    public func add(_ outlines: [FeedOutline]) -> Int {
        let (added, recategorised): (Int, Bool) = lock.withLock {
            var added = 0
            var recategorised = false
            var seen = Set<URL>()
            for outline in outlines where seen.insert(outline.address).inserted {
                if let index = listed.firstIndex(where: { $0.address == outline.address }) {
                    if let folder = outline.folder, listed[index].folder != folder {
                        listed[index].folder = folder
                        recategorised = true
                    }
                    continue
                }
                let name = outline.title.trimmingCharacters(in: .whitespacesAndNewlines)
                listed.append(FeedSubscription(address: outline.address,
                                               title: name.isEmpty ? (outline.address.host() ?? outline.address.absoluteString) : name,
                                               unread: 0, folder: outline.folder))
                added += 1
            }
            if added > 0 || recategorised { saveLocked() }
            return (added, recategorised)
        }
        if added > 0 || recategorised { changed(articles: false) }
        return added
    }

    public func remove(_ address: URL) {
        lock.withLock {
            listed.removeAll { $0.address == address }
            saveLocked()
        }
        fileLock.withLock {
            try? FileManager.default.removeItem(at: file(address, in: "Articles"))
            try? FileManager.default.removeItem(at: file(address, in: "Lists"))
            removeStarred(of: [address])
        }
        changed(articles: true)
    }

    /// Removes several feeds at once (the podcasts an OPML list moves to Music › Podcasts),
    /// with one save and one change notice however many there are. Addresses that aren't
    /// subscribed are skipped; returns how many were removed.
    @discardableResult
    public func remove(_ addresses: Set<URL>) -> Int {
        guard !addresses.isEmpty else { return 0 }
        let removed: [URL] = lock.withLock {
            let gone = listed.map(\.address).filter { addresses.contains($0) }
            guard !gone.isEmpty else { return [] }
            listed.removeAll { addresses.contains($0.address) }
            saveLocked()
            return gone
        }
        guard !removed.isEmpty else { return 0 }
        fileLock.withLock {
            for address in removed {
                try? FileManager.default.removeItem(at: file(address, in: "Articles"))
                try? FileManager.default.removeItem(at: file(address, in: "Lists"))
            }
            removeStarred(of: Set(removed))
        }
        changed(articles: true)
        return removed.count
    }

    /// Moves a feed one place among the feeds in its own folder (#11200), keeping the order the
    /// picker lists. Feeds in other folders keep their places, so a move never regroups anything.
    /// False for a feed that isn't subscribed, or already first or last in its folder.
    @discardableResult
    public func move(_ address: URL, by step: Int) -> Bool {
        let moved: Bool = lock.withLock {
            guard let index = listed.firstIndex(where: { $0.address == address }) else { return false }
            let folder = listed[index].folder
            let peers = listed.indices.filter { listed[$0].folder == folder }
            guard let place = peers.firstIndex(of: index), peers.indices.contains(place + step) else { return false }
            listed.swapAt(index, peers[place + step])
            saveLocked()
            return true
        }
        if moved { changed(articles: false) }
        return moved
    }

    /// Turns a feed on or off. An off feed is not refreshed and its saved articles leave All Feeds
    /// (they stay cached, and the Off filter still shows them).
    public func setEnabled(_ address: URL, _ enabled: Bool) {
        lock.withLock {
            guard let index = listed.firstIndex(where: { $0.address == address }) else { return }
            listed[index].enabled = enabled
            saveLocked()
        }
        changed(articles: false)
    }

    /// Records why a refresh failed, so the feed stays findable; a success clears it in `add`.
    public func recordFailure(_ address: URL, message: String) {
        lock.withLock {
            guard let index = listed.firstIndex(where: { $0.address == address }) else { return }
            listed[index].lastError = message
            listed[index].lastFailedAt = Date()
            saveLocked()
        }
        changed(articles: false)
    }

    /// The feeds a refresh should fetch: the ones turned on.
    public var refreshable: [FeedSubscription] { subscriptions.filter(\.isEnabled) }

    // MARK: Refreshing

    /// Fetches a feed again and merges what it lists now into the cache. A feed not yet subscribed
    /// is added. The address stays the feed's identity even when the fetch redirects; the
    /// document's relative links resolve against where it actually came from.
    @discardableResult
    public func refresh(_ address: URL, http: HTTPClient = HTTPClient()) async throws -> FeedSubscription {
        // The same user agent Add Subscription sniffed it with: a host that answered that one
        // keeps answering it.
        do {
            let (data, finalURL) = try await http.get(address, headers: ["User-Agent": HTTPClient.subscriptionUserAgent],
                                                      fresh: true, limit: Self.fetchLimit)
            if let document = try await FeedScript.read(data, origin: finalURL, http: http) { return add(address, document: document) }
            return add(address, document: try FeedParser.parse(data, baseURL: finalURL))
        } catch {
            recordFailure(address, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }

    // MARK: Read state

    public func setRead(_ read: Bool, feed: URL, item: String) { setRead(read, feed: feed, items: [item]) }

    public func setRead(_ read: Bool, feed: URL, items: [String]) {
        updateReadState(of: feed) { cache in
            let changed = Set(items)
            if read {
                let known = Set(cache.read)
                cache.read += items.filter { !known.contains($0) }
            } else {
                cache.read.removeAll(where: changed.contains)
            }
        }
    }

    public func markAllRead(in feed: URL) {
        updateReadState(of: feed) { cache in
            let read = Set(cache.read)
            for item in cache.items where !read.contains(item.id) { cache.read.append(item.id) }
        }
    }

    private func updateReadState(of feed: URL, _ change: (inout Cache) -> Void) {
        let unread: Int = fileLock.withLock {
            // Read state is in both copies; the listing copy is the small one to read, and both are written.
            var cache = listCache(feed)
            change(&cache)
            if cache.read.count > Self.maxReadKeysPerFeed {
                cache.read.removeFirst(cache.read.count - Self.maxReadKeysPerFeed)
            }
            var full = fullCache(feed)
            // The listing copy still holds the articles when the full copy doesn't (damaged, or a write
            // stopped between the two): writing the empty full copy back would clear both.
            if full.items.isEmpty { full.items = cache.items }
            full.read = cache.read
            write(full, for: feed)
            return cache.unread
        }
        lock.withLock {
            if let index = listed.firstIndex(where: { $0.address == feed }), listed[index].unread != unread {
                listed[index].unread = unread
                saveLocked()
            }
        }
        changed(articles: false)
    }

    // MARK: Merging

    /// The cache after a fetch: the feed's current items (a story still listed replaces its cached
    /// copy, so corrections land), plus cached stories the feed no longer lists, newest first and
    /// capped. Read keys live apart from the items, so none of this disturbs them.
    private static func merged(existing: [FeedDocument.Item], incoming: [FeedDocument.Item]) -> [FeedDocument.Item] {
        var seen = Set<String>()
        var items: [FeedDocument.Item] = []
        // An article listed without its text keeps the text it already has (`paragraphs(of:in:http:)`).
        let texts = Dictionary(existing.compactMap { item in item.content.map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
        for var item in incoming + existing where seen.insert(item.id).inserted {
            if item.content == nil { item.content = texts[item.id] }
            items.append(item)
        }
        return Array(newestFirst(items).prefix(maxArticlesPerFeed))
    }

    private static func newestFirst(_ items: [FeedDocument.Item]) -> [FeedDocument.Item] {
        // `sorted` is stable, so undated items and same-dated ones keep the order given.
        items.sorted { lhs, rhs in
            switch (lhs.published ?? lhs.updated, rhs.published ?? rhs.updated) {
            case let (left?, right?): left > right
            case (_?, nil): true
            default: false
            }
        }
    }

    private static func newestFirst(_ articles: [FeedArticle]) -> [FeedArticle] {
        articles.sorted { lhs, rhs in
            switch (lhs.item.published ?? lhs.item.updated, rhs.item.published ?? rhs.item.updated) {
            case let (left?, right?): left > right
            case (_?, nil): true
            default: false
            }
        }
    }

    // MARK: Files

    /// A feed's listing copy; made from the full copy when there is none yet.
    private func listCache(_ address: URL) -> Cache {
        decodedCache(file(address, in: "Lists")) ?? fullCache(address).listing
    }

    /// A feed's full copy. When it is missing or damaged the listing copy stands in for it, so the next
    /// write (a read-state change, a refresh merging) doesn't replace both copies with an empty cache
    /// and lose the articles the listing still holds; `write` keeps the damaged bytes beside themselves.
    private func fullCache(_ address: URL) -> Cache {
        decodedCache(file(address, in: "Articles")) ?? decodedCache(file(address, in: "Lists")) ?? Cache()
    }

    private func decodedCache(_ file: URL) -> Cache? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
    }

    /// Writes both copies of a feed's cache; callers hold `fileLock`. A copy this build can't decode is
    /// kept beside itself before this write replaces it (`DamagedFile`), as the feed and starred lists are.
    private func write(_ cache: Cache, for address: URL) {
        for (folder, copy) in [("Articles", cache), ("Lists", cache.listing)] {
            let target = file(address, in: folder)
            if let data = try? Data(contentsOf: target), !data.isEmpty,
               (try? JSONDecoder().decode(Cache.self, from: data)) == nil {
                DamagedFile.keep(data, of: target)
            }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(copy) { try? data.write(to: target, options: .atomic) }
        }
    }

    /// Writes the subscription list; callers hold `lock`.
    private func saveLocked() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(listed) { try? data.write(to: feedsFile, options: .atomic) }
    }

    private func changed(articles: Bool) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.changedNotification, object: nil, userInfo: ["articles": articles])
        }
    }
}

extension FeedDocument.Item {
    /// The item as lists show it: no full text, and the summary cut to what a row has room for.
    var listing: FeedDocument.Item {
        var item = self
        item.content = nil
        if let summary, summary.count > 280 { item.summary = String(summary.prefix(280)) }
        return item
    }
}

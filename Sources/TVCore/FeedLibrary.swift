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
    public var id: URL { address }

    public init(address: URL, title: String, site: URL? = nil, summary: String? = nil, image: URL? = nil,
                added: Date = Date(), updated: Date? = nil) {
        self.address = address; self.title = title; self.site = site; self.summary = summary
        self.image = image; self.added = added; self.updated = updated
    }
}

/// One cached article and whether it has been read. Its identity is the feed plus the item's own
/// key (`<guid>`, Atom `<id>`, else its link), so the same story in two feeds reads separately.
public struct FeedArticle: Hashable, Sendable, Identifiable {
    public var feed: URL
    public var item: FeedDocument.Item
    public var read: Bool
    public var id: String { feed.absoluteString + "\n" + item.id }

    public init(feed: URL, item: FeedDocument.Item, read: Bool = false) {
        self.feed = feed; self.item = item; self.read = read
    }
}

/// One feed an OPML list names: the outline's name for it and the address to fetch (`xmlUrl`).
public struct FeedOutline: Hashable, Sendable {
    public var title: String
    public var address: URL

    public init(title: String, address: URL) { self.title = title; self.address = address }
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

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if depth == 0 { isOPML = element.lowercased() == "opml" }
            depth += 1
            // Outlines nest (a folder of feeds holds outlines of its own); every outline that
            // names a feed address counts, wherever it sits.
            guard isOPML, element.lowercased() == "outline", outlines.count < 5_000 else { return }
            // Writers disagree on the attribute's case (`xmlUrl`, `xmlURL`); the name is the same.
            let fields = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) },
                                    uniquingKeysWith: { first, _ in first })
            guard let text = fields["xmlurl"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let address = URL(string: text),
                  address.scheme == "http" || address.scheme == "https", address.host != nil,
                  seen.insert(address.absoluteString).inserted else { return }
            let title = [fields["text"], fields["title"]]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? address.host() ?? text
            outlines.append(FeedOutline(title: title, address: address))
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                    qualifiedName: String?) {
            depth -= 1
        }
    }
}

/// The feeds the viewer subscribed to, their cached articles and which of them have been read
/// (#6035). A feed is added like any subscription (Add Subscription detects it, and an OPML list
/// adds every feed it names) and will feed the RSS section. Files, not UserDefaults: a feed's
/// articles run to hundreds of kilobytes, and tvOS defaults have a low ceiling.
public final class FeedLibrary: @unchecked Sendable {
    public static let shared = FeedLibrary()
    /// Posted on the main queue when subscriptions, articles or read state change.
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

    /// Where the RSS section keeps its files, as the Novels section keeps its own.
    public static var defaultRoot: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Feeds", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/Feeds", directoryHint: .isDirectory)
        #endif
    }

    /// One feed's cached articles and read keys, newest first.
    private struct Cache: Codable {
        var items: [FeedDocument.Item] = []
        /// Read item keys, oldest marked first, so the cap drops the longest-read.
        var read: [String] = []
    }

    private let lock = NSLock()
    private var listed: [FeedSubscription]
    private var caches: [URL: Cache] = [:]
    private let root: URL
    private var feedsFile: URL { root.appendingPathComponent("feeds.json") }
    private var folder: URL { root.appendingPathComponent("Articles", isDirectory: true) }
    private func file(_ address: URL) -> URL {
        folder.appendingPathComponent(PluginChecksum.sha256(Data(address.absoluteString.utf8)) + ".json")
    }

    /// `root` is the RSS section's folder; tests pass their own.
    init(root: URL = FeedLibrary.defaultRoot) {
        self.root = root
        listed = (try? JSONDecoder().decode([FeedSubscription].self,
                                             from: Data(contentsOf: root.appendingPathComponent("feeds.json")))) ?? []
        // Article caches load off the main thread, as the book source lists do; a lookup that
        // needs one before it arrives reads its file itself (`cacheLocked`).
        let saved = listed.map(\.address)
        let files = Dictionary(saved.map { ($0, root.appendingPathComponent("Articles", isDirectory: true)
            .appendingPathComponent(PluginChecksum.sha256(Data($0.absoluteString.utf8)) + ".json")) },
                               uniquingKeysWith: { first, _ in first })
        loading = Task.detached(priority: .userInitiated) { [weak self] in
            var read: [URL: Cache] = [:]
            for address in saved {
                if let file = files[address], let data = try? Data(contentsOf: file),
                   let cache = try? JSONDecoder().decode(Cache.self, from: data) {
                    read[address] = cache
                }
            }
            guard let self, !read.isEmpty else { return }
            self.lock.withLock {
                // A feed refreshed meanwhile is newer; a feed removed meanwhile stays removed.
                for (address, cache) in read where self.caches[address] == nil
                    && self.listed.contains(where: { $0.address == address }) {
                    self.caches[address] = cache
                }
            }
            self.changed()
        }
    }

    private var loading: Task<Void, Never>?
    /// Returns once the saved article caches are read.
    public func loaded() async { await loading?.value }

    public var subscriptions: [FeedSubscription] { lock.withLock { listed } }
    public var isEmpty: Bool { lock.withLock { listed.isEmpty } }
    public func subscription(_ address: URL) -> FeedSubscription? {
        lock.withLock { listed.first { $0.address == address } }
    }

    /// A feed's cached articles, newest first.
    public func articles(in feed: URL) -> [FeedArticle] {
        lock.withLock {
            let cache = cacheLocked(feed)
            let read = Set(cache.read)
            return cache.items.map { FeedArticle(feed: feed, item: $0, read: read.contains($0.id)) }
        }
    }

    /// Every feed's cached articles together, newest first; undated ones keep their feed's order
    /// after the dated ones.
    public var allArticles: [FeedArticle] {
        let feeds = subscriptions
        return Self.newestFirst(feeds.flatMap { articles(in: $0.address) })
    }

    public func unreadCount(in feed: URL) -> Int {
        lock.withLock {
            let cache = cacheLocked(feed)
            let read = Set(cache.read)
            return cache.items.count { !read.contains($0.id) }
        }
    }

    public var unreadCount: Int { subscriptions.reduce(0) { $0 + unreadCount(in: $1.address) } }

    // MARK: Adding and removing

    /// Adds (or refreshes) a feed from a document already downloaded from `address`: its articles
    /// merge into the cache by item key, so read state survives and a story the feed still lists
    /// is updated in place. Adding a feed already subscribed is how it is refreshed by hand.
    @discardableResult
    public func add(_ address: URL, document: FeedDocument) -> FeedSubscription {
        let subscription: FeedSubscription = lock.withLock {
            var cache = cacheLocked(address)
            cache.items = Self.merged(existing: cache.items, incoming: document.items)
            caches[address] = cache
            saveLocked(cache, for: address)
            let known = listed.first { $0.address == address }
            var next = known ?? FeedSubscription(address: address, title: "")
            if !document.title.isEmpty { next.title = document.title }
            if next.title.isEmpty { next.title = address.host() ?? address.absoluteString }
            if let site = document.link { next.site = site }
            if let summary = document.summary { next.summary = summary }
            if let image = document.image { next.image = image }
            next.updated = Date()
            if let index = listed.firstIndex(where: { $0.address == address }) { listed[index] = next }
            else { listed.append(next) }
            saveLocked()
            return next
        }
        changed()
        Diagnostics.shared.record(.info, "feed.add",
                                  "host=\(address.host() ?? "-") articles=\(document.items.count)")
        return subscription
    }

    /// Adds a feed an OPML list named, without fetching it: it carries the list's name and no
    /// articles until its first refresh. False when the feed is already subscribed, so importing
    /// a list again adds only what is new.
    @discardableResult
    public func add(_ address: URL, title: String) -> Bool {
        let added: Bool = lock.withLock {
            guard !listed.contains(where: { $0.address == address }) else { return false }
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            listed.append(FeedSubscription(address: address,
                                           title: name.isEmpty ? (address.host() ?? address.absoluteString) : name))
            saveLocked()
            return true
        }
        if added { changed() }
        return added
    }

    public func remove(_ address: URL) {
        lock.withLock {
            listed.removeAll { $0.address == address }
            caches[address] = nil
            saveLocked()
        }
        try? FileManager.default.removeItem(at: file(address))
        changed()
    }

    // MARK: Refreshing

    /// Fetches a feed again and merges what it lists now into the cache. A feed not yet subscribed
    /// is added. The address stays the feed's identity even when the fetch redirects; the
    /// document's relative links resolve against where it actually came from.
    @discardableResult
    public func refresh(_ address: URL, http: HTTPClient = HTTPClient()) async throws -> FeedSubscription {
        // The same user agent Add Subscription sniffed it with: a host that answered that one
        // keeps answering it.
        let (data, finalURL) = try await http.get(address, headers: ["User-Agent": HTTPClient.subscriptionUserAgent],
                                                  fresh: true, limit: Self.fetchLimit)
        return add(address, document: try FeedParser.parse(data, baseURL: finalURL))
    }

    // MARK: Read state

    public func setRead(_ read: Bool, feed: URL, item: String) {
        lock.withLock {
            var cache = cacheLocked(feed)
            if read {
                if !cache.read.contains(item) { cache.read.append(item) }
                if cache.read.count > Self.maxReadKeysPerFeed {
                    cache.read.removeFirst(cache.read.count - Self.maxReadKeysPerFeed)
                }
            } else {
                cache.read.removeAll { $0 == item }
            }
            caches[feed] = cache
            saveLocked(cache, for: feed)
        }
        changed()
    }

    public func markAllRead(in feed: URL) {
        lock.withLock {
            var cache = cacheLocked(feed)
            for item in cache.items where !cache.read.contains(item.id) { cache.read.append(item.id) }
            if cache.read.count > Self.maxReadKeysPerFeed {
                cache.read.removeFirst(cache.read.count - Self.maxReadKeysPerFeed)
            }
            caches[feed] = cache
            saveLocked(cache, for: feed)
        }
        changed()
    }

    // MARK: Merging

    /// The cache after a fetch: the feed's current items (a story still listed replaces its cached
    /// copy, so corrections land), plus cached stories the feed no longer lists, newest first and
    /// capped. Read keys live apart from the items, so none of this disturbs them.
    private static func merged(existing: [FeedDocument.Item], incoming: [FeedDocument.Item]) -> [FeedDocument.Item] {
        var seen = Set<String>()
        var items: [FeedDocument.Item] = []
        for item in incoming + existing where seen.insert(item.id).inserted { items.append(item) }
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

    /// A feed's cache, read from its file when the background load hasn't reached it; callers hold `lock`.
    private func cacheLocked(_ address: URL) -> Cache {
        if let cache = caches[address] { return cache }
        let cache = (try? Data(contentsOf: file(address)))
            .flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
        caches[address] = cache
        return cache
    }

    /// Writes the subscription list; callers hold `lock`.
    private func saveLocked() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(listed) { try? data.write(to: feedsFile, options: .atomic) }
    }

    private func saveLocked(_ cache: Cache, for address: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: file(address), options: .atomic) }
    }

    private func changed() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changedNotification, object: nil) }
    }
}

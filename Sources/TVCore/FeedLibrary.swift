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
    /// The OPML package this feed came from, when it was imported as part of one; nil for a feed
    /// added on its own. The package keeps a master switch over its members.
    public var package: URL?
    /// False while the package's master switch is off; nil when there is no package or it is on.
    public var packageEnabled: Bool?
    public var id: URL { address }
    /// This feed's own switch, ignoring its package's.
    public var isOn: Bool { enabled ?? true }
    /// Whether the feed is live: its own switch and its package's both on.
    public var isEnabled: Bool { isOn && (packageEnabled ?? true) }
    public var isFailed: Bool { lastFailedAt != nil }
    /// Never fetched yet: an OPML import past the refresh limits, so no failure was ever recorded for it.
    public var isUnfetched: Bool { updated == nil }
    /// What the Couldn't refresh filter gathers: feeds whose last refresh failed and feeds never
    /// fetched at all, which otherwise have no mark and cannot be found among many.
    public var needsAttention: Bool { isFailed || isUnfetched }

    public init(address: URL, title: String, site: URL? = nil, summary: String? = nil, image: URL? = nil,
                added: Date = Date(), updated: Date? = nil, unread: Int? = nil,
                enabled: Bool? = nil, lastError: String? = nil, lastFailedAt: Date? = nil, folder: String? = nil,
                package: URL? = nil, packageEnabled: Bool? = nil) {
        self.address = address; self.title = title; self.site = site; self.summary = summary
        self.image = image; self.added = added; self.updated = updated; self.unread = unread
        self.enabled = enabled; self.lastError = lastError; self.lastFailedAt = lastFailedAt; self.folder = folder
        self.package = package; self.packageEnabled = packageEnabled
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

/// One OPML package the viewer subscribed to as a whole: the list's own address and name, its
/// master switch, the feeds it currently brings, and the ones the viewer removed by hand, which
/// a package refresh must not bring back. The package itself is a subscription entry, so its
/// switch and removal live with the other subscriptions; this record is what that switch acts on.
public struct FeedPackage: Codable, Hashable, Sendable, Identifiable {
    public var address: URL
    public var title: String
    public var enabled: Bool
    public var members: [URL]
    public var removed: [URL]
    public var id: URL { address }

    public init(address: URL, title: String, enabled: Bool = true, members: [URL] = [], removed: [URL] = []) {
        self.address = address; self.title = title; self.enabled = enabled
        self.members = members; self.removed = removed
    }
}

/// The OPML packages, kept beside the feeds they bring (`packages.json` in the feeds folder).
/// Article feeds and podcast shows both name their package; this is the one record of what each
/// package brings, so a refresh can add, drop and keep members without either library guessing.
public final class FeedPackageLibrary: @unchecked Sendable {
    public static let shared = FeedPackageLibrary(root: FeedLibrary.defaultRoot)

    /// What one package refresh does: the article and podcast outlines to add or update, and the
    /// members the list no longer names, to remove from whichever library holds them.
    public struct Sync: Sendable {
        public var package: FeedPackage
        public var articles: [FeedOutline]
        public var podcasts: [FeedOutline]
        public var dropped: [URL]
    }

    private let lock = NSLock()
    private var listed: [FeedPackage]
    private let root: URL
    private var file: URL { root.appendingPathComponent("packages.json") }

    public init(root: URL) {
        self.root = root
        listed = (try? JSONDecoder().decode([FeedPackage].self,
                                             from: Data(contentsOf: root.appendingPathComponent("packages.json")))) ?? []
    }

    public var packages: [FeedPackage] { lock.withLock { listed } }
    public func package(_ address: URL) -> FeedPackage? { lock.withLock { listed.first { $0.address == address } } }
    public func isPackage(_ address: URL) -> Bool { package(address) != nil }

    /// Records the list at `address` as it reads now: members the viewer removed by hand stay
    /// out, members the list dropped are reported for removal, and the master switch keeps the
    /// state it had. Syncing the same list twice changes nothing the second time.
    public func sync(address: URL, title: String, outlines: [FeedOutline]) -> Sync {
        lock.withLock {
            var package = listed.first { $0.address == address }
                ?? FeedPackage(address: address, title: title)
            if !title.isEmpty { package.title = title }
            let removed = Set(package.removed)
            let live = outlines.filter { !removed.contains($0.address) }
            let members = live.map(\.address)
            let dropped = package.members.filter { !members.contains($0) }
            package.members = members
            if let index = listed.firstIndex(where: { $0.address == address }) { listed[index] = package }
            else { listed.append(package) }
            saveLocked()
            return Sync(package: package,
                        articles: live.filter { $0.kind == .article },
                        podcasts: live.filter { $0.kind == .podcast },
                        dropped: dropped)
        }
    }

    /// The master switch: off, the package's members stop refreshing and leave the aggregates,
    /// but nothing is removed. Returns the package as it now stands, nil when there is none.
    @discardableResult
    public func setEnabled(_ address: URL, _ enabled: Bool) -> FeedPackage? {
        lock.withLock {
            guard let index = listed.firstIndex(where: { $0.address == address }) else { return nil }
            listed[index].enabled = enabled
            saveLocked()
            return listed[index]
        }
    }

    /// A member removed by hand: the package stops bringing it, however often it refreshes.
    public func noteRemoved(_ member: URL) {
        lock.withLock {
            var changed = false
            for index in listed.indices where listed[index].members.contains(member) {
                listed[index].members.removeAll { $0 == member }
                if !listed[index].removed.contains(member) { listed[index].removed.append(member) }
                changed = true
            }
            if changed { saveLocked() }
        }
    }

    /// Forgets a package and returns its members, for the caller to remove from their libraries.
    @discardableResult
    public func removePackage(_ address: URL) -> [URL] {
        lock.withLock {
            let members = listed.first { $0.address == address }?.members ?? []
            listed.removeAll { $0.address == address }
            saveLocked()
            return members
        }
    }

    private func saveLocked() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(listed) { try? data.write(to: file, options: .atomic) }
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
    public static let shared = FeedLibrary(packages: .shared)
    /// The OPML packages these feeds may belong to.
    public let packages: FeedPackageLibrary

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
    private let root: URL
    private var feedsFile: URL { root.appendingPathComponent("feeds.json") }
    private func file(_ address: URL, in folder: String) -> URL {
        root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(PluginChecksum.sha256(Data(address.absoluteString.utf8)) + ".json")
    }

    /// `root` is the RSS section's folder; tests pass their own.
    init(root: URL = FeedLibrary.defaultRoot, packages: FeedPackageLibrary? = nil) {
        self.root = root
        self.packages = packages ?? FeedPackageLibrary(root: root)
        listed = (try? JSONDecoder().decode([FeedSubscription].self,
                                             from: Data(contentsOf: root.appendingPathComponent("feeds.json")))) ?? []
        // A list saved before it kept unread counts: count them once, off the main thread, a feed at a time.
        let uncounted = listed.filter { $0.unread == nil }.map(\.address)
        if !uncounted.isEmpty {
            Task.detached(priority: .utility) { [weak self] in self?.count(uncounted) }
        }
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
    public func newestArticles(limit: Int, among: Set<URL>? = nil) -> [FeedArticle] {
        var kept: [FeedArticle] = []
        for feed in subscriptions where feed.updated != nil && (among?.contains(feed.address) ?? true) {
            kept = Array(Self.newestFirst(kept + articles(in: feed.address)).prefix(limit))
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
            .items.first { $0.id == id }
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
    public func add(_ outlines: [FeedOutline], package: URL? = nil, packageEnabled: Bool = true) -> Int {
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
                    if let package, listed[index].package != package || listed[index].packageEnabled != packageEnabled {
                        listed[index].package = package
                        listed[index].packageEnabled = packageEnabled
                        recategorised = true
                    }
                    continue
                }
                let name = outline.title.trimmingCharacters(in: .whitespacesAndNewlines)
                listed.append(FeedSubscription(address: outline.address,
                                               title: name.isEmpty ? (outline.address.host() ?? outline.address.absoluteString) : name,
                                               unread: 0, folder: outline.folder,
                                               package: package, packageEnabled: package == nil ? nil : packageEnabled))
                added += 1
            }
            if added > 0 || recategorised { saveLocked() }
            return (added, recategorised)
        }
        if added > 0 || recategorised { changed(articles: false) }
        return added
    }

    /// Removes a feed and its cache. A package member removed by hand is noted on its package,
    /// so a package refresh does not bring it back; `tombstone: false` is the package itself
    /// dropping or losing the member, which needs no such note.
    public func remove(_ address: URL, tombstone: Bool = true) {
        if tombstone { packages.noteRemoved(address) }
        lock.withLock {
            listed.removeAll { $0.address == address }
            saveLocked()
        }
        fileLock.withLock {
            try? FileManager.default.removeItem(at: file(address, in: "Articles"))
            try? FileManager.default.removeItem(at: file(address, in: "Lists"))
        }
        changed(articles: true)
    }

    /// A package's master switch, mirrored onto its members so every list that reads a feed's
    /// own state sees the package's too. Their own switches are untouched.
    public func setPackageEnabled(_ package: URL, _ enabled: Bool) {
        lock.withLock {
            for index in listed.indices where listed[index].package == package {
                listed[index].packageEnabled = enabled
            }
            saveLocked()
        }
        changed(articles: false)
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
            return add(address, document: try FeedParser.parse(data, baseURL: finalURL))
        } catch {
            recordFailure(address, message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            throw error
        }
    }

    // MARK: Read state

    public func setRead(_ read: Bool, feed: URL, item: String) {
        updateReadState(of: feed) { cache in
            if read {
                if !cache.read.contains(item) { cache.read.append(item) }
            } else {
                cache.read.removeAll { $0 == item }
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

    /// A feed's listing copy; made from the full copy when there is none yet.
    private func listCache(_ address: URL) -> Cache {
        if let data = try? Data(contentsOf: file(address, in: "Lists")),
           let cache = try? JSONDecoder().decode(Cache.self, from: data) { return cache }
        return fullCache(address).listing
    }

    private func fullCache(_ address: URL) -> Cache {
        (try? Data(contentsOf: file(address, in: "Articles")))
            .flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
    }

    /// Writes both copies of a feed's cache; callers hold `fileLock`.
    private func write(_ cache: Cache, for address: URL) {
        for (folder, copy) in [("Articles", cache), ("Lists", cache.listing)] {
            let target = file(address, in: folder)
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

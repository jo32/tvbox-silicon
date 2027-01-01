import SwiftUI
import TVCore

/// The RSS section's state (#6035): the subscribed feeds with their unread counts, and the article list on
/// screen. The section shows only while a feed is subscribed (`Store.hiddenSections`), as Manga and Novels
/// show only with a source list.
///
/// Memory stays small however many feeds are subscribed: the feeds list is light, the article list holds
/// listing copies (no full text) of what the section shows and is let go when the section closes, and the
/// reader reads one article's text when it opens. Reading and sorting happen off the main thread.
@MainActor @Observable final class FeedStore {
    static let shared = FeedStore()

    /// The most articles the All Feeds list shows: the newest across every feed. A feed's own list shows all it keeps.
    static let listLimit = 300
    /// The most feeds opening the section fetches, the longest-waiting first. An OPML directory can subscribe
    /// thousands; the rest keep their saved articles until a later visit, Refresh, or their chip is chosen.
    static let autoRefreshLimit = 20
    /// The most feeds one Refresh fetches, the longest-waiting first; refreshing again fetches the next ones.
    static let refreshLimit = 60

    private(set) var feeds: [FeedSubscription] = FeedLibrary.shared.subscriptions
    /// The list on screen, newest first: listing copies (no full text) of the chosen feed's articles, or of the
    /// newest `listLimit` across all of them. Empty until the section first shows.
    private(set) var articles: [FeedArticle] = []
    /// The most articles the All Feeds list on screen holds: `listLimit`, and as many again each time it is scrolled
    /// to its end.
    private(set) var limit = FeedStore.listLimit
    /// Read state changed since a list was read, by article id, for every list that shows the article.
    private var readChanges: [String: Bool] = [:]
    /// The starred articles' ids (#6881), for the stars in every list. `FeedLibrary` keeps the articles themselves.
    private var starredIDs = FeedLibrary.shared.starredIDs
    /// The starred articles, starred last first; empty until Starred Only first shows them.
    private(set) var starred: [FeedArticle] = []
    /// Only the unread articles are listed (#6881); remembered across visits.
    var unreadOnly: Bool {
        didSet {
            guard unreadOnly != oldValue else { return }
            UserDefaults.standard.set(unreadOnly, forKey: "feed.unreadOnly")
            if showing { Task { await loadArticles() } }
        }
    }
    /// Read since the list was, so they stay in it under Unread Only: a row going away as its article opens would lose
    /// the viewer's place.
    private var justRead: Set<String> = []
    /// The list is being read.
    private(set) var loading = false
    /// Feeds being fetched now, so their rows can say so and a second fetch of one is dropped.
    private(set) var refreshing: Set<URL> = []
    /// Why the last refresh left a feed on its saved articles; shown until the next one succeeds.
    private(set) var failure: String?

    /// The reader's text size, as the novel reader keeps its own.
    var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "feed.fontSize") } }
    #if os(tvOS)
    static let fontRange: ClosedRange<Double> = 24...48
    private static let defaultFont = 32.0
    #else
    static let fontRange: ClosedRange<Double> = 14...28
    private static let defaultFont = 18.0
    #endif

    /// Unread across the feeds that are on: an off feed's articles are out of All Feeds, so its count is too.
    var unreadCount: Int { feeds.filter(\.isEnabled).reduce(0) { $0 + ($1.unread ?? 0) } }
    func unreadCount(in feed: URL) -> Int { feeds.first { $0.address == feed }?.unread ?? 0 }
    func title(of feed: URL) -> String { titles[feed] ?? feed.host() ?? feed.absoluteString }

    @ObservationIgnored private var titles: [URL: String] = [:]
    /// Which list `articles` holds (nil: the feeds in `shownAmong`), while `showing`.
    @ObservationIgnored private var shownFeed: URL?
    /// The feeds the All Feeds list is narrowed to by the filter; nil is every feed.
    @ObservationIgnored private var shownAmong: Set<URL>?
    /// The All Feeds list leaves off feeds out; the Off and Couldn't refresh filters name their feeds
    /// in `shownAmong` and show them as they are.
    @ObservationIgnored private var shownExcludesOff = true
    @ObservationIgnored private var showing = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var articlesChanged = false

    private init() {
        let size = UserDefaults.standard.double(forKey: "feed.fontSize")
        fontSize = Self.fontRange.contains(size) ? size : Self.defaultFont
        unreadOnly = UserDefaults.standard.bool(forKey: "feed.unreadOnly")
        titles = Self.titles(of: feeds)
        NotificationCenter.default.addObserver(forName: FeedLibrary.changedNotification, object: nil, queue: .main) { note in
            let articles = note.userInfo?["articles"] as? Bool ?? true
            MainActor.assumeIsolated { FeedStore.shared.scheduleReload(articles: articles) }
        }
    }

    private static func titles(of feeds: [FeedSubscription]) -> [URL: String] {
        Dictionary(feeds.map { ($0.address, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: The list

    /// Shows `feed`'s articles, or the newest across the feeds in `among` when nil (every feed when
    /// `among` is nil too, leaving the off ones out while `excludingOff`). The list already showing is
    /// kept (coming back from an article); changes reach it through `scheduleReload`.
    func show(_ feed: URL?, among: Set<URL>? = nil, excludingOff: Bool = true) async {
        if showing, feed == shownFeed, among == shownAmong, excludingOff == shownExcludesOff, !articles.isEmpty { return }
        shownFeed = feed
        shownAmong = among
        shownExcludesOff = excludingOff
        limit = Self.listLimit
        showing = true
        await loadArticles()
    }

    private func loadArticles() async {
        let feed = shownFeed, among = shownAmong, excludingOff = shownExcludesOff, limit = limit, unreadOnly = unreadOnly
        loading = true
        let loaded = await Task.detached(priority: .userInitiated) {
            if let feed { return FeedArticleFilter.shown(FeedLibrary.shared.articles(in: feed), unreadOnly: unreadOnly, isRead: \.read) }
            // Read the on/off state as it is now, not as it was when the filter was picked: a feed
            // turned off since leaves All Feeds at the next reload.
            var addresses = among ?? Set(FeedLibrary.shared.subscriptions.map(\.address))
            if excludingOff {
                addresses.formIntersection(FeedLibrary.shared.subscriptions.filter(\.isEnabled).map(\.address))
            }
            return FeedLibrary.shared.newestArticles(limit: limit, among: addresses, unreadOnly: unreadOnly)
        }.value
        // Another feed or filter was chosen meanwhile: that one decides.
        guard feed == shownFeed, among == shownAmong, excludingOff == shownExcludesOff, unreadOnly == self.unreadOnly else { return }
        articles = loaded
        justRead = []
        loading = false
    }

    /// Whether All Feeds has more saved articles than it shows.
    var canShowMore: Bool { shownFeed == nil && articles.count >= limit }
    func showMore() async {
        guard canShowMore, !loading else { return }
        limit += Self.listLimit
        await loadArticles()
    }

    /// A refresh of many feeds posts a change per feed; changes landing together reload once. Read state
    /// changes are already in the list (`setRead`), so they only refresh the counts.
    private func scheduleReload(articles changed: Bool) {
        articlesChanged = articlesChanged || changed
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            feeds = FeedLibrary.shared.subscriptions
            titles = Self.titles(of: feeds)
            let reread = articlesChanged
            articlesChanged = false
            starredIDs = FeedLibrary.shared.starredIDs
            if reread, !starred.isEmpty { await loadStarred() }
            if reread, showing { await loadArticles() }
        }
    }

    // MARK: Refreshing

    /// Entering the section fetches what is due (never fetched, or fetched over half an hour ago), at most
    /// `autoRefreshLimit` feeds, the longest-waiting first.
    func refreshStale() async {
        let due = feeds.filter { $0.isEnabled }.filter { feed in
            guard let updated = feed.updated else { return true }
            return Date().timeIntervalSince(updated) > 30 * 60
        }
        await refresh(Array(Self.longestWaiting(due).prefix(Self.autoRefreshLimit)))
    }

    /// Refresh: up to `refreshLimit` of `targets` (every feed when nil), the longest-waiting first, so a
    /// large directory refreshes in turns. Off feeds are never refreshed, filter or not. One that fails
    /// keeps its saved articles and is counted in `failure`.
    func refreshAll(in targets: [FeedSubscription]? = nil) async {
        await refresh(Array(Self.longestWaiting((targets ?? feeds).filter(\.isEnabled)).prefix(Self.refreshLimit)))
    }

    private static func longestWaiting(_ feeds: [FeedSubscription]) -> [FeedSubscription] {
        feeds.sorted { ($0.updated ?? .distantPast) < ($1.updated ?? .distantPast) }
    }

    /// Fetches one feed again, as its menu asks, or as choosing a feed never fetched does.
    func refresh(_ feed: FeedSubscription) async {
        guard !refreshing.contains(feed.address) else { return }
        refreshing.insert(feed.address)
        defer { refreshing.remove(feed.address) }
        do {
            _ = try await FeedLibrary.shared.refresh(feed.address)
            failure = nil
        } catch {
            failure = L10n.text("“%@” could not be refreshed; its saved articles stay.", feed.title)
        }
    }

    /// A few at a time, so a long list does not bury the network (and the hosts).
    private func refresh(_ due: [FeedSubscription]) async {
        let due = due.filter { !refreshing.contains($0.address) }
        guard !due.isEmpty else { return }
        refreshing.formUnion(due.map(\.address))
        defer { refreshing.subtract(due.map(\.address)) }
        let addresses = due.map(\.address)
        let failed = await Task.detached(priority: .userInitiated) {
            var failed = 0
            await withTaskGroup(of: Bool.self) { group in
                var next = 0
                while next < min(6, addresses.count) {
                    let address = addresses[next]; next += 1
                    group.addTask { (try? await FeedLibrary.shared.refresh(address)) != nil }
                }
                for await fetched in group {
                    if !fetched { failed += 1 }
                    if next < addresses.count {
                        let address = addresses[next]; next += 1
                        group.addTask { (try? await FeedLibrary.shared.refresh(address)) != nil }
                    }
                }
            }
            return failed
        }.value
        failure = failed > 0
            ? L10n.text("%lld feeds could not be refreshed; their saved articles stay.", failed)
            : nil
    }

    // MARK: Read state and removing

    func isRead(_ article: FeedArticle) -> Bool { readChanges[article.id] ?? article.read }

    /// Whether a list shows it: every article, or under Unread Only the unread and the just read.
    func lists(_ article: FeedArticle) -> Bool { !unreadOnly || !isRead(article) || justRead.contains(article.id) }

    func isStarred(_ article: FeedArticle) -> Bool { starredIDs.contains(article.id) }
    func setStarred(_ on: Bool, article: FeedArticle) {
        starred.removeAll { $0.id == article.id }
        if on { starredIDs.insert(article.id); starred.insert(article, at: 0) } else { starredIDs.remove(article.id) }
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.setStarred(on, article) }
    }
    func loadStarred() async {
        starred = await Task.detached(priority: .userInitiated) { FeedLibrary.shared.starredArticles() }.value
    }

    func setRead(_ read: Bool, article: FeedArticle) {
        readChanges[article.id] = read
        if read { justRead.insert(article.id) }
        if let index = articles.firstIndex(where: { $0.id == article.id }) { articles[index].read = read }
        let feed = article.feed, item = article.item.id
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.setRead(read, feed: feed, item: item) }
    }

    /// Every article read: one feed's, or the feeds in `among` when `feed` is nil (the ones that are
    /// on when `among` is nil too, as All Feeds shows them). `listed` are a script's articles on screen that aren't saved.
    func markAllRead(in feed: URL?, among: Set<URL>? = nil, listed: [FeedArticle] = []) {
        let scoped = among ?? Set(feeds.filter(\.isEnabled).map(\.address))
        justRead = []
        for index in articles.indices where feed.map({ articles[index].feed == $0 }) ?? scoped.contains(articles[index].feed) {
            articles[index].read = true
            readChanges[articles[index].id] = nil
        }
        for article in listed { readChanges[article.id] = true }
        let unsaved = Dictionary(grouping: listed, by: \.feed).mapValues { $0.map(\.item.id) }
        let targets = feeds.map(\.address).filter { address in
            if let feed { return address == feed }
            return scoped.contains(address)
        }
        Task.detached(priority: .userInitiated) {
            for address in targets { FeedLibrary.shared.markAllRead(in: address) }
            for (address, items) in unsaved { FeedLibrary.shared.setRead(true, feed: address, items: items) }
        }
    }

    func setEnabled(_ feed: FeedSubscription, _ enabled: Bool) {
        if let index = feeds.firstIndex(where: { $0.address == feed.address }) { feeds[index].enabled = enabled }
        let address = feed.address
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.setEnabled(address, enabled) }
    }

    /// Moves a feed one place among its folder's feeds (#11200), as the picker's menu offers.
    func move(_ feed: FeedSubscription, by step: Int) {
        let peers = feeds.indices.filter { feeds[$0].folder == feed.folder }
        if let index = feeds.firstIndex(where: { $0.address == feed.address }),
           let place = peers.firstIndex(of: index), peers.indices.contains(place + step) {
            feeds.swapAt(index, peers[place + step])
        }
        let address = feed.address
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.move(address, by: step) }
    }

    func remove(_ feed: FeedSubscription) {
        articles.removeAll { $0.feed == feed.address }
        feeds.removeAll { $0.address == feed.address }
        let address = feed.address
        Task.detached(priority: .userInitiated) {
            FeedLibrary.shared.remove(address)
            // A feed script picked from Files: the app's copy goes with its feed.
            ImportedFiles.remove(address.absoluteString)
        }
    }

    /// Several feeds at once — every feed, or one OPML folder's: an OPML link can import
    /// thousands, and removing them one by one was the only way out (#8364). The library
    /// removes the set with one save and one change notice.
    func remove(_ feeds: [FeedSubscription]) {
        let addresses = Set(feeds.map(\.address))
        guard !addresses.isEmpty else { return }
        articles.removeAll { addresses.contains($0.feed) }
        self.feeds.removeAll { addresses.contains($0.address) }
        Task.detached(priority: .userInitiated) {
            FeedLibrary.shared.remove(addresses)
            for address in addresses { ImportedFiles.remove(address.absoluteString) }
        }
    }
}

/// A search on the RSS page: the saved articles that match, then what the feeds' scripts find, page by page.
@MainActor @Observable final class FeedSearch {
    /// The words searched for; empty while nothing is.
    private(set) var words = ""
    private(set) var saved: [FeedArticle] = []
    private(set) var reading = false
    let browser = FeedBrowser()
    @ObservationIgnored private var task: Task<Void, Never>?

    var busy: Bool { reading || browser.busy }
    var articles: [FeedArticle] { saved + browser.articles.filter { !savedIDs.contains($0.id) } }
    private var savedIDs: Set<String> { Set(saved.map(\.id)) }

    /// Searches `feeds` for `text`: at once, or when typing pauses.
    func run(_ text: String, in feeds: [FeedSubscription], immediately: Bool) {
        let next = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard immediately || next != words else { return }
        task?.cancel()
        guard !next.isEmpty else {
            words = ""; saved = []; reading = false
            browser.reset(to: nil)
            return
        }
        task = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            words = next; saved = []; reading = true
            browser.reset(to: nil)
            let addresses = Set(feeds.map(\.address)), limit = FeedStore.listLimit
            async let scripts: Void = browser.load(.search(next), in: feeds)
            let found = await Task.detached(priority: .userInitiated) {
                FeedLibrary.shared.search(next, among: addresses, limit: limit)
            }.value
            if !Task.isCancelled { saved = found; reading = false }
            await scripts
        }
    }

    func more() async { await browser.loadMore(excluding: savedIDs) }
}

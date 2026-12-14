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

    var unreadCount: Int { feeds.reduce(0) { $0 + ($1.unread ?? 0) } }
    func unreadCount(in feed: URL) -> Int { feeds.first { $0.address == feed }?.unread ?? 0 }
    func title(of feed: URL) -> String { titles[feed] ?? feed.host() ?? feed.absoluteString }

    @ObservationIgnored private var titles: [URL: String] = [:]
    /// Which list `articles` holds (nil: every feed's), while `showing`.
    @ObservationIgnored private var shownFeed: URL?
    @ObservationIgnored private var showing = false
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var articlesChanged = false

    private init() {
        let size = UserDefaults.standard.double(forKey: "feed.fontSize")
        fontSize = Self.fontRange.contains(size) ? size : Self.defaultFont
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

    /// Shows `feed`'s articles, or the newest across every feed when nil. The list already showing is kept
    /// (coming back from an article); changes reach it through `scheduleReload`.
    func show(_ feed: URL?) async {
        if showing, feed == shownFeed, !articles.isEmpty { return }
        shownFeed = feed
        showing = true
        await loadArticles()
    }

    private func loadArticles() async {
        let feed = shownFeed, limit = Self.listLimit
        loading = true
        let loaded = await Task.detached(priority: .userInitiated) {
            feed.map { FeedLibrary.shared.articles(in: $0) } ?? FeedLibrary.shared.newestArticles(limit: limit)
        }.value
        // Another feed was chosen meanwhile: that one decides.
        guard feed == shownFeed else { return }
        articles = loaded
        loading = false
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

    /// Refresh: up to `refreshLimit` feeds, the longest-waiting first, so a large directory refreshes in turns.
    /// One that fails keeps its saved articles and is counted in `failure`.
    func refreshAll() async { await refresh(Array(Self.longestWaiting(feeds.filter(\.isEnabled)).prefix(Self.refreshLimit))) }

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

    func setRead(_ read: Bool, article: FeedArticle) {
        if let index = articles.firstIndex(where: { $0.id == article.id }) { articles[index].read = read }
        let feed = article.feed, item = article.item.id
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.setRead(read, feed: feed, item: item) }
    }

    /// Every article read: one feed's, or all of them when `feed` is nil.
    func markAllRead(in feed: URL?) {
        for index in articles.indices where feed == nil || articles[index].feed == feed { articles[index].read = true }
        let targets = feeds.map(\.address).filter { feed == nil || $0 == feed }
        Task.detached(priority: .userInitiated) {
            for address in targets { FeedLibrary.shared.markAllRead(in: address) }
        }
    }

    func setEnabled(_ feed: FeedSubscription, _ enabled: Bool) {
        if let index = feeds.firstIndex(where: { $0.address == feed.address }) { feeds[index].enabled = enabled }
        let address = feed.address
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.setEnabled(address, enabled) }
    }

    func remove(_ feed: FeedSubscription) {
        articles.removeAll { $0.feed == feed.address }
        feeds.removeAll { $0.address == feed.address }
        let address = feed.address
        Task.detached(priority: .userInitiated) { FeedLibrary.shared.remove(address) }
    }
}

import SwiftUI
import TVCore

/// The RSS section's state (#6035): the subscribed feeds and their cached articles, newest first
/// across every feed, as `FeedLibrary` keeps them. The section shows only while a feed is
/// subscribed (`Store.hiddenSections`), as Manga and Novels show only with a source list.
@MainActor @Observable final class FeedStore {
    static let shared = FeedStore()

    private(set) var feeds: [FeedSubscription] = FeedLibrary.shared.subscriptions
    /// Every feed's articles together, newest first; a feed's own are `articles(in:)`.
    private(set) var articles: [FeedArticle] = []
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

    var unreadCount: Int { articles.count { !$0.read } }
    func unreadCount(in feed: URL) -> Int { articles.count { $0.feed == feed && !$0.read } }
    func articles(in feed: URL?) -> [FeedArticle] {
        guard let feed else { return articles }
        return articles.filter { $0.feed == feed }
    }
    func title(of feed: URL) -> String {
        feeds.first { $0.address == feed }?.title ?? feed.host() ?? feed.absoluteString
    }

    private init() {
        let size = UserDefaults.standard.double(forKey: "feed.fontSize")
        fontSize = Self.fontRange.contains(size) ? size : Self.defaultFont
        NotificationCenter.default.addObserver(forName: FeedLibrary.changedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { FeedStore.shared.scheduleReload() }
        }
        // The saved article caches load off the main thread; `articles` fills once they are in,
        // so creating this store (the tab bar asks whether RSS is hidden) reads no article files.
        Task { await FeedLibrary.shared.loaded(); reload() }
    }

    /// A refresh of many feeds posts a change per feed; reading every cache back for each one
    /// would stall the list, so changes landing together reload once. Direct actions (marking
    /// read, removing) reload at once through `reload()`.
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            reload()
        }
    }

    private func reload() {
        feeds = FeedLibrary.shared.subscriptions
        articles = FeedLibrary.shared.allArticles
    }

    // MARK: Refreshing

    /// Entering the section: fetch the feeds never fetched (an OPML import's) and those last
    /// fetched over half an hour ago. The rest keep their saved articles until asked.
    func refreshStale() async {
        await refresh(feeds.filter { feed in
            guard let updated = feed.updated else { return true }
            return Date().timeIntervalSince(updated) > 30 * 60
        })
    }

    /// Fetches every feed again; one that fails keeps its saved articles and is counted in `failure`.
    func refreshAll() async { await refresh(feeds) }

    /// Fetches one feed again, as its menu asks.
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
        reload()
    }

    /// A few at a time: an OPML directory can subscribe hundreds of feeds, and fetching them all
    /// at once would bury the network (and the hosts) for a list nobody reads top to bottom.
    private func refresh(_ due: [FeedSubscription]) async {
        let due = due.filter { !refreshing.contains($0.address) }
        guard !due.isEmpty else { return }
        refreshing.formUnion(due.map(\.address))
        defer { refreshing.subtract(due.map(\.address)) }
        var failed = 0
        await withTaskGroup(of: Bool.self) { group in
            var next = 0
            while next < min(6, due.count) {
                let feed = due[next]; next += 1
                group.addTask { (try? await FeedLibrary.shared.refresh(feed.address)) != nil }
            }
            for await fetched in group {
                if !fetched { failed += 1 }
                if next < due.count {
                    let feed = due[next]; next += 1
                    group.addTask { (try? await FeedLibrary.shared.refresh(feed.address)) != nil }
                }
            }
        }
        failure = failed > 0
            ? L10n.text("%lld feeds could not be refreshed; their saved articles stay.", failed)
            : nil
        reload()
    }

    // MARK: Read state and removing

    func setRead(_ read: Bool, article: FeedArticle) {
        FeedLibrary.shared.setRead(read, feed: article.feed, item: article.item.id)
        reload()
    }

    /// Every article read: one feed's, or all of them when `feed` is nil.
    func markAllRead(in feed: URL?) {
        for subscription in feeds where feed == nil || subscription.address == feed {
            FeedLibrary.shared.markAllRead(in: subscription.address)
        }
        reload()
    }

    func remove(_ feed: FeedSubscription) {
        FeedLibrary.shared.remove(feed.address)
        reload()
    }
}

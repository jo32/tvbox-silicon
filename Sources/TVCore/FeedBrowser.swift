import Foundation
import Observation

/// The articles a feed script gives beyond the ones the app saved: older pages of its feed, its categories, and its
/// search, asked of the script page by page as the list scrolls. A site can have millions of articles, so there is no
/// end but the script's own, and nothing here is saved: lists hold titles and short summaries, and `FeedLibrary` keeps
/// only the texts of the articles listed last.
@MainActor @Observable public final class FeedBrowser {
    public enum Request: Hashable, Sendable {
        /// The feed itself: its saved articles are page 1, and older pages follow them.
        case latest
        /// `filters`: the category's filter choices, key to value (see `CategoryFilter`).
        case category(String, filters: [String: String])
        case search(String)
    }

    public private(set) var request = Request.latest
    /// What the pages so far gave, in the script's order: listing copies, without the full text.
    public private(set) var articles: [FeedArticle] = []
    /// The first page is being fetched.
    public private(set) var busy = false
    /// The first page answered, or failed.
    public private(set) var loaded = false
    public private(set) var error: String?
    public private(set) var loadingMore = false
    public private(set) var moreError: String?
    public var hasMore: Bool { lanes.contains(where: \.hasMore) }

    /// One script's place in its list. A search over every feed asks several.
    private struct Lane {
        let feed: FeedSubscription
        var page: Int
        var pages: Int
        var seen: Set<String> = []
        var hasMore: Bool { page < pages }
    }
    typealias Fetch = @Sendable (Request, FeedSubscription, Int) async throws -> FeedScript.Page?

    /// The most scripts one search asks.
    static let searchLimit = 8
    /// The most pages one scroll to the end asks a script for while they bring nothing new.
    private static let pagesPerScroll = 25

    @ObservationIgnored private let library: FeedLibrary
    @ObservationIgnored private let fetch: Fetch
    private var lanes: [Lane] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pending: Task<[Answer], Never>?

    public convenience init() {
        self.init(library: .shared) { try await FeedScript.page($0, of: $1, page: $2, http: HTTPClient()) }
    }

    init(library: FeedLibrary, fetch: @escaping Fetch) {
        self.library = library; self.fetch = fetch
    }

    /// Back to `feed`'s own list, before its second page; nil when the list shown is no script's.
    public func reset(to feed: FeedSubscription?) {
        begin(.latest)
        guard let feed, feed.isScript == true else { return }
        lanes = [Lane(feed: feed, page: 1, pages: feed.pages ?? 1)]
    }

    /// Shows a category's or a search's first page. Only scripts among `feeds` are asked.
    public func load(_ request: Request, in feeds: [FeedSubscription]) async {
        if request == .latest { return reset(to: feeds.first) }
        begin(request)
        lanes = feeds.filter { $0.isScript == true }.prefix(Self.searchLimit).map { Lane(feed: $0, page: 0, pages: 1) }
        guard !lanes.isEmpty else { loaded = true; return }
        let current = generation
        busy = true
        let failure = await advance(excluding: [])
        guard generation == current else { return }
        error = failure
        busy = false
        loaded = true
    }

    /// Appends the next page. `shown` are the ids of articles the page lists already, beside this browser's own.
    public func loadMore(excluding shown: Set<String> = []) async {
        guard !busy, !loadingMore, hasMore else { return }
        let current = generation
        loadingMore = true; moreError = nil
        let failure = await advance(excluding: shown)
        guard generation == current else { return }
        moreError = failure
        loadingMore = false
    }

    private func begin(_ request: Request) {
        generation += 1
        pending?.cancel(); pending = nil
        self.request = request
        articles = []; lanes = []
        busy = false; loaded = false; loadingMore = false
        error = nil; moreError = nil
    }

    private struct Answer: Sendable {
        let lane: Int
        let page: Int
        let result: Result<(articles: [FeedArticle], pages: Int)?, any Error>
    }

    /// Fetches the next page of every script that has one, again while pages bring nothing the list lacks (the saved
    /// articles can cover several). Returns why, when no script answered.
    private func advance(excluding shown: Set<String>) async -> String? {
        let current = generation
        for _ in 0..<Self.pagesPerScroll {
            let due = lanes.indices.filter { lanes[$0].hasMore }.map { ($0, lanes[$0].feed, lanes[$0].page + 1) }
            guard !due.isEmpty else { return nil }
            let request = request, fetch = fetch, library = library
            let task = Task.detached(priority: .userInitiated) {
                await withTaskGroup(of: Answer.self) { group in
                    for (lane, feed, page) in due {
                        group.addTask {
                            do {
                                let answer = try await fetch(request, feed, page)
                                try Task.checkCancellation()
                                return Answer(lane: lane, page: page, result: .success(answer.map {
                                    (library.visit($0.items, in: feed.address), $0.pages)
                                }))
                            } catch { return Answer(lane: lane, page: page, result: .failure(error)) }
                        }
                    }
                    return await group.reduce(into: []) { $0.append($1) }.sorted { $0.lane < $1.lane }
                }
            }
            pending = task
            let answers = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            guard generation == current, !Task.isCancelled, !task.isCancelled else { return nil }
            pending = nil
            var ids = shown.union(articles.map(\.id))
            var added = false
            var failures: [any Error] = []
            for answer in answers {
                let host = lanes[answer.lane].feed.address.host() ?? "-"
                switch answer.result {
                case .success(let page):
                    let listed = page?.articles ?? []
                    let fresh = listed.filter { lanes[answer.lane].seen.insert($0.item.id).inserted }
                    lanes[answer.lane].page = answer.page
                    // As for a video source: a script that ignores the page number repeats itself, so a page with
                    // nothing new ends the list, and a later page without `pagecount` leaves the count as it was.
                    lanes[answer.lane].pages = fresh.isEmpty ? answer.page : max(lanes[answer.lane].pages, page?.pages ?? 1)
                    let new = fresh.filter { ids.insert($0.id).inserted }
                    articles += new
                    added = added || !new.isEmpty
                    Diagnostics.shared.record(.info, "feed.page", "host=\(host) \(request.kind) page=\(answer.page) of=\(lanes[answer.lane].pages) articles=\(listed.count) new=\(new.count)")
                case .failure(let error):
                    failures.append(error)
                    Diagnostics.shared.failure("feed.page", "host=\(host) \(request.kind) page=\(answer.page)", error)
                    // One of several scripts failing doesn't stop the others; alone, it can be tried again.
                    if lanes.count > 1 { lanes[answer.lane].pages = lanes[answer.lane].page }
                }
            }
            if let first = failures.first, failures.count == answers.count {
                return (first as? LocalizedError)?.errorDescription ?? first.localizedDescription
            }
            if added { return nil }
        }
        return nil
    }
}

extension FeedBrowser.Request {
    /// For the log: never the words searched for.
    var kind: String {
        switch self {
        case .latest: "latest"
        case .category: "category"
        case .search: "search"
        }
    }
}

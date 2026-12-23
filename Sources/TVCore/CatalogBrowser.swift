import Foundation
import Observation

/// Owns the requested catalog location so retries and overlapping requests stay consistent.
@MainActor @Observable public final class CatalogBrowser {
    public enum Request: Equatable, Sendable {
        case home
        /// `filters`: the category's filter choices, key to value (see `CategoryFilter`).
        case list(category: String?, query: String, page: Int, filters: [String: String] = [:])
    }
    public private(set) var categories: [Category] = []
    public private(set) var videos: [Video] = []
    /// Whether the source's home returned recommendations of its own, rather than falling straight into its first category.
    public private(set) var hasRecommendations = false
    public private(set) var category = ""
    /// The shown category's filter choices; kept when paging.
    public private(set) var filters: [String: String] = [:]
    public private(set) var query = ""
    public private(set) var page = 1
    /// The shape the shown list's answer gives its covers (TVBox `style`), width over height; nil when it gave none.
    public private(set) var coverRatio: Double?
    public private(set) var pageCount = 1
    /// Bilibili's home is a recommendation feed: asking for its home again can return another batch.
    /// The rest of the home pages stay single-page. Bound the in-memory feed to one browsing session.
    private static let maximumHomeBatches = 100
    private static let maximumHomeVideos = 2_000
    private var appendsHomeRecommendations = false
    public var hasMore: Bool {
        switch request {
        case .home:
            return appendsHomeRecommendations && page < Self.maximumHomeBatches && videos.count < Self.maximumHomeVideos
        case .list:
            return page < pageCount
        }
    }
    public private(set) var busy = false
    public private(set) var loaded = false
    public private(set) var error: String?
    /// The failure is a cloud drive's missing or expired sign-in (`CloudFilesError.signInRequired`), kept beside
    /// the words so the page can offer Cloud Drive Accounts, as a drive's folder page does (#8208).
    public private(set) var errorNeedsDriveSignIn = false
    /// Appending a page keeps the shown videos in place, so it has its own state instead of `busy`.
    public private(set) var loadingMore = false
    public private(set) var moreError: String?
    public private(set) var request: Request = .home
    private var generation = 0
    /// Shown from another page (`seed`) until the first home load answers; that load then refreshes it in place.
    private var seeded = false
    private var pending: Task<CatalogPage, Error>?
    private var pendingCategories: Task<CatalogPage, Error>?
    private var pendingMore: Task<CatalogPage, Error>?
    public init() {}

    /// Release this page's work without discarding already displayed content.
    public func cancel() {
        generation += 1
        pending?.cancel(); pending = nil
        pendingCategories?.cancel(); pendingCategories = nil
        pendingMore?.cancel(); pendingMore = nil
        loadingMore = false; moreError = nil
        if busy { loaded = false }
        busy = false
    }

    public func load(_ request: Request, client: CatalogClient) async {
        await load(request, context: client.reportContext, paginatesHome: client.site.isTelegram,
                   appendsHomeRecommendations: client.site.isBilibili && client.site.runsInProcess) { request in
            switch request {
            case .home: return try await client.home()
            case let .list(category, query, page, filters): return try await client.list(category: category, query: query, page: page, filters: filters)
            }
        }
    }

    /// Appends the next page of the shown list, as scrolling to the end of it does.
    public func loadMore(client: CatalogClient) async {
        await loadMore(context: client.reportContext) { request in
            switch request {
            case .home: return try await client.home()
            case let .list(category, query, page, filters): return try await client.list(category: category, query: query, page: page, filters: filters)
            }
        }
    }

    /// Shows the home another page already has (Watch Now's picks for this source) at once. The next home load runs
    /// without clearing or dimming it and replaces it only if the source answers differently; a failure keeps it.
    public func seed(videos: [Video], categories: [Category]) {
        guard !loaded, !busy, self.videos.isEmpty, !videos.isEmpty else { return }
        var seen = Set<String>()
        self.videos = videos.filter { seen.insert($0.id).inserted }
        self.categories = categories
        hasRecommendations = true
        request = .home; category = ""; query = ""; page = 1; pageCount = 1; filters = [:]
        seeded = true
    }

    /// The category bar another page already has (Watch Now's rows), for a page that opens on one of its categories.
    public func seed(categories: [Category], hasRecommendations: Bool = false) {
        guard !loaded, !busy, self.categories.isEmpty else { return }
        self.categories = categories
        self.hasRecommendations = hasRecommendations
    }

    /// The category bar for a page that opened on a search: categories only come with the home
    /// answer, so fetch it without touching the videos on screen.
    public func loadCategories(client: CatalogClient) async {
        await loadCategories { try await client.home() }
    }

    public func loadCategories(fetch: @escaping @Sendable () async throws -> CatalogPage) async {
        guard !Task.isCancelled, categories.isEmpty, pendingCategories == nil else { return }
        let current = generation
        let task = Task { try await fetch() }
        pendingCategories = task
        defer { if generation == current { pendingCategories = nil } }
        let home = try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard generation == current, !Task.isCancelled, !task.isCancelled, categories.isEmpty, let home else { return }
        categories = home.categories
        hasRecommendations = !home.videos.isEmpty
    }

    public func load(_ request: Request, context: String = "-", paginatesHome: Bool = false,
                     appendsHomeRecommendations: Bool = false, fetch: @escaping @Sendable (Request) async throws -> CatalogPage) async {
        guard !Task.isCancelled else { return }
        pending?.cancel()
        pendingCategories?.cancel(); pendingCategories = nil
        pendingMore?.cancel(); pendingMore = nil
        generation += 1
        let current = generation
        let refreshing = seeded && request == .home && !videos.isEmpty
        seeded = false
        self.request = request
        busy = !refreshing; loaded = false; error = nil; errorNeedsDriveSignIn = false
        loadingMore = false; moreError = nil
        self.appendsHomeRecommendations = false
        switch request {
        case .home: category = ""; query = ""; page = 1; filters = [:]
        case let .list(category, query, page, filters):
            self.category = category ?? ""; self.query = query; self.page = page; self.filters = filters
        }
        if !refreshing { videos = []; pageCount = 1; coverRatio = nil }
        defer { if generation == current { pending = nil; busy = false; if !Task.isCancelled { loaded = true } } }
        func perform(_ request: Request) async throws -> CatalogPage {
            let task = Task { try await fetch(request) }
            pending = task
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        do {
            var result = try await perform(request)
            guard generation == current, !Task.isCancelled else { return }
            if request == .home {
                if !refreshing || !result.categories.isEmpty { categories = result.categories }
                hasRecommendations = !result.videos.isEmpty
                if result.videos.isEmpty, let first = categories.first {
                    category = first.id
                    filters = CategoryFilter.initialChoices(first.filters)
                    self.request = .list(category: first.id, query: "", page: 1, filters: filters)
                    result = try await perform(self.request)
                } else if paginatesHome, result.pageCount > 1 {
                    self.request = .list(category: nil, query: "", page: 1)
                }
            }
            guard generation == current, !Task.isCancelled else { return }
            var seen = Set<String>()
            var fresh = result.videos.filter { seen.insert($0.id).inserted }
            if appendsHomeRecommendations && self.request == .home {
                fresh = Array(fresh.prefix(Self.maximumHomeVideos))
            }
            // A refresh that answers the same leaves the shown covers untouched.
            if !refreshing || fresh != videos { videos = fresh }
            pageCount = result.pageCount
            coverRatio = result.coverRatio
            self.appendsHomeRecommendations = appendsHomeRecommendations && self.request == .home && !fresh.isEmpty
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "\(request == .home ? "home" : "list") \(context)", error)
            if !refreshing {
                self.error = ErrorPresentation.reason(for: error)
                if case CloudFilesError.signInRequired = error { errorNeedsDriveSignIn = true }
            }
        }
    }

    /// Appends the next page without emptying what the list shows. The footer offers Retry from `moreError`;
    /// the page's own error state stays reserved for a first page that failed to load.
    public func loadMore(context: String = "-", fetch: @escaping @Sendable (Request) async throws -> CatalogPage) async {
        guard !Task.isCancelled, !busy, !loadingMore, hasMore else { return }
        let currentGeneration = generation
        let next = page + 1
        let nextRequest: Request
        switch request {
        case .home: nextRequest = .home
        case let .list(category, query, _, filters):
            nextRequest = .list(category: category, query: query, page: next, filters: filters)
        }
        loadingMore = true; moreError = nil
        defer { if generation == currentGeneration { pendingMore = nil; loadingMore = false } }
        let task = Task { try await fetch(nextRequest) }
        pendingMore = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == currentGeneration, !Task.isCancelled, !task.isCancelled else { return }
            var seen = Set(videos.map(\.id))
            let fresh = result.videos.filter { seen.insert($0.id).inserted }
            page = next
            if nextRequest == .home {
                // Keep the home selected, including for a retry. Stop if the source returned no fresh IDs.
                // A source answering a fixed home list must not trigger endless duplicate requests.
                videos += fresh.prefix(max(0, Self.maximumHomeVideos - videos.count))
                appendsHomeRecommendations = !fresh.isEmpty
                return
            }
            videos += fresh
            // A source that ignores the page number answers every page with the same list. One empty answer
            // ends the list instead of scrolling forever. A later page without `pagecount` reads as 1, so the
            // count only grows: the first page's count still holds.
            pageCount = fresh.isEmpty ? next : max(pageCount, result.pageCount)
            self.request = nextRequest
        } catch {
            guard generation == currentGeneration, !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "more \(context)", error)
            moreError = error.localizedDescription
        }
    }
}

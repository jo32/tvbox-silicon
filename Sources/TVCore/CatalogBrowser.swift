import Foundation
import Observation

/// Owns the requested catalog location so retries and overlapping requests stay consistent.
@MainActor @Observable public final class CatalogBrowser {
    public enum Request: Equatable, Sendable {
        case home
        /// `filters`: the category's or the search's filter choices, key to value (see `CategoryFilter`).
        case list(category: String?, query: String, page: Int, filters: [String: String] = [:])
    }
    public private(set) var categories: [Category] = []
    public private(set) var videos: [Video] = []
    /// Whether the source's home returned recommendations of its own, rather than falling straight into its first category.
    public private(set) var hasRecommendations = false
    public private(set) var category = ""
    /// The filters this source's search takes, from its home answer; empty for most sources.
    public private(set) var searchFilters: [CategoryFilter] = []
    /// The home has answered, so `searchFilters` is known. Categories another page handed over (`seed`) don't tell it.
    private var homeAnswered = false
    /// The shown category's or search's filter choices; kept when paging.
    public private(set) var filters: [String: String] = [:]
    public private(set) var query = ""
    public private(set) var page = 1
    /// The shape the shown list's answer gives its covers (TVBox `style`), width over height; nil when it gave none.
    public private(set) var coverRatio: Double?
    public private(set) var pageCount = 1
    /// Whether the shown list has another page to append. A home page is never appended.
    public var hasMore: Bool {
        guard case .list = request else { return false }
        return page < pageCount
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
    /// The load running now refreshes the seeded covers in place.
    private var refreshing = false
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
        if refreshing { owesRefresh() }
    }

    /// A refresh of the seeded covers was cut short: the next home load runs in place too. As an ordinary one it emptied
    /// the list, so coming back from a video loaded the page again from the top (#8669).
    private func owesRefresh() {
        refreshing = false; seeded = true
        // It may have been asking for the first category already, for a home without videos.
        request = .home; category = ""; filters = [:]
    }

    public func load(_ request: Request, client: CatalogClient) async {
        await load(request, context: client.reportContext, paginatesHome: client.site.isTelegram) { request in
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
        guard categories.isEmpty, let home = await homeAside(fetch), categories.isEmpty else { return }
        categories = home.categories
        hasRecommendations = !home.videos.isEmpty
    }

    /// The search's filters for a page that never asked for the home: a folder, or categories handed over by another page.
    public func loadSearchFilters(client: CatalogClient) async {
        guard client.takesSearchFilters else { return }
        await loadSearchFilters { try await client.home() }
    }

    public func loadSearchFilters(fetch: @escaping @Sendable () async throws -> CatalogPage) async {
        guard !homeAnswered else { return }
        _ = await homeAside(fetch)
    }

    /// A home answer asked for beside the list on screen, which stays; nil when it fails or another load took over.
    private func homeAside(_ fetch: @escaping @Sendable () async throws -> CatalogPage) async -> CatalogPage? {
        guard !Task.isCancelled, pendingCategories == nil else { return nil }
        let current = generation
        let task = Task { try await fetch() }
        pendingCategories = task
        defer { if generation == current { pendingCategories = nil } }
        let home = try? await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        guard generation == current, !Task.isCancelled, !task.isCancelled, let home else { return nil }
        homeAnswered = true; searchFilters = home.searchFilters
        return home
    }

    public func load(_ request: Request, context: String = "-", paginatesHome: Bool = false,
                     fetch: @escaping @Sendable (Request) async throws -> CatalogPage) async {
        guard !Task.isCancelled else { return }
        pending?.cancel()
        pendingCategories?.cancel(); pendingCategories = nil
        pendingMore?.cancel(); pendingMore = nil
        generation += 1
        let current = generation
        let refreshing = seeded && request == .home && !videos.isEmpty
        seeded = false
        self.refreshing = refreshing
        self.request = request
        busy = !refreshing; loaded = false; error = nil; errorNeedsDriveSignIn = false
        loadingMore = false; moreError = nil
        switch request {
        case .home: category = ""; query = ""; page = 1; filters = [:]
        case let .list(category, query, page, filters):
            self.category = category ?? ""; self.query = query; self.page = page; self.filters = filters
        }
        if !refreshing { videos = []; pageCount = 1; coverRatio = nil }
        defer {
            if generation == current {
                pending = nil; busy = false
                if !Task.isCancelled { loaded = true; self.refreshing = false } else if refreshing { owesRefresh() }
            }
        }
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
                homeAnswered = true; searchFilters = result.searchFilters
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
            let fresh = result.videos.filter { seen.insert($0.id).inserted }
            // A refresh that answers the same leaves the shown covers untouched.
            if !refreshing || fresh != videos { videos = fresh }
            pageCount = result.pageCount
            coverRatio = result.coverRatio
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
        guard !Task.isCancelled, !busy, !loadingMore, hasMore,
              case let .list(category, query, current, filters) = request else { return }
        let currentGeneration = generation
        let next = current + 1
        loadingMore = true; moreError = nil
        defer { if generation == currentGeneration { pendingMore = nil; loadingMore = false } }
        let task = Task { try await fetch(.list(category: category, query: query, page: next, filters: filters)) }
        pendingMore = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == currentGeneration, !Task.isCancelled, !task.isCancelled else { return }
            var seen = Set(videos.map(\.id))
            let fresh = result.videos.filter { seen.insert($0.id).inserted }
            videos += fresh
            page = next
            // A source that ignores the page number answers every page with the same list. One empty answer
            // ends the list instead of scrolling forever. A later page without `pagecount` reads as 1, so the
            // count only grows: the first page's count still holds.
            pageCount = fresh.isEmpty ? next : max(pageCount, result.pageCount)
            self.request = .list(category: category, query: query, page: next, filters: filters)
        } catch {
            guard generation == currentGeneration, !Task.isCancelled else { return }
            Diagnostics.shared.failure("catalog", "more \(context)", error)
            moreError = error.localizedDescription
        }
    }
}

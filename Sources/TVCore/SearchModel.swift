import Foundation
import Observation

@MainActor @Observable public final class SearchModel {
    public var draft = ""
    public var selectedSource: String?
    public var results: [SearchSourceResult] = [] { didSet { revision &+= 1 } }
    public private(set) var activeSources: [SearchSourceActivity] = []
    /// Sources this search has yet to ask, in the order it asks them; each leaves the list as it starts.
    public private(set) var waitingSources: [Site] = []
    public var busy = false
    public var completed = 0
    public var total = 0
    public var keyword = ""
    public var stopped = false
    /// A single bounded notice also covers answers omitted because even their error would exceed the budget.
    public private(set) var resultLimitMessage: String?
    @ObservationIgnored private var omittedSources = Set<String>()
    /// Sources this search left out because they are failing (`SourceHealth.paused`); a retry asks them.
    public private(set) var paused: [Site] = []
    /// Keys of the sources this search asks: searchable, not hidden by the viewer, not paused.
    public private(set) var asking: Set<String> = []
    /// Paused because the viewer left the results, not by Stop; `resumeSuspended` continues it.
    public private(set) var suspended = false
    /// The result at the top of the page, kept so a page built again opens where the viewer left it. SwiftUI
    /// writes it on every row scrolled past; observed, each write ran the whole search page again (TitleMatch over
    /// every result, the source chips) and scrolling a long list stuttered (#910). Nothing has to redraw when it changes.
    @ObservationIgnored public var scrollID: String?
    /// Later result pages, in the order they arrived, so the grid only ever grows at its end.
    public private(set) var batches: [SearchBatch] = [] { didSet { revision &+= 1 } }
    public private(set) var loadingMore = false
    /// The next page to ask each source for; `Int.max` once a source has no more.
    private var nextPage: [String: Int] = [:]
    /// Next pages that failed in a row, per source: one more try, then the source is done for this search.
    @ObservationIgnored private var pageFailures: [String: Int] = [:]
    private(set) var moreTask: Task<Void, Never>?
    private var pageGeneration = UUID()
    private var resultsVisible = true
    /// Changes only with a new search, unlike `generation`, which pausing also changes.
    private var runID = UUID()
    private static let sourceKey = "searchSource"
    /// With this on, a chosen source is the whole search: the others are never asked (#3307).
    public static let restrictsKey = "searchRestrictsToSource"
    /// 按来源: the results as each source's own, under a row of source chips (`GlobalSearchView`); off, one card per work.
    public static let bySourceKey = "searchBySource"
    /// When the current run began and how many sources were already done, for a time estimate.
    public private(set) var runStart: (date: Date, completed: Int)?
    private var generation = UUID()
    private(set) var task: Task<Void, Never>?
    /// Sources that started and answers that came in since the page last changed. They are applied together, at most
    /// `batchInterval` apart: each change redraws the whole search page (summary, every source chip, the results), and
    /// a 200-source search changed it about 13 times a second, so scrolling while it ran stuttered (#3961).
    @ObservationIgnored private var pendingStarts: [Site] = []
    @ObservationIgnored private var pendingResults: [SearchSourceResult] = []
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    static let batchInterval: Duration = .milliseconds(250)
    /// While the viewer scrolls the results or the source chips, batches wait (`holdUpdates`), up to this long.
    static let longestHold: Duration = .seconds(2)
    @ObservationIgnored private var holders = Set<String>()

    /// Holds batches back while `holder` (a scroll view) is scrolling, so the page under a moving finger doesn't
    /// change; what came in meanwhile shows as soon as it stops, or after `longestHold`.
    public func holdUpdates(_ hold: Bool, for holder: String) {
        if hold { holders.insert(holder); return }
        holders.remove(holder)
        if holders.isEmpty, !pendingStarts.isEmpty || !pendingResults.isEmpty { applyPending() }
    }

    private let http: HTTPClient
    private struct Cached {
        let results: [SearchSourceResult]
        let created: Date
        let cost: SearchPayloadBudget.Cost
    }
    private var cache: [String: Cached] = [:]
    private var payloadBudget = SearchPayloadBudget()
    private var subscriptionID: String?
    /// Each source's position in `SourceStrategy` order, or the viewer's own; matches are listed in this order.
    private var rank: [String: Int] = [:] { didSet { revision &+= 1 } }
    /// Changes with `results`, `batches` and `rank`, so what is worked out from them is worked out once per change.
    @ObservationIgnored private var revision = 0
    /// The answers in source order and each source's videos, for `revision`. The search page reads them several
    /// times per redraw, once per source chip too, and it redraws each time a source starts or answers: sorting
    /// every answer each time kept the main thread busy for nearly half of a 200-source search, and scrolling
    /// the results or the chips while it ran dropped frames (#3961).
    @ObservationIgnored private var derivedCache: Derived?
    private struct Derived {
        let revision: Int
        let matches: [SearchSourceResult]
        let videos: [String: [Video]]
        let videoCount: Int
    }
    private var excluded: @MainActor (Site) -> Bool = { _ in false }
    /// The viewer's source order; while it is on, it replaces `SourceStrategy`'s.
    public var order: SourceOrder?
    /// Told of each source's answer as it arrives, for a page that reads the answers once each instead of on every redraw
    /// (Discover's title page, `DiscoverSources`).
    @ObservationIgnored public var onResult: (@MainActor (SearchSourceResult) -> Void)?
    /// Progress can advance without a retained answer when its payload does not fit.
    @ObservationIgnored public var onProgress: (@MainActor () -> Void)?
    public init(http: HTTPClient = HTTPClient()) { self.http = http }

    public var failures: [SearchSourceResult] { results.filter { $0.error != nil } }
    public var matches: [SearchSourceResult] { derived.matches }
    public var videoCount: Int { derived.videoCount }

    /// A source's results so far: its first page, then each later page.
    public func videos(for source: String) -> [Video] { derived.videos[source] ?? [] }

    private var derived: Derived {
        // Read here so a view that asks for any of these is redrawn when they change: the cache itself isn't observed.
        let results = results, batches = batches, rank = rank
        if let derivedCache, derivedCache.revision == revision { return derivedCache }
        let matches = results.filter { $0.page?.videos.isEmpty == false }.enumerated().sorted { lhs, rhs in
            let left = rank[lhs.element.id] ?? .max, right = rank[rhs.element.id] ?? .max
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
        var videos: [String: [Video]] = [:], seen: [String: Set<String>] = [:]
        func add(_ list: [Video], to source: String) {
            for video in list where seen[source, default: []].insert(video.id).inserted { videos[source, default: []].append(video) }
        }
        // The first answer per source counts, as `record` keeps it.
        var firsts = Set<String>()
        for result in results where firsts.insert(result.id).inserted { add(result.page?.videos ?? [], to: result.id) }
        for batch in batches { add(batch.videos, to: batch.source) }
        let value = Derived(revision: revision, matches: matches, videos: videos,
                            videoCount: matches.reduce(0) { $0 + (videos[$1.id]?.count ?? 0) })
        derivedCache = value
        return value
    }

    /// Shows one source's results (nil: every source). The choice carries over to later searches.
    public func select(_ source: String?) {
        selectedSource = source; scrollID = nil
        UserDefaults.standard.set(source, forKey: Self.sourceKey)
    }

    /// Whether a source (nil: any matching source) has another page of results.
    public func canLoadMore(_ source: String?) -> Bool {
        let candidates = source.map { id in matches.filter { $0.id == id } } ?? matches
        return candidates.contains { result in (nextPage[result.id] ?? 2) <= (result.page?.pageCount ?? 1) }
    }

    /// The keyword a source is asked for (#1364): simplified, the script the sources match against, so a Traditional
    /// name finds what their catalogues hold. `keyword` itself keeps what the viewer typed — it also fills the search
    /// field and the history, and decides whether a repeated search is the same one. `GlobalSearch` converts the
    /// keyword it is handed, so the first page and every later page reach a source through this. Pure, so the
    /// off-main `GlobalSearch` can use it too.
    nonisolated static func sourceKeyword(_ keyword: String) -> String {
        NovelScript.simplified.convert(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Fetches the next page of a source (nil: of every matching source that has one) and appends
    /// what is new; a source that answers nothing new is done.
    public func loadMore(_ source: String?, config: Subscription) {
        guard resultsVisible, !loadingMore, !suspended, !keyword.isEmpty else { return }
        let targets = (source.map { id in matches.filter { $0.id == id } } ?? matches)
            .filter { (nextPage[$0.id] ?? 2) <= ($0.page?.pageCount ?? 1) }
        guard !targets.isEmpty else { return }
        loadingMore = true
        let run = runID, pageToken = pageGeneration, keyword = Self.sourceKeyword(keyword), http = http
        moreTask = Task {
            // Pagination is one queue, not a second burst of six plugin requests.
            for result in targets.prefix(6) {
                guard !Task.isCancelled, self.pageGeneration == pageToken else { break }
                let page = self.nextPage[result.id] ?? 2
                let client = CatalogClient(site: result.site, origin: config.origin, http: http, jarURL: config.spiderURL)
                let answer = try? await client.list(category: nil, query: keyword, page: page)
                guard !Task.isCancelled, self.runID == run, self.pageGeneration == pageToken else { break }
                // A failed page is not the end of the source: it is asked once more. The end of the list asks for
                // more as soon as a pass ends while it is on screen, so a source that keeps failing would be asked
                // forever: a second failure in a row ends it for this search.
                guard let answer else {
                    let failures = (self.pageFailures[result.id] ?? 0) + 1
                    self.pageFailures[result.id] = failures
                    if failures >= 2 { self.nextPage[result.id] = .max }
                    continue
                }
                self.pageFailures[result.id] = nil
                var known = Set(self.videos(for: result.id).map(\.id))
                let fresh = answer.videos.filter { known.insert($0.id).inserted }
                self.nextPage[result.id] = fresh.isEmpty ? Int.max : page + 1
                if !fresh.isEmpty {
                    guard self.payloadBudget.reserve(SearchPayloadBudget.cost(fresh)) else {
                        self.nextPage[result.id] = .max
                        self.resultLimitMessage = SearchPayloadBudget.message
                        continue
                    }
                    self.batches.append(SearchBatch(source: result.id, page: page, videos: fresh))
                }
            }
            if self.runID == run, self.pageGeneration == pageToken {
                self.loadingMore = false; self.moreTask = nil
            }
        }
    }

    private func cancelPages() {
        pageGeneration = UUID()
        moreTask?.cancel(); moreTask = nil; loadingMore = false
    }

    private func clearPages() {
        cancelPages()
        batches = []; nextPage = [:]; pageFailures = [:]; loadingMore = false; runID = UUID()
        payloadBudget = SearchPayloadBudget()
        resultLimitMessage = nil; omittedSources = []
    }

    public func stop() {
        // What already came in counts: an answer isn't asked again for having waited for the next batch.
        applyPending()
        holders = []
        generation = UUID()
        task?.cancel(); task = nil
        activeSources = []; waitingSources = []
        cancelPages()
        stopped = busy; busy = false
        suspended = false
    }

    /// Pauses a running search while the viewer is on another page (a result's detail, another
    /// section), so its plugin calls stop competing with what they are looking at. Sources that
    /// already answered keep their results; the rest run again on `resumeSuspended`.
    public func suspend() {
        resultsVisible = false
        let unfinished = busy || suspended
        let wasStopped = stopped
        stop()
        stopped = wasStopped || unfinished
        suspended = unfinished
    }

    public func resumeSuspended(config: Subscription) {
        resultsVisible = true
        guard suspended else { return }
        suspended = false
        resume(config: config)
    }

    public func reset() {
        stop()
        draft = ""; keyword = ""; results = []; completed = 0; total = 0; paused = []; asking = []
        selectedSource = nil; scrollID = nil; stopped = false
        clearPages()
        cache = [:]; subscriptionID = nil
        excluded = { _ in false }
    }

    /// The sites a search asks: all that eligibility allows, or — with the chosen-source restriction on
    /// (`restrictsKey`, #3307) — only the one the viewer chose, so the others are never asked at all.
    private static func restricted(_ sites: [Site], to chosen: String?) -> [Site] {
        guard UserDefaults.standard.bool(forKey: restrictsKey), let chosen else { return sites }
        return sites.filter { $0.id == chosen }
    }

    /// The source chosen in an earlier search, for this one to show again. Only where the page shows that choice: with
    /// the source chips (by source), or as the whole search (`restrictsKey`). By title has no chips, so a chip kept from
    /// an earlier search, or from a build before By Title, narrowed the results to that one source with nothing on the
    /// page to say so or undo it: hundreds of results counted, a few or none shown, or "Searching…" until that one
    /// source answered (#5065, #5075, #5107).
    static func carriedChoice(_ defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: bySourceKey) || defaults.bool(forKey: restrictsKey) else { return nil }
        return defaults.string(forKey: sourceKey)
    }

    public static func eligible(_ sites: [Site], jarURL: URL?, excluding hidden: (Site) -> Bool) -> [Site] {
        var seen = Set<String>()
        return sites.filter { $0.searchable && $0.canBrowse(jarURL: jarURL) && !hidden($0) && seen.insert($0.id).inserted }
    }

    public static func visible(_ results: [SearchSourceResult], excluding hidden: (Site) -> Bool) -> [SearchSourceResult] {
        results.filter { !hidden($0.site) }
    }

    public func search(_ query: String, config: Subscription, excluding hidden: @escaping @MainActor (Site) -> Bool = { _ in false }) {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let identity = "\(config.origin)|\(config.importedAt.timeIntervalSince1970)"
        if subscriptionID != identity { reset(); subscriptionID = identity }
        excluded = hidden
        if busy && keyword == value { return }
        stop()
        keyword = value; draft = value; results = []; completed = 0
        clearPages()
        let eligible = Self.eligible(config.sites, jarURL: config.spiderURL, excluding: hidden)
        let now = Date()
        paused = eligible.filter { SourceHealth.shared.paused($0, origin: config.origin, now: now) }
        let held = Set(paused.map(\.id))
        var sites = eligible.filter { !held.contains($0.id) }
        let preferred = Self.carriedChoice()
        selectedSource = sites.contains { $0.id == preferred } ? preferred : nil; scrollID = nil
        // #3307: with the chosen-source restriction on, the chosen source is the whole search and the others are
        // never asked, so a long list of them answers in the time of one. A chosen source that isn't in this
        // subscription leaves every source in.
        sites = Self.restricted(sites, to: selectedSource)
        asking = Set(sites.map(\.key))
        rank = Dictionary(arrange(eligible, config: config, failing: failing(config)).enumerated().map { ($1.id, $0) }) { first, _ in first }
        total = sites.count
        if let hit = cache[value], Date().timeIntervalSince(hit.created) < 300,
           hit.results.count == total, Set(hit.results.map(\.id)) == asking {
            results = hit.results
            completed = results.count
            for result in results { _ = payloadBudget.reserve(SearchPayloadBudget.cost(result)) }
            stopped = false
            return
        }
        run(sites, config: config)
    }

    public func resume(config: Subscription, retryFailures: Bool = false) {
        guard !keyword.isEmpty, retryFailures || (!busy && completed < total) else { return }
        // #3522: a search of many sources runs for minutes, and Retry was disabled all that time, so it looked broken.
        // Retrying while sources are still answering stops this run; the next asks the failed sources and the rest.
        let interrupted = busy
        if interrupted { stop() }
        let finished = Set(results.map(\.id)).union(omittedSources)
        let failed = Set(failures.map(\.id))
        // A retry also asks the sources paused for failing: the viewer asked for them.
        let held = Set(paused.map(\.id))
        let sites = Self.restricted(Self.eligible(config.sites, jarURL: config.spiderURL, excluding: excluded).filter {
            retryFailures ? failed.contains($0.id) || held.contains($0.id) || (interrupted && !finished.contains($0.id))
                : !finished.contains($0.id) && !held.contains($0.id)
        }, to: selectedSource)
        if retryFailures {
            results.removeAll { failed.contains($0.id) }; completed = results.count + omittedSources.count
            rebuildPayloadBudget()
            total += paused.count; paused = []
        }
        asking.formUnion(sites.map(\.key))
        run(sites, config: config)
    }

    private func run(_ sites: [Site], config: Subscription) {
        let token = generation
        let keyword = keyword
        stopped = false; busy = !sites.isEmpty
        guard busy else { return }
        runStart = (Date(), completed)
        task = Task {
            // Already-running sources first, then `SourceStrategy` order (runtime, channel, subscription).
            var warm = Set<String>()
            #if os(macOS)
            warm = await LocalJarHost.shared.reusableSourceKeys()
            #endif
            let failing = self.failing(config)
            let arranged = self.arrange(sites, config: config, failing: failing)
            // Built-in sources answer first: they are quick and the ones most often filtered to.
            // The viewer's own order is asked as it is, top first.
            // Sources that keep failing go last, warm or not, so they never hold up the rest.
            let preferred = self.order?.enabled == true ? arranged
                : (arranged.filter { warm.contains($0.key) } + arranged.filter { !warm.contains($0.key) }).enumerated().sorted { ($0.element.isBuiltIn ? 0 : 1, $0.offset) < ($1.element.isBuiltIn ? 0 : 1, $1.offset) }.map(\.element)
            let ordered = preferred.filter { !failing($0) } + preferred.filter(failing)
            guard self.generation == token else { return }
            self.waitingSources = ordered
            await GlobalSearch.search(sites: ordered, origin: config.origin, jarURL: config.spiderURL, query: keyword, http: self.http, onStart: { site in
                await self.started(site, token: token)
            }) { result in
                await self.receive(result, token: token)
            }
            guard self.generation == token else { return }
            self.applyPending()
            self.busy = false; self.task = nil; self.activeSources = []; self.waitingSources = []
            if self.completed == self.total {
                self.cacheResults(keyword)
            }
        }
    }

    /// `SourceStrategy` order, or the viewer's own while it is on (sources it doesn't list yet follow).
    private func arrange(_ sites: [Site], config: Subscription, failing: (Site) -> Bool) -> [Site] {
        let automatic = SourceStrategy.arrange(sites, where: { _ in true }, failing: failing)
        guard let order, order.enabled else { return automatic }
        return order.arrange(automatic, origin: config.origin)
    }

    /// Sources in a `SourceHealth` cooldown. Search leaves them out; when a retry asks them, they go
    /// after the others (and are listed after them unless the viewer's own order is on).
    private func failing(_ config: Subscription) -> @Sendable (Site) -> Bool {
        let now = Date()
        let down = Set(config.sites.filter { SourceHealth.shared.paused($0, origin: config.origin, now: now) }.map(\.id))
        return { down.contains($0.id) }
    }

    private func rebuildPayloadBudget() {
        payloadBudget = SearchPayloadBudget()
        for result in results { _ = payloadBudget.reserve(SearchPayloadBudget.cost(result)) }
        for batch in batches { _ = payloadBudget.reserve(SearchPayloadBudget.cost(batch.videos)) }
    }

    func retain(_ result: SearchSourceResult) -> SearchSourceResult? {
        let trimmed = SearchSourceResult(site: result.site, page: result.page.map(SearchPayloadBudget.trimmed), error: result.error)
        if payloadBudget.reserve(SearchPayloadBudget.cost(trimmed)) { return trimmed }
        resultLimitMessage = SearchPayloadBudget.message
        // An error retains its Site too. It needs its own successful reservation; never smuggle an
        // oversized source configuration (or another result after the item cap) into the failure list.
        let failure = SearchSourceResult(site: result.site, page: nil, error: SearchPayloadBudget.message)
        return payloadBudget.reserve(SearchPayloadBudget.cost(failure)) ? failure : nil
    }

    private func cacheResults(_ keyword: String) {
        cache[keyword] = nil
        guard resultLimitMessage == nil else { return }
        let cost = results.reduce(SearchPayloadBudget.Cost(bytes: keyword.utf8.count + 32)) { $0 + SearchPayloadBudget.cost($1) }
        guard cost.bytes <= 12 << 20, cost.items <= 12_000 else { return }
        cache = cache.filter { Date().timeIntervalSince($0.value.created) < 300 }
        while cache.count >= 6 || cache.values.reduce(cost.bytes, { $0 + $1.cost.bytes }) > 12 << 20 ||
              cache.values.reduce(cost.items, { $0 + $1.cost.items }) > 12_000 {
            guard let oldest = cache.min(by: { $0.value.created < $1.value.created })?.key else { break }
            cache[oldest] = nil
        }
        cache[keyword] = Cached(results: results, created: Date(), cost: cost)
    }

    private func started(_ site: Site, token: UUID) {
        guard generation == token else { return }
        pendingStarts.append(site)
        applySoon()
    }

    private func receive(_ result: SearchSourceResult, token: UUID) {
        guard generation == token else { return }
        pendingResults.append(result)
        applySoon()
    }

    private func applySoon() {
        guard batchTask == nil else { return }
        batchTask = Task { [weak self] in
            let start = ContinuousClock.now
            repeat {
                try? await Task.sleep(for: Self.batchInterval)
                guard !Task.isCancelled else { return }
            } while self?.holders.isEmpty == false && ContinuousClock.now - start < Self.longestHold
            self?.applyPending()
        }
    }

    /// The starts, then the answers, that came in since the last batch.
    private func applyPending() {
        batchTask?.cancel(); batchTask = nil
        let starts = pendingStarts, answers = pendingResults
        pendingStarts = []; pendingResults = []
        for site in starts where !activeSources.contains(where: { $0.id == site.id }) && !results.contains(where: { $0.id == site.id }) {
            activeSources.append(SearchSourceActivity(site: site, started: Date()))
            waitingSources.removeAll { $0.id == site.id }
        }
        // An answer can end the search (`onProgress`): the rest of the batch then belongs to the search that ended.
        let token = generation
        for answer in answers where generation == token { record(answer) }
    }

    /// First answer wins within a run, including callbacks from a resumed source. Retrying failures
    /// removes their old answers before dispatch, so an explicit retry can still replace them. An answer too large
    /// to keep (`SearchPayloadBudget`) still counts as the source's answer.
    func record(_ result: SearchSourceResult) {
        guard !results.contains(where: { $0.id == result.id }), !omittedSources.contains(result.id) else { return }
        let token = generation
        activeSources.removeAll { $0.id == result.id }
        completed += 1
        if let result = retain(result) {
            results.append(result)
            onResult?(result)
        } else {
            omittedSources.insert(result.id)
        }
        if generation == token { onProgress?() }
    }
}


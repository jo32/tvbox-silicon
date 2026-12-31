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
    /// Release year carried from a Discover title so Global Search ranks matching-year works first (#10231).
    public var preferredYear: Int?
    public var stopped = false
    /// A single bounded notice also covers answers omitted because even their error would exceed the budget.
    public private(set) var resultLimitMessage: String?
    @ObservationIgnored private var omittedSources = Set<String>()
    /// Sources this search left out because they are failing (`SourceHealth.paused`); a retry asks them.
    public private(set) var paused: [Site] = []
    /// Keys of the sources this search asks: searchable, not hidden by the viewer, not paused.
    public private(set) var asking: Set<String> = []
    /// Asks only the first sources, each for a set time (#4925: Discover's title page); nil asks every source, each
    /// with `SearchLimits.global`'s time, as the Search tab does. Read when a search starts: change it before
    /// calling `search`.
    @ObservationIgnored public var limits: SearchLimits?
    /// The sources `limits` left out of this search, in the order they would have been asked. A retry or a resumed
    /// search doesn't ask them; `askLeftOut` does, when the viewer asks.
    public private(set) var leftOut: [Site] = []
    /// Sources a limited search asks wherever they come in the order: the one a title last played from (#4726).
    @ObservationIgnored public var keeping: Set<String> = []
    /// Paused because the viewer left the results, not by Stop; `resumeSuspended` continues it.
    public private(set) var suspended = false
    /// The result at the top of the page, kept so a page built again opens where the viewer left it. SwiftUI
    /// writes it on every row scrolled past; observed, each write ran the whole search page again (TitleMatch over
    /// every result, the source chips) and scrolling a long list stuttered (#910). Nothing has to redraw when it changes.
    @ObservationIgnored public var scrollID: String?
    /// The results page that appeared last. One page can take another's place (a new stack in More), and the old one says
    /// it left only after the new one has appeared: that must not pause the search the new page shows (#10305).
    @ObservationIgnored public var page: UUID? { didSet { if oldValue != page { trace("page") } } }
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
    /// Exact titles only: results whose title is exactly the keyword (`SearchTitleGroups.isExact`), for sources
    /// that answer a search with loosely related titles. Off (fuzzy) is every result, as before.
    public static let exactKey = "searchExactTitles"
    /// When the current run began and how many sources were already done, for a time estimate.
    public private(set) var runStart: (date: Date, completed: Int)?
    /// How long the search had run when the viewer left it, and what was done when it began: its clock goes on from there
    /// on the way back rather than from 0:00 (#9168).
    @ObservationIgnored private var elapsedBefore: (seconds: TimeInterval, completed: Int)?
    /// Sources cut off mid-answer when the viewer left the search, longest-waiting first. They are asked again after the
    /// ones not asked yet: asked first, a few slow ones took every place each time, and a search looked in on and left
    /// again never got past them (#9168).
    @ObservationIgnored private var cutOff: [String] = []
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

    /// One line per state change, for #10305: after a manual stop, switching to another title sometimes never
    /// searches again, and the states that could be left behind (`stopped`, `suspended`, `busy`, the page a
    /// suspend belongs to, a run abandoned by a generation change) all look the same in the log today. Lengths
    /// only, never the words searched for.
    private func trace(_ event: String, _ detail: String = "") {
        Diagnostics.shared.record(.info, "search", "search-state \(event) \(detail) busy=\(busy) stopped=\(stopped) suspended=\(suspended) done=\(completed)/\(total) visible=\(resultsVisible) page=\(page.map { String($0.uuidString.prefix(8)) } ?? "none") task=\(task != nil) active=\(activeSources.count) waiting=\(waitingSources.count) holders=\(holders.count) keyword=\(keyword.count) draft=\(draft.count) selected=\(selectedSource != nil)")
    }

    private let http: HTTPClient
    /// Every answer streams to disk as it arrives (#4932): first pages, so searching the same words again within
    /// ten minutes answers from there, and the cards that no longer fit the memory window (`payloadBudget`).
    private let store: SearchResultStore?
    private let owner = UUID().uuidString
    /// This search's run in `store`.
    @ObservationIgnored private var storeRun: Int?
    /// The cards kept in memory: about 1% of the device's memory (`SearchPayloadBudget.window`).
    var payloadBudget = SearchPayloadBudget()
    /// What this search may still put on disk.
    @ObservationIgnored var diskBudget = SearchPayloadBudget.disk
    /// Sources whose cards wait on disk: from which page on, and how many. Their answers in `results` keep only the
    /// page count; `videos(for:)` reads the cards back.
    private var spilled: [String: (from: Int, count: Int)] = [:] { didSet { revision &+= 1 } }
    /// The disk cards read last, so a chip opened again doesn't read them again.
    @ObservationIgnored private var diskCards: [(source: String, videos: [Video])] = []
    /// False once an answer of this search couldn't be written: then it can't answer a repeated search.
    @ObservationIgnored private var persisted = true
    private var subscriptionID: String?
    /// A background refresh replaces the subscription but leaves this search on screen (#4488).
    @ObservationIgnored private var rankingSubscription: Subscription?
    /// Each source's position in `SourceStrategy` order, or the viewer's own; matches are listed in this order.
    private var rank: [String: Int] = [:] { didSet { revision &+= 1 } }
    /// The saved order these matches follow. Moving a source changes the cards without changing their count.
    public private(set) var orderRevision = 0
    /// Changes with `results`, `batches` and `rank`, so what is worked out from them is worked out once per change.
    /// Read by the search page to key its source-chip cache (`SearchSourceItemsCache`); not observed, as the page
    /// already redraws from `results`/`batches` themselves.
    @ObservationIgnored public private(set) var revision = 0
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
    /// The one subscription searches keep to until it is cleared or the search is reset (#10843).
    public private(set) var scope: SubscriptionSearchScope?

    /// Changes the scope for the next `search`; a run in flight stops, or the same words would keep its sources.
    public func limit(to scope: SubscriptionSearchScope?) {
        guard scope != self.scope else { return }
        stop()
        self.scope = scope
    }
    /// The viewer's source order; while it is on, it replaces `SourceStrategy`'s.
    public var order: SourceOrder?
    /// Told of each source's answer as it arrives, for a page that reads the answers once each instead of on every redraw
    /// (Discover's title page, `DiscoverSources`).
    @ObservationIgnored public var onResult: (@MainActor (SearchSourceResult) -> Void)?
    /// Progress can advance without a retained answer when its payload does not fit.
    @ObservationIgnored public var onProgress: (@MainActor () -> Void)?
    public init(http: HTTPClient = HTTPClient(), store: SearchResultStore? = .shared, limits: SearchLimits? = nil) {
        self.http = http; self.store = store; self.limits = limits
    }
    deinit { store?.discard(owner: owner) }

    public var failures: [SearchSourceResult] { results.filter { $0.error != nil } }
    public var matches: [SearchSourceResult] { derived.matches }
    public var videoCount: Int { derived.videoCount }

    /// A source's results so far: its first page, then each later page. Cards past the memory window are read
    /// back from disk.
    public func videos(for source: String) -> [Video] {
        let place = spilled[source]
        // All of a source spilled from its first page: nothing of it in memory, and no need to work out `derived`.
        let memory = place?.from == 1 ? [] : derived.videos[source] ?? []
        guard let place, let store, let storeRun else { return memory }
        if let hit = diskCards.first(where: { $0.source == source }) { return memory + hit.videos }
        let disk = store.videos(run: storeRun, source: source, from: place.from)
        diskCards = [(source, disk)] + diskCards.prefix(2)
        return memory + disk
    }

    /// How many results a source has, without reading cards from disk.
    public func videoCount(for source: String) -> Int { (derived.videos[source]?.count ?? 0) + (spilled[source]?.count ?? 0) }

    /// An answer with all its cards, read back from disk if they wait there: for the one source the page shows.
    public func complete(_ result: SearchSourceResult) -> SearchSourceResult {
        guard spilled[result.id] != nil else { return result }
        return SearchSourceResult(site: result.site, page: CatalogPage(videos: videos(for: result.id), pageCount: result.page?.pageCount ?? 1), error: result.error)
    }

    private var derived: Derived {
        // Read here so a view that asks for any of these is redrawn when they change: the cache itself isn't observed.
        let results = results, batches = batches, rank = rank, spilled = spilled
        if let derivedCache, derivedCache.revision == revision { return derivedCache }
        let matches = results.filter { $0.page?.videos.isEmpty == false || spilled[$0.id] != nil }.enumerated().sorted { lhs, rhs in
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
                            videoCount: matches.reduce(0) { $0 + (videos[$1.id]?.count ?? 0) + (spilled[$1.id]?.count ?? 0) })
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
    ///
    /// An underscore becomes a space (#7383): sources match the keyword against their catalogues as typed, and a
    /// name copied with its underscores (`nana_`) finds nothing there, while the words it joins do.
    nonisolated static func sourceKeyword(_ keyword: String) -> String {
        let spaced = keyword.replacingOccurrences(of: "_", with: " ")
        let collapsed = spaced.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return NovelScript.simplified.convert(collapsed.trimmingCharacters(in: .whitespacesAndNewlines))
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
                    let cost = SearchPayloadBudget.cost(fresh)
                    // A source whose cards went to disk keeps adding there, so its pages stay in order.
                    if self.spilled[result.id] == nil, self.reserveCards(cost) {
                        self.batches.append(SearchBatch(source: result.id, page: page, videos: fresh))
                    } else if self.spill(result.id, page: page, videos: fresh, cost: cost) {
                        self.resultLimitMessage = SearchPayloadBudget.message
                    } else {
                        self.nextPage[result.id] = .max
                        self.resultLimitMessage = SearchPayloadBudget.message
                        continue
                    }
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
        payloadBudget = SearchPayloadBudget(); diskBudget = .disk; spilled = [:]; diskCards = []; persisted = true
        resultLimitMessage = nil; omittedSources = []
        cutOff = []; elapsedBefore = nil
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
        trace("stop")
    }

    /// Pauses a running search while the viewer is on another page (a result's detail, another
    /// section), so its plugin calls stop competing with what they are looking at. Sources that
    /// already answered keep their results; the rest run again on `resumeSuspended`.
    public func suspend() {
        resultsVisible = false
        let unfinished = busy || suspended
        let wasStopped = stopped
        if busy {
            applyPending()
            let running = activeSources.map(\.id)
            cutOff = cutOff.filter { !running.contains($0) } + running
            elapsedBefore = runStart.map { (Date().timeIntervalSince($0.date), $0.completed) }
        }
        stop()
        stopped = wasStopped || unfinished
        suspended = unfinished
        trace("suspend")
    }

    /// Ends a search when the viewer leaves its tab (#10614): what came in stays, and Continue Search still offers the
    /// sources that had not answered, also when the search was paused or stopped before.
    public func leave() {
        suspend()
        suspended = false
        trace("leave")
    }

    public func resumeSuspended(config: Subscription) {
        resultsVisible = true
        guard suspended else { trace("resume-suspended-ignored"); return }
        suspended = false
        trace("resume-suspended")
        resume(config: config)
        if busy, let elapsedBefore { runStart = (Date(timeIntervalSinceNow: -elapsedBefore.seconds), elapsedBefore.completed) }
        elapsedBefore = nil
    }

    public func reset() {
        stop()
        draft = ""; keyword = ""; preferredYear = nil; results = []; completed = 0; total = 0; paused = []; asking = []; leftOut = []
        selectedSource = nil; scrollID = nil; stopped = false
        clearPages()
        store?.discard(owner: owner); storeRun = nil; subscriptionID = nil
        rankingSubscription = nil
        excluded = { _ in false }
        scope = nil
        trace("reset")
    }

    /// The sites a search asks: all that eligibility allows, or — with the chosen-source restriction on
    /// (`restrictsKey`, #3307) — only the one the viewer chose, so the others are never asked at all.
    private static func restricted(_ sites: [Site], to chosen: String?) -> [Site] {
        guard UserDefaults.standard.bool(forKey: restrictsKey), let chosen else { return sites }
        return sites.filter { $0.id == chosen }
    }

    /// The source chosen in an earlier search, for this one to show again: only as the whole search
    /// (`restrictsKey`, #3307), where the viewer asked for that one source every time. A chip picked to look at one
    /// source's results is for that search alone: carried into the next, it narrowed the new search to that source
    /// whatever the scope said (#6874), and by title, which has no chips, hid every other source's results with
    /// nothing on the page to say so or undo it (#5065, #5075, #5107).
    static func carriedChoice(_ defaults: UserDefaults = .standard) -> String? {
        guard defaults.bool(forKey: restrictsKey) else { return nil }
        return defaults.string(forKey: sourceKey)
    }

    public static func eligible(_ sites: [Site], jarURL: URL?, excluding hidden: (Site) -> Bool) -> [Site] {
        var seen = Set<String>()
        return sites.filter { $0.searchable && $0.canBrowse(jarURL: jarURL) && !hidden($0) && seen.insert($0.id).inserted }
    }

    public static func visible(_ results: [SearchSourceResult], excluding hidden: (Site) -> Bool) -> [SearchSourceResult] {
        results.filter { !hidden($0.site) }
    }

    public func search(_ query: String, config: Subscription, preferredYear: Int? = nil, excluding outside: @escaping @MainActor (Site) -> Bool = { _ in false }) {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { trace("search-ignored", "empty"); return }
        trace("search", "same=\(keyword == value) len=\(value.count)")
        let identity = "\(config.origin)|\(config.importedAt.timeIntervalSince1970)"
        if subscriptionID != identity {
            // The subscription just chosen to search in outlives the reset, when this list still has its sources.
            let kept = scope
            reset()
            if let kept, config.sites.contains(where: { kept.contains($0) }) { scope = kept }
            subscriptionID = identity
        }
        let hidden: @MainActor (Site) -> Bool
        if let scope { hidden = { !scope.contains($0) || outside($0) } } else { hidden = outside }
        excluded = hidden
        if busy && keyword == value && self.preferredYear == preferredYear { trace("search-ignored", "busy-same"); return }
        stop()
        // The same words again (after changing where to search) are still the search the chip was picked in.
        let picked = value == keyword ? selectedSource : nil
        keyword = value; draft = value; self.preferredYear = preferredYear; results = []; completed = 0
        clearPages()
        let eligible = Self.eligible(config.sites, jarURL: config.spiderURL, excluding: hidden)
        // The failing sources, worked out once for the whole start: the paused list, the limited
        // queue's order, the chips' rank and the run's order each used to scan every source in the
        // subscription for them again (`failing(config)` three times, the paused filter a fourth).
        let failing = Self.failingIDs(config)
        // Paused and asking, in one pass over the eligible sources.
        var held: [Site] = [], sites: [Site] = []
        for site in eligible { if failing.contains(site.id) { held.append(site) } else { sites.append(site) } }
        paused = held
        let preferred = Self.carriedChoice() ?? picked
        selectedSource = sites.contains { $0.id == preferred } ? preferred : nil; scrollID = nil
        // #3307: with the chosen-source restriction on, the chosen source is the whole search and the others are
        // never asked, so a long list of them answers in the time of one. A chosen source that isn't in this
        // subscription leaves every source in.
        sites = Self.restricted(sites, to: selectedSource)
        // The order the run asks in, worked out here and handed to it: `run` used to arrange the
        // same sources again, and scan the subscription for the failing ones a further time.
        let arranged: [Site]
        // #4925: a limited search asks the first sources in the order it asks them; the others wait for the viewer.
        if let limits {
            let queue = Self.askingOrder(arrange(sites, config: config, failing: failing), ownOrder: order?.enabled == true)
            let split = limits.split(queue, keeping: keeping)
            sites = split.asked; leftOut = split.leftOut
            arranged = arrange(sites, config: config, failing: failing)
        } else {
            leftOut = []
            arranged = arrange(sites, config: config, failing: failing)
        }
        asking = Set(sites.map(\.key))
        rankingSubscription = config
        rankSources(eligible, config: config, failing: failing)
        total = sites.count
        // The same words within ten minutes (#4226): the answers come from disk, through the same memory window.
        if let store, let hit = store.reusable(owner: owner, keyword: value, identity: identity),
           hit.answers.count == total, Set(hit.answers.map(\.source)) == asking {
            let byID = Dictionary(sites.map { ($0.id, $0) }) { first, _ in first }
            storeRun = hit.run; store.resume(owner: owner, run: hit.run)
            for answer in hit.answers {
                guard let site = byID[answer.source] else { continue }
                // Only the first page comes back, and later pages the earlier search spilled are
                // dropped: paging starts over, and a second page read as part of the first would
                // leave the next loadMore nothing new to add, capping paging for this search.
                store.discardPages(run: hit.run, source: answer.source, after: 1)
                let page = answer.error == nil ? CatalogPage(videos: store.videos(run: hit.run, source: answer.source, through: 1), pageCount: answer.pageCount) : nil
                if let kept = retain(SearchSourceResult(site: site, page: page, error: answer.error), persist: false) { results.append(kept) }
                else { omittedSources.insert(answer.source) }
            }
            completed = results.count + omittedSources.count
            stopped = false
            trace("search-cache-hit")
            return
        }
        trace("search-run", "sites=\(sites.count) paused=\(paused.count) leftOut=\(leftOut.count)")
        beginRun(value, identity: identity)
        run(sites, config: config, prepared: PreparedRun(arranged: arranged, failing: failing))
    }

    private func rankSources(_ sites: [Site], config: Subscription, failing: Set<String>) {
        rank = Dictionary(arrange(sites, config: config, failing: failing).enumerated().map { ($1.id, $0) }) { first, _ in first }
        orderRevision = order?.revision ?? 0
    }

    /// Keep the sources of this search, including those still to answer. Only their first pages move;
    /// later pages stay in the order they came in (#4569).
    @discardableResult public func refreshSourceOrder(config: Subscription) -> Bool {
        guard let order, order.revision != orderRevision, !keyword.isEmpty,
              let rankingSubscription, rankingSubscription.origin == config.origin else { return false }
        let sites = rankingSubscription.sites.filter { rank[$0.id] != nil }
        rankSources(sites, config: rankingSubscription, failing: Self.failingIDs(rankingSubscription))
        return true
    }

    public func resume(config: Subscription, retryFailures: Bool = false) {
        guard !keyword.isEmpty, retryFailures || (!busy && completed < total) else {
            trace("resume-ignored", "retry=\(retryFailures)"); return
        }
        // #3522: a search of many sources runs for minutes, and Retry was disabled all that time, so it looked broken.
        // Retrying while sources are still answering stops this run; the next asks the failed sources and the rest.
        let interrupted = busy
        if interrupted { stop() }
        let finished = Set(results.map(\.id)).union(omittedSources)
        // A retry also asks the sources whose answers were left out for size: with the failures
        // removed, room may have freed up for them (#11621).
        let failed = Set(failures.map(\.id)).union(retryFailures ? omittedSources : [])
        // A retry also asks the sources paused for failing: the viewer asked for them.
        let held = Set(paused.map(\.id))
        // The sources a limited search left out stay out of a retry and a resumed search too (#4925).
        let skipped = Set(leftOut.map(\.id))
        let sites = Self.restricted(Self.eligible(config.sites, jarURL: config.spiderURL, excluding: excluded).filter {
            !skipped.contains($0.id) && (retryFailures ? failed.contains($0.id) || held.contains($0.id) || (interrupted && !finished.contains($0.id))
                : !finished.contains($0.id) && !held.contains($0.id))
        }, to: selectedSource)
        if retryFailures {
            // The removed failures give their disk room back too, or every retry counts them again
            // until the disk allowance refuses answers that would have fit (#11621). Only the
            // sources this retry actually asks leave `omittedSources`; the rest stay counted.
            for result in results where failed.contains(result.id) {
                diskBudget.release(SearchPayloadBudget.cost(result))
            }
            results.removeAll { failed.contains($0.id) }
            let reasked = omittedSources.intersection(sites.map(\.id))
            omittedSources.subtract(reasked)
            if !reasked.isEmpty, spilled.isEmpty { resultLimitMessage = nil }
            completed = results.count + omittedSources.count
            rebuildPayloadBudget()
            paused = []
        }
        // The total is what already answered plus what this resume will actually ask. A source
        // removed or no longer eligible while the search was paused, or left out by the
        // chosen-source restriction, is never asked; counting it left progress short of 100%
        // for good, and the answers were never cached for a repeated search.
        total = completed + sites.count
        asking.formUnion(sites.map(\.key))
        trace("resume", "sites=\(sites.count) retry=\(retryFailures)")
        run(sites, config: config, prepared: prepare(sites, config: config), deadline: retryFailures ? nil : .global)
    }

    /// The viewer asked for the sources a limited search left out (#4925): they are asked now, each with the same time
    /// to answer, and count toward this search's progress like the rest.
    public func askLeftOut(config: Subscription) {
        guard !leftOut.isEmpty, !keyword.isEmpty, !busy, !suspended,
              subscriptionID == "\(config.origin)|\(config.importedAt.timeIntervalSince1970)" else { return }
        let sites = leftOut
        leftOut = []
        total += sites.count
        asking.formUnion(sites.map(\.key))
        run(sites, config: config, prepared: prepare(sites, config: config))
        // The search isn't done any more: a page that waits for every answer (`DiscoverSources`) learns it now.
        onProgress?()
    }

    /// The order a search asks its sources: the viewer's own order as it is, top first; otherwise sources already
    /// running first (`warm`), and built-in sources before the rest, keeping that order within each.
    static func askingOrder(_ arranged: [Site], warm: Set<String> = [], ownOrder: Bool) -> [Site] {
        guard !ownOrder else { return arranged }
        var running: [Site] = [], rest: [Site] = []
        for site in arranged { if warm.contains(site.key) { running.append(site) } else { rest.append(site) } }
        return (running + rest).enumerated()
            .sorted { ($0.element.isBuiltIn ? 0 : 1, $0.offset) < ($1.element.isBuiltIn ? 0 : 1, $1.offset) }.map(\.element)
    }

    /// `sites` with the ones in `cutOff` after the rest, in `cutOff`'s order.
    nonisolated static func cutOffLast(_ sites: [Site], _ cutOff: [String]) -> [Site] {
        guard !cutOff.isEmpty else { return sites }
        let place = Dictionary(cutOff.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var kept: [Site] = [], held: [Site] = []
        for site in sites { if place[site.id] == nil { kept.append(site) } else { held.append(site) } }
        return kept + held.sorted { place[$0.id]! < place[$1.id]! }
    }

    /// What a run asks, and in what order, worked out by whoever starts it (`search` has most of it
    /// already): the sources arranged, and the failing ones among the subscription.
    private struct PreparedRun {
        let arranged: [Site]
        let failing: Set<String>
    }

    private func prepare(_ sites: [Site], config: Subscription) -> PreparedRun {
        let failing = Self.failingIDs(config)
        return PreparedRun(arranged: arrange(sites, config: config, failing: failing), failing: failing)
    }

    /// `deadline`: the per-source time for this run when `limits` is nil. A fresh search uses
    /// `SearchLimits.global`; a retry of the failures uses none, so a source cut off for slowness gets its full
    /// time when the viewer asks again. With `limits` set (Discover) its own time always applies.
    private func run(_ sites: [Site], config: Subscription, prepared: PreparedRun, deadline: SearchLimits? = .global) {
        let token = generation
        let keyword = keyword
        stopped = false; busy = !sites.isEmpty
        trace("run", "sites=\(sites.count)")
        guard busy else { return }
        runStart = (Date(), completed)
        task = Task {
            // Already-running sources first, then `SourceStrategy` order (runtime, channel, subscription).
            var warm = Set<String>()
            #if os(macOS)
            warm = await LocalJarHost.shared.reusableSourceKeys()
            #endif
            // Built-in sources answer first: they are quick and the ones most often filtered to.
            // The viewer's own order is asked as it is, top first.
            // Sources that keep failing go last, warm or not, so they never hold up the rest.
            let preferred = Self.askingOrder(prepared.arranged, warm: warm, ownOrder: self.order?.enabled == true)
            var sound: [Site] = [], failing: [Site] = []
            for site in preferred { if prepared.failing.contains(site.id) { failing.append(site) } else { sound.append(site) } }
            let ordered = Self.cutOffLast(sound + failing, self.cutOff)
            guard self.generation == token else { self.trace("run-abandoned", "before-asking"); return }
            self.waitingSources = ordered
            await GlobalSearch.search(sites: ordered, origin: config.origin, jarURL: config.spiderURL, query: keyword, http: self.http,
                                      limits: self.limits ?? deadline, prechecked: true, onStart: { site in
                await self.started(site, token: token)
            }) { result in
                await self.receive(result, token: token)
            }
            guard self.generation == token else { self.trace("run-abandoned", "after-asking"); return }
            self.applyPending()
            self.busy = false; self.task = nil; self.activeSources = []; self.waitingSources = []
            self.trace("run-end")
            if self.completed == self.total {
                self.cacheResults(keyword)
            }
            // The last answer's call came while the search still counted as running.
            if !self.leftOut.isEmpty { self.onProgress?() }
        }
    }

    /// `SourceStrategy` order, or the viewer's own while it is on (sources it doesn't list yet follow).
    private func arrange(_ sites: [Site], config: Subscription, failing: Set<String>) -> [Site] {
        let automatic = SourceStrategy.arrange(sites, where: { _ in true }, failing: { failing.contains($0.id) })
        guard let order, order.enabled else { return automatic }
        return order.arrange(automatic, origin: config.origin)
    }

    /// Sources in a `SourceHealth` cooldown, by id. Search leaves them out; when a retry asks them,
    /// they go after the others (and are listed after them unless the viewer's own order is on).
    /// One scan of the subscription, shared by everything a search start works out.
    private static func failingIDs(_ config: Subscription) -> Set<String> {
        let now = Date()
        var down = Set<String>()
        for site in config.sites where SourceHealth.shared.paused(site, origin: config.origin, now: now) {
            down.insert(site.id)
        }
        return down
    }

    private func rebuildPayloadBudget() {
        payloadBudget = SearchPayloadBudget()
        for result in results { _ = payloadBudget.reserve(SearchPayloadBudget.cost(result)) }
        for batch in batches { _ = payloadBudget.reserve(SearchPayloadBudget.cost(batch.videos)) }
    }

    /// The answer as this search keeps it: whole while it fits the memory window; past it, its cards go to disk and
    /// the answer keeps only its page count (`spilled`); an answer too large even for a window of its own, or once
    /// the disk allowance is used up too, is kept as a failure. `persist`: also streamed to disk, as every first
    /// page is (not when it was read from there).
    func retain(_ result: SearchSourceResult, persist: Bool = true) -> SearchSourceResult? {
        var page = result.page.map(SearchPayloadBudget.trimmed)
        if let videos = page?.videos {
            // One card per id, as `videos(for:)` lists them: the counts of cards on disk are counted the same way.
            var seen = Set<String>()
            let unique = videos.filter { seen.insert($0.id).inserted }
            if unique.count < videos.count { page = CatalogPage(videos: unique, pageCount: page?.pageCount ?? 1) }
        }
        let trimmed = SearchSourceResult(site: result.site, page: page, error: result.error)
        let cost = SearchPayloadBudget.cost(trimmed)
        if page?.videos.isEmpty ?? true ? payloadBudget.reserve(cost) : reserveCards(cost) {
            if persist { write(trimmed, cost: cost) }
            return trimmed
        }
        resultLimitMessage = SearchPayloadBudget.message
        if let page, !page.videos.isEmpty, cost.bytes <= payloadBudget.maximumBytes, cost.items <= payloadBudget.maximumItems {
            let kept = SearchSourceResult(site: result.site, page: CatalogPage(videos: [], pageCount: page.pageCount), error: nil)
            let keptCost = SearchPayloadBudget.cost(kept)
            if storeRun != nil, payloadBudget.reserve(keptCost) {
                if !persist || diskBudget.reserve(cost) {
                    spilled[result.id] = (1, page.videos.count)
                    if persist { write(trimmed, cost: cost) }
                    return kept
                }
                payloadBudget.release(keptCost)
            }
        }
        // An error retains its Site too. It needs its own successful reservation; never smuggle an
        // oversized source configuration (or another result after the item cap) into the failure list.
        let failure = SearchSourceResult(site: result.site, page: nil, error: SearchPayloadBudget.message)
        return payloadBudget.reserve(SearchPayloadBudget.cost(failure)) ? failure : nil
    }

    /// With a run on disk, cards leave room in the window for the entries of sources whose cards go there.
    private func reserveCards(_ cost: SearchPayloadBudget.Cost) -> Bool {
        storeRun == nil ? payloadBudget.reserve(cost) : payloadBudget.reserveCards(cost)
    }

    /// Starts this search's run on disk; the owner's runs a repeated search can no longer use are deleted.
    func beginRun(_ keyword: String, identity: String) {
        storeRun = store?.begin(owner: owner, keyword: keyword, identity: identity)
    }

    /// A search every source answered, all of it on disk, answers the same words again for ten minutes (#4226).
    private func cacheResults(_ keyword: String) {
        guard resultLimitMessage == nil, omittedSources.isEmpty, persisted, let storeRun else { return }
        store?.finish(run: storeRun)
    }

    /// Streams a first page (or an error) to disk, in the order answers arrive.
    private func write(_ result: SearchSourceResult, cost: SearchPayloadBudget.Cost) {
        guard let store, let storeRun else { return }
        // Cards already in memory count against the disk allowance too; past it the search is no longer whole there.
        guard spilled[result.id] != nil || diskBudget.reserve(cost) else { persisted = false; return }
        store.append(run: storeRun, source: result.id, page: 1, videos: result.page?.videos ?? [],
                     answer: (completed, result.error, result.page?.pageCount ?? 1))
    }

    /// Puts a later page of a source on disk instead of in memory; false when the disk allowance is used up.
    private func spill(_ source: String, page: Int, videos: [Video], cost: SearchPayloadBudget.Cost) -> Bool {
        guard let store, let storeRun, diskBudget.reserve(cost) else { return false }
        store.append(run: storeRun, source: source, page: page, videos: videos)
        let place = spilled[source]
        spilled[source] = (place?.from ?? page, (place?.count ?? 0) + videos.count)
        diskCards.removeAll { $0.source == source }
        return true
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
            // A page that reads each answer once gets all of it, even when its cards wait on disk.
            onResult?(complete(result))
        } else {
            omittedSources.insert(result.id)
        }
        if generation == token { onProgress?() }
    }
}


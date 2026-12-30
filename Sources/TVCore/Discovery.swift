import Foundation

extension Site {
    public var searchable: Bool { (raw["searchable"]?.int ?? 1) == 1 }
    /// TVBox's `hide: 1` keeps a search-only source out of the source lists.
    public var hidden: Bool { raw["hide"]?.int == 1 }
    /// TVBox's `style`, `{"type": "rect", "ratio": 1.597}`: the shape the source asks its covers to have, width over
    /// height. Most sources send none, and their covers stay 2:3 posters.
    public var coverRatio: Double? { CoverShape.ratio(style: raw["style"]) }
    /// The source's covers are wider than tall (#3220): rows and grids show them as landscape cards.
    public var landscapeCovers: Bool { (coverRatio ?? 0) > 1 }
    /// Whether a Watch Now row of this source draws landscape cards (#10365, #10342): what the source says,
    /// Cover Shape › Landscape, or Bilibili's videos, whose covers are 16:9 stills — its own page already
    /// tiles those (`showsBilibiliTiles`), while its anime and films keep posters, so the first title decides.
    public func watchNowLandscapeCovers(firstVideoID: String?, choice: CoverShapePreference = .current()) -> Bool {
        landscapeCovers || choice == .landscape
            || (isBilibili && firstVideoID.map { BilibiliAPI.isVideo($0) } == true)
    }
    /// Answered by the embedded Node (CatPawOpen) on iPhone, iPad and Apple TV, as `CatalogClient` routes it.
    var runsOnNode: Bool {
        isCatPawOpen && runtime == .javascript && !native && !isCloudFiles && !isTelegram && !runsInProcess && liteScript == nil
    }
    public func canBrowse(jarURL: URL?) -> Bool {
        // Cloud Files and Telegram channels are answered by the app itself, not by a spider.
        if isCloudFiles || isTelegram { return true }
        let jarURL = spider(or: jarURL)
        if native { return true }
        if runsLitePort { return true }
        #if os(macOS)
        let hasPlugin = jarURL != nil || raw["jar"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        switch runtime {
        case .javascript, .python: return LocalJarHost.available(runtime)
        case .jar: return hasPlugin && EmbeddedJarHost.available
        case .api, .unsupported: return false
        }
        #elseif os(iOS) || os(tvOS)
        if runtime == .javascript { return ScriptRuntime.available }
        if runtime == .python { return EmbeddedPythonHost.available }
        return runtime == .jar && EmbeddedJarHost.available && (jarURL != nil || raw["jar"]?.string?.isEmpty == false)
        #else
        return false
        #endif
    }
}

/// One later page of a source's search results.
public struct SearchBatch: Identifiable, Sendable {
    public let source: String
    public let page: Int
    public let videos: [Video]
    public var id: String { "\(source)#\(page)" }
}

public struct SearchSourceResult: Identifiable, Sendable {
    public let site: Site
    public let page: CatalogPage?
    public let error: String?
    public var id: String { site.id }
}

/// A search's failed answers under what went wrong, the most common reason first and, between reasons as common, the
/// one met first. Unavailable Sources on the TV lists them this way: dozens of sources timing out read as one reason
/// rather than the same line under every name.
public struct SearchFailureGroup: Identifiable, Sendable {
    public let reason: String
    public let results: [SearchSourceResult]
    public var id: String { reason }

    public static func make(_ answers: [SearchSourceResult]) -> [SearchFailureGroup] {
        var reasons: [String] = []
        var members: [String: [SearchSourceResult]] = [:]
        for answer in answers {
            guard let error = answer.error else { continue }
            let reason = error.trimmingCharacters(in: .whitespacesAndNewlines)
            if members[reason] == nil { reasons.append(reason) }
            members[reason, default: []].append(answer)
        }
        return reasons.enumerated()
            .sorted { a, b in
                let (x, y) = (members[a.element, default: []].count, members[b.element, default: []].count)
                return x != y ? x > y : a.offset < b.offset
            }
            .map { SearchFailureGroup(reason: $0.element, results: members[$0.element, default: []]) }
    }
}

/// One source currently executing a global search, regardless of runtime or subscription.
public struct SearchSourceActivity: Identifiable, Sendable {
    public let site: Site
    public let started: Date
    public var id: String { site.id }
}

public enum GlobalSearch {
    /// How many sources the app answers itself (CMS APIs) are asked at once. Each is one small web request that waits on
    /// its site: at 4, a few dead sites held the whole lane until they timed out, so a long list of them ran quickly to
    /// about 60% and then crawled (#8582).
    public static let apiWidth = 12

    /// Searches each source once and publishes each answer as it comes. `concurrency` is the width of the lane of
    /// sources the app answers itself; plugin runtimes use `SearchWidths`. `limits`: each source has
    /// `perSource` to answer (#4925, Discover's title page); nil, as long as it takes.
    /// `prechecked`: `sites` already passed `SearchModel.eligible` (searchable, browsable, each id
    /// once), as `SearchModel`'s run hands them over; checking again walked every source — and
    /// `canBrowse` with it — at the start of every search. Callers with a raw subscription leave it off.
    public static func search(sites: [Site], origin: URL, jarURL: URL?, query: String,
                              http: HTTPClient = HTTPClient(), concurrency: Int = apiWidth, limits: SearchLimits? = nil,
                              prechecked: Bool = false,
                              onStart: @escaping @Sendable (Site) async -> Void = { _ in },
                              onResult: @escaping @Sendable (SearchSourceResult) async -> Void) async {
        // #1364: sources match against simplified-Chinese catalogues, so a Traditional keyword misses titles they
        // would have returned. Convert here, not in SearchModel, whose value also fills the search field and the
        // history; later pages (`loadMore`) use the same keyword.
        let keyword = SearchModel.sourceKeyword(query)
        guard !keyword.isEmpty else { return }
        // While the search runs, Cloudflare checks its sources trigger stay out of sight (#8126): they pass
        // silently or that source fails this search, instead of each site's human check coming forward in turn.
        await CloudflareRelay.shared.searchBegan()
        let eligible: [Site]
        if prechecked {
            eligible = sites
        } else {
            var seen = Set<String>()
            eligible = sites.filter { $0.searchable && $0.canBrowse(jarURL: jarURL) && seen.insert($0.id).inserted }
        }
        let began = ContinuousClock.now
        Diagnostics.shared.record(.info, "search", "begin sources=\(eligible.count) plugins=\(eligible.lazy.filter { !$0.native }.count) skipped=\(sites.count - eligible.count)")
        defer { Diagnostics.shared.record(.info, "search", "end elapsed=\(began.duration(to: .now)) cancelled=\(Task.isCancelled)") }
        #if os(iOS) || os(tvOS) || os(macOS)
        // Each runtime has its own lane, so slow JVM searches never hold up the cheaper sources. Each lane's width is
        // the viewer's to set (`SearchWidths`): script sources wait on their sites, not the CPU, and ask 20 at a time;
        // the plugin JVM runs at most the Java width of plugin searches and turns away callers beyond a short queue.
        let python = SearchWidths.width(.python), javascript = SearchWidths.width(.javascript)
        let nodeWidth = SearchWidths.width(.node), java = SearchWidths.width(.java)
        Diagnostics.shared.record(.debug, "search", "widths python=\(python) javascript=\(javascript) node=\(nodeWidth) java=\(java)")
        // The lanes, in one pass: five filters each walked every source before the first was asked.
        // A source can sit in two lanes as before (a native one whose runtime is a script's), so each
        // lane is filled on its own test, in the order given.
        var jar: [Site] = [], node: [Site] = [], pythonSites: [Site] = [], script: [Site] = [], native: [Site] = []
        for site in eligible {
            if site.preferredRuntime == .jar { jar.append(site) }
            // CatPawOpen sources answer from Node, whose calls wait on the sites: a lane of their own (#3788).
            if site.runsOnNode { node.append(site) }
            else if site.preferredRuntime == .javascript { script.append(site) }
            if site.preferredRuntime == .python { pythonSites.append(site) }
            if site.native { native.append(site) }
        }
        async let plugins: Void = run(jar, concurrency: java, origin: origin, jarURL: jarURL,
                                      keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        async let catPaw: Void = run(node, concurrency: nodeWidth, origin: origin, jarURL: jarURL,
                                     keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        async let pythons: Void = run(pythonSites, concurrency: python,
                                      origin: origin, jarURL: jarURL, keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        async let scripts: Void = run(script, concurrency: javascript,
                                      origin: origin, jarURL: jarURL, keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        await run(native, concurrency: concurrency, origin: origin, jarURL: jarURL,
                  keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        await scripts
        await pythons
        await catPaw
        await plugins
        #else
        await run(eligible, concurrency: concurrency, origin: origin, jarURL: jarURL, keyword: keyword, http: http, limits: limits, onStart: onStart, onResult: onResult)
        #endif
        await CloudflareRelay.shared.searchEnded()
    }

    private static func run(_ eligible: [Site], concurrency: Int, origin: URL, jarURL: URL?, keyword: String, http: HTTPClient,
                            limits: SearchLimits? = nil,
                            onStart: @escaping @Sendable (Site) async -> Void,
                            onResult: @escaping @Sendable (SearchSourceResult) async -> Void) async {
        guard !eligible.isEmpty else { return }
        await withTaskGroup(of: SearchSourceResult.self) { group in
            var iterator = eligible.makeIterator()
            func enqueue(_ site: Site) {
                group.addTask {
                    let started = ContinuousClock.now
                    do {
                        try Task.checkCancellation()
                        await onStart(site)
                        let ask: @Sendable () async throws -> CatalogPage = {
                            try await CatalogClient(site: site, origin: origin, http: http, jarURL: jarURL)
                                .list(category: nil, query: keyword, page: 1)
                        }
                        // With a time limit, a source that hasn't answered by then is cancelled and reported as
                        // not answering in time; the lane moves on to the next source (#4925).
                        let page: CatalogPage
                        if let limit = limits?.deadline(for: site) {
                            page = try await SearchDeadline.run(within: limit, ask)
                        } else {
                            page = try await ask()
                        }
                        Diagnostics.shared.record(.debug, "search", "source=\(site.key) ok videos=\(page.videos.count) elapsed=\(started.duration(to: .now))")
                        return SearchSourceResult(site: site, page: page, error: nil)
                    } catch {
                        // localizedDescription hides the error type; keep the full value for diagnosis.
                        Diagnostics.shared.record(.warning, "search", "source=\(site.key) native=\(site.native) failed elapsed=\(started.duration(to: .now)) error=\(String(reflecting: error))")
                        return SearchSourceResult(site: site, page: nil, error: error.localizedDescription)
                    }
                }
            }
            for _ in 0..<min(max(1, concurrency), eligible.count) {
                if let site = iterator.next() { enqueue(site) }
            }
            for await result in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                await onResult(result)
                if let site = iterator.next() { enqueue(site) }
            }
        }
    }
}

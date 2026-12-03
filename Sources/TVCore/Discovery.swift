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

/// One source currently executing a global search, regardless of runtime or subscription.
public struct SearchSourceActivity: Identifiable, Sendable {
    public let site: Site
    public let started: Date
    public var id: String { site.id }
}

public enum GlobalSearch {
    /// Limit simultaneous plugin processes, across all lanes, and publish each source independently.
    /// `concurrency` is the total in flight, not per lane (#2866): without the shared gate below,
    /// the four lanes each ran their own width at once — native 4 + scripts 4 + Node 8 + JAR 5 = 21.
    public static func search(sites: [Site], origin: URL, jarURL: URL?, query: String,
                              http: HTTPClient = HTTPClient(), concurrency: Int = 4,
                              onStart: @escaping @Sendable (Site) async -> Void = { _ in },
                              onResult: @escaping @Sendable (SearchSourceResult) async -> Void) async {
        // #1364: sources match against simplified-Chinese catalogues, so a Traditional keyword misses titles they
        // would have returned. Convert here, not in SearchModel, whose value also fills the search field and the
        // history; later pages (`loadMore`) use the same keyword.
        let keyword = SearchModel.sourceKeyword(query)
        guard !keyword.isEmpty else { return }
        var seen = Set<String>()
        let eligible = sites.filter { $0.searchable && $0.canBrowse(jarURL: jarURL) && seen.insert($0.id).inserted }
        let began = ContinuousClock.now
        Diagnostics.shared.record(.info, "search", "begin sources=\(eligible.count) plugins=\(eligible.filter { !$0.native }.count) skipped=\(sites.count - eligible.count)")
        defer { Diagnostics.shared.record(.info, "search", "end elapsed=\(began.duration(to: .now)) cancelled=\(Task.isCancelled)") }
        #if os(iOS) || os(tvOS) || os(macOS)
        // Each runtime has its own lane, so slow JVM searches never hold up the cheaper sources.
        // The plugin JVM runs at most `searchWidth` plugin searches and turns away callers
        // beyond a short queue, so JAR sources never exceed that width.
        // The lanes share one gate (#2866): the widths above are per-lane ceilings, and the
        // documented `concurrency` is the total in flight. That trades away the Node lane's
        // wider berth (#3788) — a slow lane can now hold every permit — for the promised cap.
        let gate = SearchGate(limit: concurrency)
        async let plugins: Void = run(eligible.filter { $0.preferredRuntime == .jar }, concurrency: EmbeddedJarHost.searchWidth, gate: gate, origin: origin, jarURL: jarURL,
                                      keyword: keyword, http: http, onStart: onStart, onResult: onResult)
        // CatPawOpen sources answer from Node, whose calls wait on the sites, not the CPU: four at a time left a
        // subscription of 100-200 of them searching for a minute or more (#3788). They get a wider lane of their own.
        #if os(iOS) || os(tvOS)
        let node = eligible.filter { $0.runsOnNode }
        #else
        let node: [Site] = []
        #endif
        let onNode = Set(node.map(\.id))
        async let catPaw: Void = run(node, concurrency: max(concurrency, nodeSearchWidth), gate: gate, origin: origin, jarURL: jarURL,
                                     keyword: keyword, http: http, onStart: onStart, onResult: onResult)
        async let scripts: Void = run(eligible.filter { ($0.preferredRuntime == .javascript || $0.preferredRuntime == .python) && !onNode.contains($0.id) }, concurrency: concurrency,
                                      gate: gate, origin: origin, jarURL: jarURL, keyword: keyword, http: http, onStart: onStart, onResult: onResult)
        await run(eligible.filter(\.native), concurrency: concurrency, gate: gate, origin: origin, jarURL: jarURL,
                  keyword: keyword, http: http, onStart: onStart, onResult: onResult)
        await scripts
        await catPaw
        await plugins
        #else
        await run(eligible, concurrency: concurrency, origin: origin, jarURL: jarURL, keyword: keyword, http: http, onStart: onStart, onResult: onResult)
        #endif
    }

    /// CatPawOpen searches at once. Node runs each bundle in one worker that waits on the sites' answers, so more calls
    /// cost little; each goes to a different source's site. Devices under 3 GB keep the old four.
    static let nodeSearchWidth: Int = {
        #if DEBUG
        // `-qaNodeSearchWidth <n>` compares widths on the same build.
        let forced = UserDefaults.standard.integer(forKey: "qaNodeSearchWidth")
        if forced > 0 { return forced }
        #endif
        return ProcessInfo.processInfo.physicalMemory >= 3 << 30 ? 8 : 4
    }()

    private static func run(_ eligible: [Site], concurrency: Int, gate: SearchGate? = nil, origin: URL, jarURL: URL?, keyword: String, http: HTTPClient,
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
                        let page = try await list(site: site, origin: origin, jarURL: jarURL, keyword: keyword, http: http, gate: gate)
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

    /// One source's search, holding a permit from the shared gate while it runs (#2866).
    private static func list(site: Site, origin: URL, jarURL: URL?, keyword: String, http: HTTPClient, gate: SearchGate?) async throws -> CatalogPage {
        guard let gate else {
            return try await CatalogClient(site: site, origin: origin, http: http, jarURL: jarURL).list(category: nil, query: keyword, page: 1)
        }
        try await gate.acquire()
        do {
            let page = try await CatalogClient(site: site, origin: origin, http: http, jarURL: jarURL).list(category: nil, query: keyword, page: 1)
            await gate.release()
            return page
        } catch {
            await gate.release()
            throw error
        }
    }
}

/// The permits behind GlobalSearch's documented concurrency cap (#2866): one FIFO gate shared by
/// all four lanes, so the total in flight never passes `concurrency` however wide each lane is.
/// A cancelled waiter leaves the queue instead of waiting for a permit nobody will give it.
private actor SearchGate {
    private var permits: Int
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) { permits = max(1, limit) }

    func acquire() async throws {
        if permits > 0 { permits -= 1; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                waiters.append((id: id, continuation: continuation))
                // Cancelled before the queue took us: the handler above already ran and found
                // nothing, so leave at once instead of waiting for a permit.
                if Task.isCancelled {
                    waiters.removeAll { $0.id == id }
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            Task { await self.remove(id: id) }
        }
    }

    private func remove(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    func release() {
        if !waiters.isEmpty { waiters.removeFirst().continuation.resume() }
        else { permits += 1 }
    }
}

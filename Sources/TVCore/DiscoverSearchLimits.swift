import Foundation

/// How far a search goes on its own (#4925). Discover's title page used to ask every source of the subscription and
/// wait for the slowest: with a long list that took minutes, while the titles it opens are popular ones the first
/// sources asked already have. With limits it asks the first sources only, in the order a search asks them (the
/// viewer's own Source Order when it is on), and gives each a set time to answer. The sources left out are one tap
/// away, on the page or in Global Search, which asks every source with a longer limit of its own (`global`).
public struct SearchLimits: Equatable, Sendable {
    /// Sources asked at most; the rest wait for the viewer to ask for them.
    public let sources: Int
    /// How long one source has to answer before the search stops waiting for it.
    public let perSource: Duration

    public init(sources: Int, perSource: Duration) {
        self.sources = max(1, sources)
        self.perSource = perSource > .zero ? perSource : .seconds(1)
    }

    /// Discover's title page: the first 30 sources, 20 seconds each (#4925).
    public static let discover = SearchLimits(sources: 30, perSource: .seconds(20))

    /// Global Search asks every source, but each now has this long to answer. With no limit at all a lane's
    /// places were held by its slowest sources until their own runtimes gave up — minutes for a script source —
    /// and every source queued behind them waited too, so a search ran to about 90% and then crawled. A source
    /// cut off here is reported as not answering in time, like Discover's, and Retry asks it again with no limit
    /// (`SearchModel`), so a source that is merely slow is one tap from its full time. Sixty seconds is the
    /// request timeout a source's own web requests already live under; a cold Java runtime keeps its allowance
    /// (`deadline(for:)`). Only the per-source time is read for this one: `sources` is every source there is.
    public static let global = SearchLimits(sources: Int.max, perSource: .seconds(60))

    /// The sources asked and the ones left out, both in the order given. `keeping` (the source a title last played
    /// from, #4726) is asked wherever it comes in the order and takes one of the places, so the page can still open on
    /// it; the remaining places go to the first of the others. Each source is counted once.
    public func split(_ ordered: [Site], keeping: Set<String> = []) -> (asked: [Site], leftOut: [Site]) {
        var seen = Set<String>()
        let unique = ordered.filter { seen.insert($0.id).inserted }
        guard unique.count > sources else { return (unique, []) }
        let kept = unique.filter { keeping.contains($0.id) }.prefix(sources).map(\.id)
        var chosen = Set(kept)
        for site in unique where chosen.count < sources && !keeping.contains(site.id) { chosen.insert(site.id) }
        return (unique.filter { chosen.contains($0.id) }, unique.filter { !chosen.contains($0.id) })
    }

    /// The time `site` is given, or nil for none. A plugin source's first search on a cold Java runtime also starts
    /// the runtime, which can take minutes and is not the source being slow: until the runtime has answered once,
    /// plugin sources keep the runtime's own allowance (`SerializedPluginWorker`).
    public func deadline(for site: Site, javaReady: Bool = PluginPreparation.runtimeReady) -> Duration? {
        site.preferredRuntime == .jar && !javaReady ? nil : perSource
    }
}

/// A source's answer, or `Expired` once the time is up (#4925). When the time is up the work is cancelled, and the call
/// returns once it has stopped: nothing is left running for a search that stopped waiting, and a lane's width stays
/// what the viewer set. A cancelled source is not a failing one (`SourceHealth` ignores cancellations).
public enum SearchDeadline {
    public struct Expired: LocalizedError, Equatable, Sendable {
        public let limit: Duration
        public init(limit: Duration) { self.limit = limit }
        /// Whole seconds, rounded up, so a limit under a second never reads as zero.
        public var seconds: Int {
            let parts = limit.components
            return max(1, Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
        }
        public var errorDescription: String? { L10n.text("No answer within %lld seconds.", seconds) }
    }

    private enum Outcome<Value: Sendable>: Sendable {
        case answer(Value)
        case expired
    }

    public static func run<Value: Sendable>(within limit: Duration,
                                            _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard limit > .zero else { throw Expired(limit: limit) }
        return try await withThrowingTaskGroup(of: Outcome<Value>.self) { group in
            group.addTask {
                let value = try await work()
                return .answer(value)
            }
            group.addTask {
                try await Task.sleep(for: limit)
                return .expired
            }
            // Whichever comes first decides. The other is cancelled here, and the group waits for it before returning.
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            switch first {
            case .answer(let value): return value
            case .expired: throw Expired(limit: limit)
            }
        }
    }
}

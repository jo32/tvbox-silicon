import Foundation

/// Checking a subscription before importing it (#3216): asks each source for its home page and reads each live
/// playlist once, so the viewer can import only what works — or everything. A source that answered or was only
/// skipped (offline, stopped) is kept; a source that failed or timed out is offered to be left out. Live playlists
/// that threw or listed no channels count as failed. When everything failed, `filtered` keeps the subscription as it
/// was, so an import never turns into an empty subscription.
public enum SubscriptionImportCheck {
    /// Sources asked at once by default; matches Check Sources.
    public static let defaultWidth = 3
    public typealias SiteProbe = @Sendable (Site) async -> SourceCheck.Outcome
    public typealias LiveProbe = @Sendable (LiveSource) async throws -> [Channel]

    /// One source's answer.
    public struct SiteResult: Equatable, Sendable, Identifiable {
        public let site: Site
        public let outcome: SourceCheck.Outcome
        public var id: String { site.id }
        public var isFailure: Bool { outcome.isFailure }
        public init(site: Site, outcome: SourceCheck.Outcome) {
            self.site = site; self.outcome = outcome
        }
    }

    /// One live playlist's answer: how many channels it listed, or why it failed.
    public struct LiveResult: Equatable, Sendable, Identifiable {
        public let source: LiveSource
        public let channels: Int
        public let failure: String?
        public var id: String { source.id }
        public var ok: Bool { failure == nil && channels > 0 }
        public init(source: LiveSource, channels: Int = 0, failure: String? = nil) {
            self.source = source; self.channels = channels; self.failure = failure
        }
    }

    /// What the check found, in the subscription's own order.
    public struct Report: Equatable, Sendable {
        public let sites: [SiteResult]
        public let lives: [LiveResult]

        public init(sites: [SiteResult], lives: [LiveResult]) {
            self.sites = sites; self.lives = lives
        }

        /// Sources that failed or timed out.
        public var failingSites: [Site] { sites.filter { $0.isFailure }.map(\.site) }
        /// Sources kept: the ones that answered, and the ones not asked (`skipped`).
        public var keptSites: [Site] { sites.filter { !$0.isFailure }.map(\.site) }
        public var skippedSites: [Site] {
            sites.filter { if case .skipped = $0.outcome { true } else { false } }.map(\.site)
        }
        /// Live playlists that threw or listed no channels.
        public var failingLives: [LiveSource] { lives.filter { !$0.ok }.map(\.source) }
        public var keptLives: [LiveSource] { lives.filter { $0.ok }.map(\.source) }
        public var hasFailures: Bool { !failingSites.isEmpty || !failingLives.isEmpty }
        /// How many items importing only the valid ones would keep.
        public var keptCount: Int { keptSites.count + keptLives.count }

        /// One line for a review screen or notice: how many sources and live playlists did not answer.
        public var summary: String {
            if failingSites.isEmpty && failingLives.isEmpty { return L10n.text("All sources responded") }
            if failingLives.isEmpty { return L10n.text("%lld sources not responding", failingSites.count) }
            if failingSites.isEmpty { return L10n.text("%lld live playlists not responding", failingLives.count) }
            return L10n.text("%lld sources and %lld live playlists not responding", failingSites.count, failingLives.count)
        }
    }

    /// The viewer's choice after a check that found failures: import only what answered, or everything.
    public enum Choice: Sendable {
        case validOnly
        case all
    }

    /// Checks every source and every live playlist of `subscription`. Site probes run `width` at a time through the
    /// Check Sources runner and the answers come back in the subscription's order; live playlists are read one after
    /// another. `.skipped` answers (offline, stopped) are not failures.
    public static func inspect(_ subscription: Subscription, width: Int = SubscriptionImportCheck.defaultWidth,
                               siteProbe: @escaping SiteProbe, liveProbe: @escaping LiveProbe) async -> Report {
        let box = ResultsBox()
        await SourceCheck.run(subscription.sites, width: width, probe: siteProbe) { site, outcome in
            box.append(SiteResult(site: site, outcome: outcome))
        }
        let order = Dictionary(subscription.sites.enumerated().map { ($0.element.id, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        let sites = box.results.sorted { (order[$0.site.id] ?? Int.max) < (order[$1.site.id] ?? Int.max) }
        var lives: [LiveResult] = []
        for source in subscription.lives {
            do {
                let channels = try await liveProbe(source)
                lives.append(LiveResult(source: source, channels: channels.count,
                                        failure: channels.isEmpty ? L10n.text("No channels found") : nil))
            } catch {
                lives.append(LiveResult(source: source, channels: 0,
                                        failure: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        return Report(sites: sites, lives: lives)
    }

    /// The subscription with only the items the check kept (answered or skipped sources, live playlists with
    /// channels), in the subscription's own order. Origin, import date, raw document and every kept item are left
    /// exactly as they were. If nothing would be left, the original subscription comes back unchanged.
    public static func filtered(_ subscription: Subscription, report: Report) -> Subscription {
        let keepSites = Set(report.keptSites.map(\.id))
        let keepLives = Set(report.keptLives.map(\.id))
        let sites = subscription.sites.filter { keepSites.contains($0.id) }
        let lives = subscription.lives.filter { keepLives.contains($0.id) }
        guard !sites.isEmpty || !lives.isEmpty else { return subscription }
        guard sites.count != subscription.sites.count || lives.count != subscription.lives.count else { return subscription }
        return Subscription(origin: subscription.origin, importedAt: subscription.importedAt,
                            sites: sites, lives: lives, raw: subscription.raw)
    }

    /// The subscription to import for `choice`.
    public static func selected(_ subscription: Subscription, report: Report, choice: Choice) -> Subscription {
        switch choice {
        case .validOnly: return filtered(subscription, report: report)
        case .all: return subscription
        }
    }

    // MARK: Default probes

    /// Checks one source's home page the way Check Sources does (#3626), under `timeout`.
    public static func siteProbe(_ subscription: Subscription, timeout: Duration = .seconds(12)) -> SiteProbe {
        let origin = subscription.origin, jarURL = subscription.spiderURL
        return { site in
            let client = CatalogClient(site: site, origin: origin, jarURL: jarURL)
            return await SourceCheck.probe(timeout: timeout) { try await client.check() }
        }
    }

    /// Reads one live playlist; its channels are the answer.
    public static func liveProbe() -> LiveProbe {
        return { source in try await HTTPClient().playlist(source).channels }
    }

    /// Collects site answers from the MainActor report closure; the lock keeps Swift 6's concurrency checker happy.
    private final class ResultsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [SiteResult] = []
        func append(_ result: SiteResult) { lock.withLock { storage.append(result) } }
        var results: [SiteResult] { lock.withLock { storage } }
    }
}

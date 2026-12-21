import Foundation

/// Checking a subscription before importing it (#3216): asks each source for its home page and reads each live
/// playlist once, so the viewer can import only what works — or everything. A source that answered or was only
/// skipped (offline, stopped) is kept; a source that failed or timed out is offered to be left out. Live playlists
/// that threw or listed no channels count as failed.
///
/// The check is the viewer's to ask for (Add a Source › Check Before Importing, off by default), and nothing it
/// finds is dropped without them: a subscription with failures waits in `ReviewQueue` until the viewer picks Import
/// Valid Only, Import All or Cancel, and the pick is imported as it is. Imports the viewer didn't ask to check (files,
/// another device, links opened in the app) go in whole, as they did before the check existed.
public enum SubscriptionImportCheck {
    /// Sources asked at once by default; matches Check Sources.
    public static let defaultWidth = 3
    /// Add a Source › Check Before Importing (`UserDefaults`, a Bool). Unset is off: the check only runs when the
    /// viewer turned it on.
    public static let key = "checksSubscriptionsBeforeImport"
    /// Whether the viewer asked for the check. Off unless they turned it on.
    public static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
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

    /// The viewer's choice after a check that found failures: import only what answered, everything, or nothing.
    public enum Choice: Sendable {
        case validOnly
        case all
        case cancel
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
    /// exactly as they were. When nothing was kept, nothing is left: it is never the whole subscription again.
    public static func filtered(_ subscription: Subscription, report: Report) -> Subscription {
        let keepSites = Set(report.keptSites.map(\.id))
        let keepLives = Set(report.keptLives.map(\.id))
        let sites = subscription.sites.filter { keepSites.contains($0.id) }
        let lives = subscription.lives.filter { keepLives.contains($0.id) }
        guard sites.count != subscription.sites.count || lives.count != subscription.lives.count else { return subscription }
        return Subscription(origin: subscription.origin, importedAt: subscription.importedAt,
                            sites: sites, lives: lives, raw: subscription.raw)
    }

    /// Whether Import Valid Only has anything to import. When it is false the review offers Import All and Cancel only.
    public static func canImportValidOnly(_ report: Report) -> Bool { report.keptCount > 0 }

    /// What to import for `choice`, exactly as picked: Import All brings every item, Import Valid Only only the kept
    /// ones, and Cancel nothing. nil means nothing is imported: Cancel, or Import Valid Only when nothing answered.
    public static func selected(_ subscription: Subscription, report: Report, choice: Choice) -> Subscription? {
        switch choice {
        case .all: return subscription
        case .cancel: return nil
        case .validOnly: return canImportValidOnly(report) ? filtered(subscription, report: report) : nil
        }
    }

    /// Checked subscriptions waiting for the viewer's pick, in the order their links were added. Every held item is
    /// shown in turn: holding one never drops another, and the next comes up only when the current one is decided.
    public struct ReviewQueue<Item> {
        /// The one on screen.
        public private(set) var current: Item?
        /// The ones after it, in order.
        public private(set) var waiting: [Item] = []
        public init() {}
        public var isEmpty: Bool { current == nil && waiting.isEmpty }
        /// How many are held, the one on screen included.
        public var count: Int { (current == nil ? 0 : 1) + waiting.count }
        /// Holds `item` behind the ones already held. It is not shown until `show()` or the one before it is decided.
        public mutating func hold(_ item: Item) { waiting.append(item) }
        /// Shows the first held item when none is on screen yet.
        public mutating func show() {
            guard current == nil, !waiting.isEmpty else { return }
            current = waiting.removeFirst()
        }
        /// The viewer decided the one on screen: returns it and shows the next one.
        @discardableResult
        public mutating func decide() -> Item? {
            let decided = current
            current = nil
            show()
            return decided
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

extension SubscriptionImportCheck.ReviewQueue: Sendable where Item: Sendable {}

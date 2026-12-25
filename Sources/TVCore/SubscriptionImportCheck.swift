import Foundation
import Observation

/// Checking a subscription before importing it (#3216): asks each source for its home page and reads each live
/// playlist once, so the viewer can import only what was verified — or everything. Every item ends up in one of three
/// states (`Status`): verified (it answered), failed (it failed or timed out, or a live playlist listed no channels),
/// or not checked (it was never asked: offline, stopped, or the check was cancelled). Not checked is never counted as
/// verified.
///
/// The check is the viewer's to ask for (Add a Source › Check Before Importing, off by default), and nothing it
/// finds is dropped without them: a subscription with any failed or unchecked item waits in `ReviewQueue` until the
/// viewer picks Import Verified Only, Import All or Cancel, and the pick is imported as it is. Imports the viewer
/// didn't ask to check (files, another device, links opened in the app) go in whole, as they did before the check.
/// Where a subscription held by the check belongs (#3216): the page that asked for the check, and the profile it was
/// asked in.
public protocol HeldSubscriptionImport: Identifiable where ID == UUID {
    /// The page that asked for the check; only that page shows the review, and closing it drops the held ones.
    var presenter: UUID { get }
    /// The profile open when the viewer asked to import. It is imported only while that same opening of it lasts.
    var origin: SubscriptionImportCheck.Origin { get }
}

public enum SubscriptionImportCheck {
    /// Sources asked at once by default; matches Check Sources.
    public static let defaultWidth = 3
    /// Add a Source › Check Before Importing (`UserDefaults`, a Bool). Unset is off: the check only runs when the
    /// viewer turned it on.
    public static let key = "checksSubscriptionsBeforeImport"
    /// The symbol of both Check Before Importing switches (Add a Source, Add Subscription).
    public static let symbol = "checkmark.seal.fill"
    /// Whether the viewer asked for the check, in the defaults given. Off unless they turned it on.
    public static func isOn(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: key) }

    /// Who an import is for: the profile open when the viewer asked, and which opening of it (`generation` counts
    /// profile switches). Bound before the first wait of an import, so switching A → B → A while the download or the
    /// check waits is told apart from never switching.
    public struct Origin: Equatable, Sendable {
        public let profileID: String
        public let generation: Int
        public init(profileID: String, generation: Int) {
            self.profileID = profileID; self.generation = generation
        }
    }

    /// Runs one waiting step of an import for `origin` (downloading the address, the check) and returns its result
    /// only if the import still belongs there: the caller's task was not cancelled (its page closed) and `current()`
    /// is still `origin` (no profile switch, even one switched back). Otherwise nil, and the caller saves and holds
    /// nothing. A step is not started at all once the import no longer belongs, so no check starts after a cancel.
    @MainActor
    public static func owned<Value>(by origin: Origin, current: () -> Origin,
                                    _ step: @MainActor () async throws -> Value) async rethrows -> Value? {
        guard !Task.isCancelled, current() == origin else { return nil }
        let value = try await step()
        guard !Task.isCancelled, current() == origin else { return nil }
        return value
    }
    public typealias SiteProbe = @Sendable (Site) async -> SourceCheck.Outcome
    public typealias LiveProbe = @Sendable (LiveSource) async throws -> [Channel]

    /// What the check knows about one item. `unchecked` is not `verified`: nothing was asked, so nothing is known.
    public enum Status: Equatable, Sendable {
        /// It answered: a source's home page loaded, a live playlist listed channels.
        case verified
        /// It was asked and failed, timed out, or (a live playlist) listed no channels.
        case failed
        /// It was never asked: the device was offline, the plugin runtime stayed busy, or the check was cancelled.
        case unchecked
    }

    /// One source's answer.
    public struct SiteResult: Equatable, Sendable, Identifiable {
        public let site: Site
        public let outcome: SourceCheck.Outcome
        public var id: String { site.id }
        public var isFailure: Bool { outcome.isFailure }
        public var status: Status {
            switch outcome {
            case .working: .verified
            case .failed, .timedOut: .failed
            case .skipped: .unchecked
            }
        }
        public init(site: Site, outcome: SourceCheck.Outcome) {
            self.site = site; self.outcome = outcome
        }
    }

    /// One live playlist's answer: how many channels it listed, why it failed, or that it was never read.
    public struct LiveResult: Equatable, Sendable {
        public let source: LiveSource
        public let channels: Int
        public let failure: String?
        /// Not read: offline, or the check was cancelled first. Neither verified nor failed.
        public let unchecked: Bool
        public var ok: Bool { status == .verified }
        public var status: Status {
            if unchecked { return .unchecked }
            return failure == nil && channels > 0 ? .verified : .failed
        }
        public init(source: LiveSource, channels: Int = 0, failure: String? = nil, unchecked: Bool = false) {
            self.source = source; self.channels = channels; self.failure = failure; self.unchecked = unchecked
        }
    }

    /// What the check found, in the subscription's own order.
    public struct Report: Equatable, Sendable {
        public let sites: [SiteResult]
        public let lives: [LiveResult]

        public init(sites: [SiteResult], lives: [LiveResult]) {
            self.sites = sites; self.lives = lives
        }

        /// Sources that answered.
        public var verifiedSites: [Site] { sites.filter { $0.status == .verified }.map(\.site) }
        /// Sources that failed or timed out.
        public var failingSites: [Site] { sites.filter { $0.status == .failed }.map(\.site) }
        /// Sources never asked (offline, stopped, cancelled): not verified, and not failed either.
        public var uncheckedSites: [Site] { sites.filter { $0.status == .unchecked }.map(\.site) }
        /// Live playlists that listed channels.
        public var verifiedLives: [LiveSource] { lives.filter { $0.status == .verified }.map(\.source) }
        /// Live playlists that threw or listed no channels.
        public var failingLives: [LiveSource] { lives.filter { $0.status == .failed }.map(\.source) }
        /// Live playlists never read.
        public var uncheckedLives: [LiveSource] { lives.filter { $0.status == .unchecked }.map(\.source) }
        public var hasFailures: Bool { !failingSites.isEmpty || !failingLives.isEmpty }
        public var hasUnchecked: Bool { !uncheckedSites.isEmpty || !uncheckedLives.isEmpty }
        /// Whether the viewer has to choose: something failed or was not checked. Only a subscription where every
        /// item was verified goes in without asking.
        public var needsReview: Bool { hasFailures || hasUnchecked }
        /// How many items Import Verified Only would bring.
        public var verifiedCount: Int { verifiedSites.count + verifiedLives.count }
        public var failingCount: Int { failingSites.count + failingLives.count }
        public var uncheckedCount: Int { uncheckedSites.count + uncheckedLives.count }
        /// Every item, for Import All.
        public var totalCount: Int { sites.count + lives.count }

        /// One line for a review screen: how many sources and live playlists did not answer, and how many were not
        /// checked. Not checked is said apart from verified, never folded into it.
        public var summary: String {
            var lines: [String] = []
            if !failingSites.isEmpty || !failingLives.isEmpty {
                if failingLives.isEmpty { lines.append(L10n.text("%lld sources not responding", failingSites.count)) }
                else if failingSites.isEmpty { lines.append(L10n.text("%lld live playlists not responding", failingLives.count)) }
                else { lines.append(L10n.text("%lld sources and %lld live playlists not responding", failingSites.count, failingLives.count)) }
            }
            if hasUnchecked { lines.append(L10n.text("%lld not checked", uncheckedCount)) }
            lines.append(L10n.text("%lld verified", verifiedCount))
            return lines.joined(separator: " · ")
        }
    }

    /// The viewer's choice after a check that needs review: import only what was verified, everything, or nothing.
    public enum Choice: Sendable {
        case verifiedOnly
        case all
        case cancel
    }

    /// The longest a whole check may take. A long list of dead sources and playlists took many minutes, with the page
    /// saying only that it was importing (#9589).
    public static let limit: Duration = .seconds(120)

    /// Checks every source and every live playlist of `subscription`. Site probes run `width` at a time through the
    /// Check Sources runner and the answers come back in the subscription's order; the live playlists are read after
    /// them the same way, each given `liveTimeout`. `.skipped` answers (offline, stopped) are not failures. After
    /// `limit` nothing more is asked: what has no answer by then is not checked, and the viewer chooses.
    /// How many sources and live playlists have finished checking so far (#9594).
    public struct Progress: Equatable, Sendable {
        public var checked: Int
        public var total: Int
        public init(checked: Int, total: Int) { self.checked = checked; self.total = total }
    }

    public static func inspect(_ subscription: Subscription, width: Int = SubscriptionImportCheck.defaultWidth,
                               liveTimeout: Duration = .seconds(20), limit: Duration = SubscriptionImportCheck.limit,
                               siteProbe: @escaping SiteProbe, liveProbe: @escaping LiveProbe,
                               onProgress: (@Sendable (Progress) -> Void)? = nil) async -> Report {
        let work = Task { await ask(subscription, width: width, liveTimeout: liveTimeout, siteProbe: siteProbe, liveProbe: liveProbe, onProgress: onProgress) }
        let timer = Task {
            try await Task.sleep(for: limit)
            work.cancel()
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private static func ask(_ subscription: Subscription, width: Int, liveTimeout: Duration,
                            siteProbe: @escaping SiteProbe, liveProbe: @escaping LiveProbe,
                            onProgress: (@Sendable (Progress) -> Void)? = nil) async -> Report {
        let total = subscription.sites.count + subscription.lives.count
        let progress = ProgressBox()
        if total > 0 { onProgress?(Progress(checked: 0, total: total)) }
        let box = ResultsBox()
        await SourceCheck.run(subscription.sites, width: width, probe: siteProbe) { site, outcome in
            box.append(SiteResult(site: site, outcome: outcome))
            onProgress?(Progress(checked: progress.increment(), total: total))
        }
        // A cancelled run stops asking: the sources it never reached are listed as not checked, never dropped.
        let answered = Set(box.results.map(\.site.id))
        for site in subscription.sites where !answered.contains(site.id) { box.append(SiteResult(site: site, outcome: .skipped)) }
        let order = Dictionary(subscription.sites.enumerated().map { ($0.element.id, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        let sites = box.results.sorted { (order[$0.site.id] ?? Int.max) < (order[$1.site.id] ?? Int.max) }
        // By position: two live entries can share a name and an address (`filtered`).
        let answers = LivesBox(subscription.lives.map { LiveResult(source: $0, unchecked: true) })
        if !Task.isCancelled {
            await SourceCheck.run(Array(subscription.lives.enumerated()), width: width, probe: { item in
                await live(item.element, timeout: liveTimeout, probe: liveProbe)
            }, report: { item, result in
                answers.set(result, at: item.offset)
                onProgress?(Progress(checked: progress.increment(), total: total))
            })
        }
        let lives = answers.results
        return Report(sites: sites, lives: lives)
    }

    /// One live playlist's answer within `timeout`. Cancelled or offline says nothing about the playlist, as for a
    /// source (`SourceCheck.outcome(for:)`).
    private static func live(_ source: LiveSource, timeout: Duration, probe: @escaping LiveProbe) async -> LiveResult {
        let count = LivesBox([LiveResult(source: source)])
        let outcome = await SourceCheck.probe(timeout: timeout) {
            let channels = try await probe(source)
            count.set(LiveResult(source: source, channels: channels.count, failure: channels.isEmpty ? L10n.text("No channels found") : nil), at: 0)
        }
        switch outcome {
        case .working: return count.results[0]
        case .failed(let message): return LiveResult(source: source, failure: message)
        case .timedOut: return LiveResult(source: source, failure: URLError(.timedOut).localizedDescription)
        case .skipped: return LiveResult(source: source, unchecked: true)
        }
    }

    /// The subscription with only the items the check verified (sources that answered, live playlists with
    /// channels), in the subscription's own order. Not checked items are left out with the failed ones: they were not
    /// verified. Origin, import date, raw document and every kept item are left exactly as they were. When nothing
    /// was verified, nothing is left: it is never the whole subscription again.
    public static func filtered(_ subscription: Subscription, report: Report) -> Subscription {
        let keepSites = Set(report.verifiedSites.map(\.id))
        let sites = subscription.sites.filter { keepSites.contains($0.id) }
        // Two live entries can share a name and URL but use different credentials.
        let lives = zip(subscription.lives, report.lives).compactMap { $1.ok ? $0 : nil }
        guard sites.count != subscription.sites.count || lives.count != subscription.lives.count else { return subscription }
        return Subscription(origin: subscription.origin, importedAt: subscription.importedAt,
                            sites: sites, lives: lives, raw: subscription.raw)
    }

    /// Whether Import Verified Only has anything to import. When it is false the review offers Import All and Cancel.
    public static func canImportVerifiedOnly(_ report: Report) -> Bool { report.verifiedCount > 0 }

    /// What to import for `choice`, exactly as picked: Import All brings every item, Import Verified Only only the
    /// verified ones, and Cancel nothing. nil means nothing is imported: Cancel, or Import Verified Only when nothing
    /// was verified.
    public static func selected(_ subscription: Subscription, report: Report, choice: Choice) -> Subscription? {
        switch choice {
        case .all: return subscription
        case .cancel: return nil
        case .verifiedOnly: return canImportVerifiedOnly(report) ? filtered(subscription, report: report) : nil
        }
    }

    /// Where a held subscription belongs (`HeldSubscriptionImport`).
    public typealias Held = HeldSubscriptionImport

    /// Checked subscriptions waiting for the viewer's pick, in the order their links were added, each kept to the
    /// page that asked for it. The subscriptions are reviewed one by one: one is on screen at a time, deciding it takes
    /// it off without putting the next one up, and the next comes up only when its page asks again (`show(for:)`),
    /// once the review of the last one has closed. Holding one never drops another.
    public struct ReviewQueue<Item: Held> {
        /// The one on screen.
        public private(set) var current: Item?
        /// The ones after it, in order.
        public private(set) var waiting: [Item] = []
        public init() {}
        public var isEmpty: Bool { current == nil && waiting.isEmpty }
        /// How many are held, the one on screen included.
        public var count: Int { (current == nil ? 0 : 1) + waiting.count }
        /// Whether `presenter` still has held ones, on screen or waiting.
        public func holds(for presenter: UUID) -> Bool {
            current?.presenter == presenter || waiting.contains { $0.presenter == presenter }
        }
        /// How many of `presenter`'s are waiting behind the one on screen.
        public func waitingCount(for presenter: UUID) -> Int { waiting.filter { $0.presenter == presenter }.count }
        /// The one on screen, when it is `presenter`'s.
        public func current(for presenter: UUID) -> Item? { current?.presenter == presenter ? current : nil }
        /// Holds `item` behind the ones already held. It is not shown until its page calls `show(for:)`.
        public mutating func hold(_ item: Item) { waiting.append(item) }
        /// Puts `presenter`'s first held one up, when nothing is on screen.
        public mutating func show(for presenter: UUID) {
            guard current == nil, let index = waiting.firstIndex(where: { $0.presenter == presenter }) else { return }
            current = waiting.remove(at: index)
        }
        /// The viewer decided the one on screen: returns it, if it is the one with `id`, and leaves the screen empty.
        /// A decision for any other one (a second tap, a stale screen) does nothing, so each is decided once.
        @discardableResult
        public mutating func decide(_ id: UUID) -> Item? {
            guard let decided = current, decided.id == id else { return nil }
            current = nil
            return decided
        }
        /// Drops every held one of `presenter`, on screen or waiting: its page closed, so nothing of it is imported.
        @discardableResult
        public mutating func drop(presenter: UUID) -> Int {
            drop { $0.presenter == presenter }
        }
        /// Drops every held one that was not asked in `origin`: the profile changed, so none of them is imported.
        @discardableResult
        public mutating func drop(notFrom origin: Origin) -> Int {
            drop { $0.origin != origin }
        }
        private mutating func drop(where gone: (Item) -> Bool) -> Int {
            var dropped = waiting.count
            waiting.removeAll(where: gone)
            dropped -= waiting.count
            if let shown = current, gone(shown) { current = nil; dropped += 1 }
            return dropped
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

    /// The live playlists' answers, each at its playlist's position.
    private final class LivesBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [LiveResult]
        init(_ start: [LiveResult]) { storage = start }
        func set(_ result: LiveResult, at index: Int) { lock.withLock { storage[index] = result } }
        var results: [LiveResult] { lock.withLock { storage } }
    }

    /// Collects site answers from the MainActor report closure; the lock keeps Swift 6's concurrency checker happy.
    private final class ResultsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [SiteResult] = []
        func append(_ result: SiteResult) { lock.withLock { storage.append(result) } }
        var results: [SiteResult] { lock.withLock { storage } }
    }

    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() -> Int { lock.withLock { count += 1; return count } }
    }
}

extension SubscriptionImportCheck.ReviewQueue: Sendable where Item: Sendable {}

extension SubscriptionImportCheck {
    /// Whether a held subscription may still be imported: it was asked in the profile that is open now, in this same
    /// opening of it. A subscription checked in one profile is never saved into another (#3216).
    public static func belongs<Item: Held>(_ item: Item, to current: Origin) -> Bool { item.origin == current }
}

extension SubscriptionImportCheck {
    @MainActor @Observable public final class ReviewSession<Item: Held & Sendable> {
        public private(set) var queue = ReviewQueue<Item>()
        private var owner: (UUID, UUID)?
        public init() {}

        // The import slot stays occupied until the sheet closes, so at most one document waits.
        private var decision: CheckedContinuation<Choice, Never>?
        private var picked: Choice?

        public func review(_ pending: Item) async -> Choice {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    owner = (pending.presenter, pending.id)
                    decision = continuation
                    queue.hold(pending)
                    queue.show(for: pending.presenter)
                }
            } onCancel: {
                Task { @MainActor in self.dropHeldImports(for: pending.presenter, id: pending.id) }
            }
        }

        public func finishPendingImport(_ choice: Choice, id: UUID) {
            guard queue.decide(id) != nil else { return }
            picked = choice
        }

        public func dropHeldImports(for presenter: UUID, id: UUID? = nil) {
            guard let owner, owner.0 == presenter, id == nil || id == owner.1 else { return }
            picked = .cancel
            reviewClosed(for: presenter)
        }

        public func reviewClosed(for presenter: UUID) {
            guard owner?.0 == presenter else { return }
            owner = nil
            queue.drop(presenter: presenter)
            decision?.resume(returning: picked ?? .cancel)
            decision = nil
            picked = nil
        }
    }
}

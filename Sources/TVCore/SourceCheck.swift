import Foundation
import Observation

/// Check Sources (#3626): asks every source for its home page once, a few at a time and with a short deadline, so the
/// ones that stopped answering can be found in one go. Each answer feeds `SourceHealth` like any other request, so
/// the sources' dots show it. Nothing is hidden here: the page lists the failing sources for the viewer to hide.
@MainActor @Observable public final class SourceCheck {
    public enum Outcome: Equatable, Sendable, Codable {
        case working(seconds: Double)
        case failed(String)
        case timedOut
        /// Not asked: the check was stopped, the device is offline, or the plugin runtime stayed busy.
        case skipped
        public var isFailure: Bool {
            switch self {
            case .failed, .timedOut: true
            case .working, .skipped: false
            }
        }
    }

    /// Sources asked at once: enough to finish a long list in a minute or two, few enough that a long list doesn't
    /// start every plugin at once or flood the network.
    public static let width = 3
    public private(set) var running = false
    /// The sources of the latest check, in the order they were asked.
    public private(set) var sites: [Site] = []
    /// By `Site.id`, as answers arrive.
    public private(set) var outcomes: [String: Outcome] = [:]
    public private(set) var stopped = false
    /// Set aside while the system keeps the app from running (#4705): still `running`, but nothing is asked until `resume`.
    public private(set) var paused = false
    public private(set) var finishedAt: Date?
    /// The sources the current (or latest) round asks: every source of a check, or only the ones asked again (#4418).
    public private(set) var round: [Site] = []
    /// The round's sources still waiting for their answer, by `Site.id`.
    public private(set) var waiting: Set<String> = []
    /// Whether the current (or latest) round asks sources again rather than checking them all.
    public private(set) var rechecking = false
    /// What the latest round of `recheck` found, once it finished; nil after a full check.
    public private(set) var rechecked: Rechecked?
    /// The deadline the latest check gave each source, in seconds, when the caller named one: a restored
    /// check's "No answer in %lld seconds" says what that check used, not today's choice.
    public private(set) var deadline: Int?
    private var timeouts: [String: Int] = [:]
    public func timeout(for site: Site) -> Int? { timeouts[site.id] }

    private var task: Task<Void, Never>?
    /// Which check is current, so a stopped one's late answers land nowhere.
    private var generation = 0
    private let defaults: UserDefaults
    private var origin: URL?
    /// Whether `sites`/`outcomes` came from the saved snapshot, so a fuller subscription loading later can
    /// top the restore up instead of the first partial match locking the rest out.
    private var restored = false
    private static let storageKey = "sourceCheck.latest.v1"

    /// The most the saved check may take. tvOS stops an app whose preferences pass about 1 MB in all, and a check of
    /// many subscriptions' sources, each failure with its message, can come to several hundred KB.
    nonisolated static let storageLimit = 192 * 1024
    #if os(tvOS)
    nonisolated static let defaultLimit: Int? = storageLimit
    #else
    nonisolated static let defaultLimit: Int? = nil
    #endif
    private let limit: Int?

    public convenience init(defaults: UserDefaults = .standard) { self.init(defaults: defaults, limit: Self.defaultLimit) }

    init(defaults: UserDefaults, limit: Int?) {
        self.defaults = defaults
        self.limit = limit
        // One an earlier build saved too long.
        if let limit, let saved = defaults.data(forKey: Self.storageKey), saved.count > limit { defaults.removeObject(forKey: Self.storageKey) }
    }

    /// The latest finished check as saved (#8332): when it finished, the deadline it used, and each
    /// requested source's outcome in the order they were asked.
    private struct Snapshot: Codable {
        struct Entry: Codable {
            let id: String
            let outcome: Outcome
            let timeout: Int?
        }
        let finishedAt: Date
        let deadline: Int?
        let stopped: Bool?
        /// Retried sources with an older answer but none in this round.
        let pending: Set<String>?
        let entries: [Entry]
    }

    /// Merging subscriptions can rename a key. Keep its original identity without saving the address.
    private static func identity(_ site: Site, origin: URL) -> String {
        PluginChecksum.sha256(Data(SourceHealth.key(site, origin: origin).utf8))
    }

    /// Keeps the finished check for the next launch: a check that completes in the background and is then
    /// killed with the app otherwise loses its results, and opening the page starts over (#8332).
    private func save() {
        guard let finishedAt, let origin else { return }
        func entries(messageLength: Int) -> [Snapshot.Entry] { sites.map { site in
            var outcome = outcomes[site.id] ?? .skipped
            if case .failed(let message) = outcome {
                outcome = .failed(String(Diagnostics.redact(message).prefix(messageLength)))
            }
            return Snapshot.Entry(id: Self.identity(site, origin: origin), outcome: outcome, timeout: timeouts[site.id])
        } }
        let pending = round.filter { waiting.contains($0.id) }.map { Self.identity($0, origin: origin) }
        func encoded(messageLength: Int) -> Data? {
            let snapshot = Snapshot(finishedAt: finishedAt, deadline: deadline, stopped: stopped,
                                    pending: rechecking ? Set(pending) : nil, entries: entries(messageLength: messageLength))
            return try? JSONEncoder().encode(snapshot)
        }
        guard var data = encoded(messageLength: 256) else { return }
        // Too long: with shorter messages, and if that is still too long not at all (the next launch checks again).
        if let limit, data.count > limit { data = encoded(messageLength: 40) ?? data }
        if let limit, data.count > limit { defaults.removeObject(forKey: Self.storageKey) } else { defaults.set(data, forKey: Self.storageKey) }
    }

    /// Brings back the saved check against the sources there are now: sources gone since are dropped, and
    /// with none left the page starts a fresh check as before. A check run in this launch is never replaced.
    public func restore(from subscription: Subscription?) {
        guard !running, finishedAt == nil || restored,
              let data = defaults.data(forKey: Self.storageKey),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        origin = subscription?.origin
        let byID = subscription.map { config in
            Dictionary(config.sites.map { (Self.identity($0, origin: config.origin), $0) }, uniquingKeysWith: { first, _ in first })
        } ?? [:]
        let matched = snapshot.entries.compactMap { entry in byID[entry.id].map { (site: $0, outcome: entry.outcome, timeout: entry.timeout ?? snapshot.deadline) } }
        sites = matched.map(\.site)
        outcomes = Dictionary(matched.filter { $0.outcome != .skipped }.map { ($0.site.id, $0.outcome) }, uniquingKeysWith: { first, _ in first })
        timeouts = [:]
        for match in matched where match.outcome == .timedOut { timeouts[match.site.id] = match.timeout }
        round = sites
        waiting = Set(sites.map(\.id)).subtracting(outcomes.keys)
        if let pending = snapshot.pending { waiting.formUnion(pending.compactMap { byID[$0]?.id }) }
        stopped = snapshot.stopped == true && !sites.isEmpty
        rechecking = false
        rechecked = nil
        deadline = matched.isEmpty ? nil : snapshot.deadline
        finishedAt = outcomes.isEmpty ? nil : snapshot.finishedAt
        restored = true
    }

    /// One answered source and how long it took, for the response-times list (#4105).
    public struct Response: Identifiable, Sendable {
        public let site: Site
        public let seconds: Double
        public var id: String { site.id }
        public init(site: Site, seconds: Double) { self.site = site; self.seconds = seconds }
    }

    /// After asking sources again: how many answered this time, and how many still didn't.
    public struct Rechecked: Equatable, Sendable {
        public let responding: Int
        public let failing: Int
    }

    /// The current round's progress: all the sources of a check, or only the ones asked again.
    public var total: Int { round.count }
    public var done: Int { round.count - waiting.count }
    /// Whether `site` is being asked right now, for a row to show it's waiting.
    public func isAsking(_ site: Site) -> Bool { running && waiting.contains(site.id) }
    public var failing: [Site] { sites.filter { outcomes[$0.id]?.isFailure == true } }
    /// Sources that answered, fastest first: the times the check already measured, shown beside them (#4105).
    public var responding: [Response] {
        sites.compactMap { site in
            guard case .working(let seconds) = outcomes[site.id] else { return nil }
            return Response(site: site, seconds: seconds)
        }.sorted { $0.seconds < $1.seconds }
    }
    public func outcome(_ site: Site) -> Outcome? { outcomes[site.id] }

    /// Drops sources the viewer removed after the check (#10996), so the page stops listing them as not
    /// responding and the saved check doesn't bring them back. The other answers stay.
    public func forget(_ removed: [Site]) {
        let ids = Set(removed.map(\.id))
        guard !running, !ids.isEmpty, sites.contains(where: { ids.contains($0.id) }) else { return }
        sites.removeAll { ids.contains($0.id) }
        round.removeAll { ids.contains($0.id) }
        for id in ids { outcomes[id] = nil; timeouts[id] = nil }
        waiting.subtract(ids)
        if finishedAt != nil { save() }
    }

    /// Checks `sites` with `probe`, `width` at a time; a check already running stops first.
    public func start(_ sites: [Site], origin: URL? = nil, width: Int = SourceCheck.width, deadline: Int? = nil,
                      probe: @escaping @Sendable (Site) async -> Outcome) {
        self.origin = origin
        self.sites = sites
        outcomes = [:]
        timeouts = [:]
        self.deadline = deadline
        begin(sites, again: false, width: width, probe: probe)
    }

    /// Asks `sites` of the latest check once more: the ones it listed as not responding, say, which are often only
    /// briefly down (#4418). Every other answer stays. Each of these keeps its last outcome until the new one comes,
    /// so its row stays where it is while it's asked; an answer that says nothing (offline, stopped) keeps it too.
    public func recheck(_ sites: [Site], width: Int = SourceCheck.width, deadline: Int? = nil,
                        probe: @escaping @Sendable (Site) async -> Outcome) {
        let again = sites.filter { outcomes[$0.id] != nil }
        guard !again.isEmpty else { return }
        self.deadline = deadline
        begin(again, again: true, width: width, probe: probe)
    }

    private func begin(_ round: [Site], again: Bool, width: Int, probe: @escaping @Sendable (Site) async -> Outcome) {
        self.round = round
        waiting = Set(round.map(\.id))
        stopped = false
        paused = false
        rechecking = again
        rechecked = nil
        finishedAt = nil
        restored = false
        running = true
        ask(round, width: width, probe: probe)
    }

    /// Asks `sites` of the current round, which is finished once they have answered.
    private func ask(_ sites: [Site], width: Int, probe: @escaping @Sendable (Site) async -> Outcome) {
        task?.cancel()
        generation += 1
        let current = generation
        let round = round, again = rechecking
        task = Task { [weak self] in
            await Self.run(sites, width: width, probe: probe) { site, outcome in
                guard let self, self.generation == current else { return }
                guard outcome != .skipped else { return }
                self.timeouts[site.id] = outcome == .timedOut ? self.deadline : nil
                self.outcomes[site.id] = outcome
                self.waiting.remove(site.id)
            }
            guard let self, self.generation == current else { return }
            if again {
                let answers = round.filter { !self.waiting.contains($0.id) }.compactMap { self.outcomes[$0.id] }
                self.rechecked = Rechecked(responding: answers.filter { if case .working = $0 { true } else { false } }.count,
                                           failing: answers.filter(\.isFailure).count)
            }
            self.running = false
            self.finishedAt = Date()
            self.task = nil
            self.save()
        }
    }

    /// Stops asking for now, keeping the answers so far: a request cut off by the system says nothing about its source.
    /// Saved as a stopped check, in case the app never comes back to it.
    public func pause() {
        guard running, !paused else { return }
        task?.cancel()
        task = nil
        generation += 1
        paused = true
        stopped = true; finishedAt = Date()
        save()
        stopped = false; finishedAt = nil
    }

    /// Asks the sources a paused check was still waiting for.
    public func resume(width: Int = SourceCheck.width, probe: @escaping @Sendable (Site) async -> Outcome) {
        guard running, paused else { return }
        paused = false
        ask(round.filter { waiting.contains($0.id) }, width: width, probe: probe)
    }

    /// Stops asking; the answers so far stay, and the rest count as not checked.
    public func stop() {
        guard running else { return }
        task?.cancel()
        task = nil
        generation += 1
        running = false
        paused = false
        stopped = true
        finishedAt = Date()
        save()
    }

    /// Asks `items` with `probe`, at most `width` at once and in their order, handing each answer to `report` as it
    /// arrives. Once cancelled it asks nothing more.
    nonisolated static func run<Item: Sendable, Answer: Sendable>(_ items: [Item], width: Int,
                                                                  probe: @escaping @Sendable (Item) async -> Answer,
                                                                  report: @escaping @MainActor (Item, Answer) -> Void) async {
        await withTaskGroup(of: (Item, Answer).self) { group in
            var next = 0
            while next < min(max(width, 1), items.count) {
                let item = items[next]
                group.addTask { (item, await probe(item)) }
                next += 1
            }
            while let (item, answer) = await group.next() {
                await report(item, answer)
                guard !Task.isCancelled, next < items.count else { continue }
                let item = items[next]
                group.addTask { (item, await probe(item)) }
                next += 1
            }
        }
    }

    /// Runs `operation` against a deadline. A late operation is cancelled and not waited for: a plugin that ignores
    /// cancellation can't hold the check up.
    public nonisolated static func probe(timeout: Duration, _ operation: @escaping @Sendable () async throws -> Void) async -> Outcome {
        let started = ContinuousClock.now
        let (answers, answer) = AsyncStream.makeStream(of: Outcome.self)
        let work = Task {
            do {
                try await operation()
                answer.yield(.working(seconds: started.duration(to: .now).seconds))
            } catch {
                answer.yield(outcome(for: error))
            }
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            answer.yield(.timedOut)
        }
        let first = await withTaskCancellationHandler {
            var iterator = answers.makeAsyncIterator()
            return await iterator.next() ?? .skipped
        } onCancel: {
            answer.yield(.skipped)
        }
        answer.finish()
        work.cancel()
        timer.cancel()
        return first
    }

    /// What a failed request says about the source. Cancelling, being offline and a busy plugin runtime say nothing.
    nonisolated static func outcome(for error: Error) -> Outcome {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .skipped }
        if !SourceHealth.counts(error) { return .skipped }
        if (error as? URLError)?.code == .timedOut { return .timedOut }
        return .failed(error.localizedDescription)
    }
}

/// Which not-responding sources can be removed outright after a check (#10671, #10996), as the addresses of
/// the subscriptions to remove. A source that is its subscription's only source — a lone script file imports
/// that way — is removed by removing that subscription. A source inside a subscription with others belongs
/// to that subscription's document, which a refresh would bring back, so it is not removed here and hiding
/// stays its way out; a subscription that also brings live playlists is left alone too, so removing one
/// dead source never takes working channels with it. Built-in sources name no subscription and are left.
public enum RemovableFailingSources {
    public static func addresses(failing: [Site], entries: [SubscriptionEntry],
                                 documents: [String: Subscription]) -> [String] {
        var addresses: [String] = []
        for site in failing where !site.isBuiltIn && !site.isTelegram {
            guard let origin = site.provenance?.origin else { continue }
            let owners = entries.filter { $0.enabled && documents[$0.address]?.origin == origin }
            // Two subscriptions answering from one origin: removing the first would leave the source
            // standing under the second, so neither is removed for it.
            guard owners.count == 1, let entry = owners.first, entry.sitesEnabled,
                  let document = documents[entry.address],
                  document.sites.count == 1, document.lives.isEmpty,
                  !addresses.contains(entry.address) else { continue }
            addresses.append(entry.address)
        }
        return addresses
    }
}

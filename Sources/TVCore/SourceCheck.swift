import Foundation
import Observation

/// Check Sources (#3626): asks every source for its home page once, a few at a time and with a short deadline, so the
/// ones that stopped answering can be found in one go. Each answer feeds `SourceHealth` like any other request, so
/// the sources' dots show it. Nothing is hidden here: the page lists the failing sources for the viewer to hide.
@MainActor @Observable public final class SourceCheck {
    public enum Outcome: Equatable, Sendable {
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
    /// Seconds a source has to answer before it counts as not responding.
    public nonisolated static let timeout = 20

    public private(set) var running = false
    /// The sources of the latest check, in the order they were asked.
    public private(set) var sites: [Site] = []
    /// By `Site.id`, as answers arrive.
    public private(set) var outcomes: [String: Outcome] = [:]
    public private(set) var finishedAt: Date?
    /// The sources the current (or latest) round asks: every source of a check, or only the ones asked again (#4418).
    public private(set) var round: [Site] = []
    /// The round's sources still waiting for their answer, by `Site.id`.
    public private(set) var waiting: Set<String> = []
    /// Whether the current (or latest) round asks sources again rather than checking them all.
    public private(set) var rechecking = false
    /// What the latest round of `recheck` found, once it finished; nil after a full check.
    public private(set) var rechecked: Rechecked?
    private var task: Task<Void, Never>?
    /// Which check is current, so a stopped one's late answers land nowhere.
    private var generation = 0

    public init() {}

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

    /// Checks `sites` with `probe`, `width` at a time; a check already running stops first.
    public func start(_ sites: [Site], width: Int = SourceCheck.width, probe: @escaping @Sendable (Site) async -> Outcome) {
        self.sites = sites
        outcomes = [:]
        begin(sites, again: false, width: width, probe: probe)
    }

    /// Asks `sites` of the latest check once more: the ones it listed as not responding, say, which are often only
    /// briefly down (#4418). Every other answer stays. Each of these keeps its last outcome until the new one comes,
    /// so its row stays where it is while it's asked; an answer that says nothing (offline, stopped) keeps it too.
    public func recheck(_ sites: [Site], width: Int = SourceCheck.width, probe: @escaping @Sendable (Site) async -> Outcome) {
        let again = sites.filter { outcomes[$0.id] != nil }
        guard !again.isEmpty else { return }
        begin(again, again: true, width: width, probe: probe)
    }

    private func begin(_ round: [Site], again: Bool, width: Int, probe: @escaping @Sendable (Site) async -> Outcome) {
        task?.cancel()
        generation += 1
        let current = generation
        self.round = round
        waiting = Set(round.map(\.id))
        rechecking = again
        rechecked = nil
        finishedAt = nil
        running = true
        task = Task { [weak self] in
            await Self.run(round, width: width, probe: probe) { site, outcome in
                guard let self, self.generation == current else { return }
                if !(again && outcome == .skipped) { self.outcomes[site.id] = outcome }
                self.waiting.remove(site.id)
            }
            guard let self, self.generation == current else { return }
            if again {
                let answers = round.compactMap { self.outcomes[$0.id] }
                self.rechecked = Rechecked(responding: answers.filter { if case .working = $0 { true } else { false } }.count,
                                           failing: answers.filter(\.isFailure).count)
            }
            self.running = false
            self.finishedAt = Date()
            self.task = nil
        }
    }

    /// Stops asking; the answers so far stay, and the rest count as not checked.
    public func stop() {
        guard running else { return }
        task?.cancel()
        task = nil
        generation += 1
        running = false
        finishedAt = Date()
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

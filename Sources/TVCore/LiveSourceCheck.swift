import Foundation
import Observation

/// Check Live Sources (#5985): asks each live playlist for its channels once, a few at a time and with a short
/// deadline, so the playlists that stopped answering (or list no playable channel) can be found in one go. Nothing is
/// hidden automatically: the page lists the failing playlists for the viewer to hide, as Check Sources does (#3626).
/// The probe is injected so the check is deterministic in tests and needs no network.
@MainActor @Observable public final class LiveSourceCheck {
    public enum Outcome: Equatable, Sendable {
        case working(channels: Int, seconds: Double)
        case failed(String)
        case timedOut
        /// Not asked: the check was stopped, the device is offline, or the request was cancelled.
        case skipped

        public var isFailure: Bool {
            switch self {
            case .failed, .timedOut: true
            case .working, .skipped: false
            }
        }

        /// How many channels a working playlist listed.
        public var channels: Int? {
            if case .working(let channels, _) = self { return channels }
            return nil
        }
    }

    /// Playlists asked at once: enough to finish a long list quickly, few enough not to flood the network.
    public static let width = 3
    public private(set) var running = false
    /// The playlists of the latest check, in the order they were asked.
    public private(set) var sources: [LiveSource] = []
    /// By `LiveSource.id`, as answers arrive.
    public private(set) var outcomes: [String: Outcome] = [:]
    public private(set) var finishedAt: Date?
    private var task: Task<Void, Never>?
    /// Which check is current, so a stopped one's late answers land nowhere.
    private var generation = 0

    public init() {}

    /// The current (or latest) check's progress.
    public var total: Int { sources.count }
    public var done: Int { sources.reduce(0) { $0 + (outcomes[$1.id] == nil ? 0 : 1) } }
    public var failing: [LiveSource] { sources.filter { outcomes[$0.id]?.isFailure == true } }
    public func outcome(_ source: LiveSource) -> Outcome? { outcomes[source.id] }
    /// Whether `source` is being asked right now, for its row to show a spinner.
    public func isChecking(_ source: LiveSource) -> Bool { running && outcomes[source.id] == nil }

    /// Checks `sources` with `probe`, `width` at a time; a check already running stops first.
    public func start(_ sources: [LiveSource], width: Int = LiveSourceCheck.width,
                      probe: @escaping @Sendable (LiveSource) async -> Outcome) {
        task?.cancel()
        generation += 1
        let current = generation
        self.sources = sources
        outcomes = [:]
        finishedAt = nil
        running = true
        task = Task { [weak self] in
            await Self.run(sources, width: width, probe: probe) { source, outcome in
                guard let self, self.generation == current else { return }
                self.outcomes[source.id] = outcome
            }
            guard let self, self.generation == current else { return }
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

    /// Runs `operation` (returning how many channels the playlist listed) against a deadline. A late operation is
    /// cancelled and not waited for. A playlist with no channels is a failure: nothing could be played from it.
    public nonisolated static func probe(timeout: Duration = .seconds(15),
                                        _ operation: @escaping @Sendable () async throws -> Int) async -> Outcome {
        let started = ContinuousClock.now
        let (answers, answer) = AsyncStream.makeStream(of: Outcome.self)
        let work = Task {
            do {
                let channels = try await operation()
                let seconds = started.duration(to: .now).seconds
                if channels > 0 { answer.yield(.working(channels: channels, seconds: seconds)) }
                else { answer.yield(.failed(L10n.text("No channels were found in this playlist."))) }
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

    /// What a failed request says about the playlist. Cancelling, being offline and a busy plugin say nothing.
    public nonisolated static func outcome(for error: Error) -> Outcome {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .skipped }
        if !SourceHealth.counts(error) { return .skipped }
        if (error as? URLError)?.code == .timedOut { return .timedOut }
        return .failed(error.localizedDescription)
    }
}

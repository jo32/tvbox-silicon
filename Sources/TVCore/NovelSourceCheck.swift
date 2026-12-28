import Foundation
import Network
import Observation

/// Check Book Sources (#8840): asks every book source that can search for one search, a few at a time and with a
/// deadline, so the ones that stopped answering can be found in one go. Only the viewer starts it, and nothing is
/// turned off here: the page lists the failing sources for the viewer to turn off, and a source that comes back can be
/// turned on again. The latest answers are kept in the Novels folder.
@MainActor @Observable public final class NovelSourceCheck {
    public static let shared = NovelSourceCheck()
    /// Sources asked at once. Each is its own website, so this is wider than the plugins' `SourceCheck.width`.
    public nonisolated static let width = 8
    /// Seconds a source has to answer.
    public nonisolated static let deadline = 20
    /// A common two-character word: many sites refuse a search of a single character.
    nonisolated static let keyword = "我的"
    /// Answers are shown together this often: a list can hold thousands of sources, and each one drew the page again.
    private static let interval: TimeInterval = 0.5

    public struct Answer: Codable, Equatable, Sendable {
        public let outcome: SourceCheck.Outcome
        public let date: Date
    }

    /// The latest answer of each source, by `NovelSource.key`. One that wasn't asked, or couldn't be, keeps its older one.
    public private(set) var answers: [String: Answer] = [:]
    public private(set) var running = false
    public private(set) var stopped = false
    public private(set) var total = 0
    public private(set) var done = 0
    public private(set) var finishedAt: Date?

    @ObservationIgnored private var pending: [String: Answer] = [:]
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var shownAt = Date.distantPast
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Which check is current, so a stopped one's late answers land nowhere.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let file: URL

    private struct Saved: Codable {
        let finishedAt: Date?
        let answers: [String: Answer]
    }

    public init(root: URL = NovelLibrary.root) {
        file = root.appendingPathComponent("source-check.json")
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        answers = saved.answers
        finishedAt = saved.finishedAt
    }

    public func outcome(_ source: NovelSource) -> SourceCheck.Outcome? { answers[source.key]?.outcome }
    public func failing(in sources: [NovelSource]) -> [NovelSource] { sources.filter { outcome($0)?.isFailure == true } }
    public func working(in sources: [NovelSource]) -> Int {
        sources.count { if case .working = outcome($0) { true } else { false } }
    }

    /// Checks the sources of `sources` that can search; a check already running stops first.
    public func start(_ sources: [NovelSource], width: Int = NovelSourceCheck.width,
                      probe: @escaping @Sendable (NovelSource) async -> SourceCheck.Outcome = NovelSourceCheck.probe) {
        let round = sources.filter(\.searchable)
        guard !round.isEmpty else { return }
        task?.cancel()
        generation += 1
        let current = generation
        total = round.count; done = 0; asked = 0; pending = [:]; shownAt = .distantPast
        stopped = false; running = true
        task = Task { [weak self] in
            await SourceCheck.run(round, width: width, probe: probe) { source, outcome in
                guard let self, self.generation == current else { return }
                self.asked += 1
                // Offline, cancelled or this device's own queue: it says nothing about the source.
                if outcome != .skipped { self.pending[source.key] = Answer(outcome: outcome, date: Date()) }
                if Date().timeIntervalSince(self.shownAt) >= Self.interval { self.show() }
            }
            guard let self, self.generation == current else { return }
            self.finish()
        }
    }

    /// Stops asking; the answers so far stay.
    public func stop() {
        guard running else { return }
        task?.cancel()
        generation += 1
        stopped = true
        finish()
    }

    private func show() {
        shownAt = Date()
        done = asked
        guard !pending.isEmpty else { return }
        answers.merge(pending) { $1 }
        pending = [:]
    }

    private func finish() {
        show()
        running = false
        task = nil
        finishedAt = Date()
        let saved = Saved(finishedAt: finishedAt, answers: answers.mapValues { answer in
            guard case .failed(let message) = answer.outcome else { return answer }
            return Answer(outcome: .failed(String(Diagnostics.redact(message).prefix(256))), date: answer.date)
        })
        let file = file
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// One source's search against the deadline. A source with no result for the word still answered.
    public nonisolated static let probe: @Sendable (NovelSource) async -> SourceCheck.Outcome = { source in
        // A check of every source is a search in all but name: its Cloudflare checks stay out of
        // sight (#8126), passing silently or failing that source's check.
        await CloudflareRelay.shared.searchBegan()
        let outcome = await SourceCheck.probe(timeout: .seconds(deadline)) {
            _ = try await NovelRuntime.shared.search(source, keyword: keyword, page: 1)
        }
        await CloudflareRelay.shared.searchEnded()
        // The source's script reports being offline in words of its own, so the network is asked instead.
        guard outcome.isFailure else { return outcome }
        return await isConnected() ? outcome : .skipped
    }

    nonisolated static func isConnected() async -> Bool {
        for await path in NWPathMonitor() { return path.status == .satisfied }
        return true
    }
}

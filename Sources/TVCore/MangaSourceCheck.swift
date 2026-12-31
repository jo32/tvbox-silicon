import Foundation
import Network
import Observation
import os

/// Check Comic Sources (#7182): asks every installed comic source for one search, a few at a time and with a
/// deadline, as Check Book Sources does for book sources, so the ones that stopped answering can be found in one
/// go and hidden together. Sources that ask for a sign-in the viewer hasn't given are listed apart, so they can
/// be hidden together too. Only the viewer starts it, and nothing is hidden here: the page lists the sources for
/// the viewer to hide, and a hidden source stays installed, where it can be shown again. Comic files are not
/// asked: a file on the device has nothing to answer. The latest answers are kept in the Comics folder.
@MainActor @Observable public final class MangaSourceCheck {
    public static let shared = MangaSourceCheck()
    /// Sources asked at once, as book sources are.
    public nonisolated static let width = 8
    /// Seconds a source has to answer.
    public nonisolated static let deadline = 20
    /// A common two-character word: many sites refuse a search of a single character.
    nonisolated static let keyword = "我的"
    /// Answers are shown together this often: a list can hold hundreds of sources, and each one drew the page again.
    private static let interval: TimeInterval = 0.5

    public struct Answer: Codable, Equatable, Sendable {
        public let outcome: SourceCheck.Outcome
        /// The source asks for a sign-in and this profile holds no account for it.
        public let needsSignIn: Bool
        public let date: Date
        public init(outcome: SourceCheck.Outcome, needsSignIn: Bool = false, date: Date = Date()) {
            self.outcome = outcome; self.needsSignIn = needsSignIn; self.date = date
        }
    }

    /// The latest answer of each source, by `MangaInstalledSource.key`.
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
    @ObservationIgnored private var generation = 0
    /// Whether the running round asks every source, so finishing it may move `finishedAt`. A recheck of the
    /// failing few leaves the last full check's time standing: the others were not asked again.
    @ObservationIgnored private var roundIsFull = true
    @ObservationIgnored private let file: URL

    private struct Saved: Codable {
        let finishedAt: Date?
        let answers: [String: Answer]
    }

    public init(root: URL = MangaLibrary.root) {
        file = root.appendingPathComponent("source-check.json")
        guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        answers = saved.answers
        finishedAt = saved.finishedAt
    }

    public func outcome(_ source: MangaInstalledSource) -> SourceCheck.Outcome? { answers[source.key]?.outcome }
    public func failing(in sources: [MangaInstalledSource]) -> [MangaInstalledSource] {
        sources.filter { outcome($0)?.isFailure == true }
    }
    public func needingSignIn(in sources: [MangaInstalledSource]) -> [MangaInstalledSource] {
        sources.filter { answers[$0.key]?.needsSignIn == true }
    }
    public func working(in sources: [MangaInstalledSource]) -> Int {
        sources.count { if case .working = outcome($0) { true } else { false } }
    }
    /// Sources a check could ask that no check has answered for yet: installed since the last check, or
    /// skipped while offline. They are not "all responding" until they have answered.
    public func unchecked(in sources: [MangaInstalledSource]) -> [MangaInstalledSource] {
        sources.filter { !$0.isFile && answers[$0.key] == nil }
    }

    /// Check These Again, as Check Sources offers for video sources (#4418): asks only the sources the
    /// latest check listed as not responding, since many are only briefly down. The others keep their
    /// answers; a source that answers now leaves the list.
    public func recheckFailing(in sources: [MangaInstalledSource], width: Int = MangaSourceCheck.width,
                               probe: @escaping @Sendable (MangaInstalledSource) async -> Answer = MangaSourceCheck.probe) {
        let failing = failing(in: sources)
        guard !failing.isEmpty else { return }
        start(failing, width: width, probe: probe, full: false)
    }

    /// Checks the sources of `sources` that can be asked; a check already running stops first.
    public func start(_ sources: [MangaInstalledSource], width: Int = MangaSourceCheck.width,
                      probe: @escaping @Sendable (MangaInstalledSource) async -> Answer = MangaSourceCheck.probe) {
        start(sources, width: width, probe: probe, full: true)
    }

    private func start(_ sources: [MangaInstalledSource], width: Int,
                       probe: @escaping @Sendable (MangaInstalledSource) async -> Answer, full: Bool) {
        let round = sources.filter { !$0.isFile }
        guard !round.isEmpty else { return }
        task?.cancel()
        generation += 1
        roundIsFull = full
        let current = generation
        total = round.count; done = 0; asked = 0; pending = [:]; shownAt = .distantPast
        stopped = false; running = true
        task = Task { [weak self] in
            await SourceCheck.run(round, width: width, probe: probe) { source, answer in
                guard let self, self.generation == current else { return }
                self.asked += 1
                if answer.outcome != .skipped { self.pending[source.key] = answer }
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
        if roundIsFull || finishedAt == nil { finishedAt = Date() }
        let saved = Saved(finishedAt: finishedAt, answers: answers.mapValues { answer in
            guard case .failed(let message) = answer.outcome else { return answer }
            return Answer(outcome: .failed(String(Diagnostics.redact(message).prefix(256))),
                          needsSignIn: answer.needsSignIn, date: answer.date)
        })
        let file = file
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// One source's search against the deadline. A source with no result for the word still answered;
    /// one that cannot search is asked only what it is, which still proves it loads.
    public nonisolated static let probe: @Sendable (MangaInstalledSource) async -> Answer = { source in
        let asksSignIn = OSAllocatedUnfairLock(initialState: false)
        let outcome = await SourceCheck.probe(timeout: .seconds(deadline)) {
            try await MangaRuntime.shared.holding(source.key) {
                let info = try await MangaRuntime.shared.info(source.key)
                let asks = info.canSignIn && !MangaSources.shared.hasAccount(source)
                asksSignIn.withLock { $0 = asks }
                guard info.canSearch else { return }
                _ = try await MangaRuntime.shared.search(source.key, keyword: keyword,
                    options: info.searchOptions.map { Optional.some($0.defaultOptionValue) }, cursor: nil)
            }
        }
        let needsSignIn = asksSignIn.withLock { $0 }
        guard outcome.isFailure else { return Answer(outcome: outcome, needsSignIn: needsSignIn) }
        return await isConnected() ? Answer(outcome: outcome, needsSignIn: needsSignIn)
            : Answer(outcome: .skipped, needsSignIn: needsSignIn)
    }

    private nonisolated static func isConnected() async -> Bool {
        for await path in NWPathMonitor() { return path.status == .satisfied }
        return true
    }
}

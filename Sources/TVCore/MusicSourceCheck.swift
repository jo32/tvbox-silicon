import Foundation
import Observation

/// Check Music Sources (#6340): asks every LX Music source for one well-known song's address, a couple at a time and
/// with a deadline, so the ones that stopped answering, and are waited for each time a song starts, can be found in one
/// go. As Check Book Sources (`NovelSourceCheck`): only the listener starts it, and nothing is turned off here. The
/// answers also reach `MusicHealth`, as a song's do, so a source that fails is asked after the others.
@MainActor @Observable public final class MusicSourceCheck {
    public static let shared = MusicSourceCheck()
    /// Each source is a script in an engine of its own, and all of them share one request budget (`MusicHealth.budgets`).
    public nonisolated static let width = 2
    /// Seconds a source has to answer.
    public nonisolated static let deadline = 20
    /// A song every catalog lists.
    nonisolated static let keyword = "晴天"

    /// The latest answer of each source, by `LXSource.id`, until the app quits.
    public private(set) var answers: [String: SourceCheck.Outcome] = [:]
    public private(set) var running = false
    public private(set) var total = 0
    public private(set) var done = 0
    public private(set) var finishedAt: Date?

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Which check is current, so a stopped one's late answers land nowhere.
    @ObservationIgnored private var generation = 0

    public init() {}

    public func outcome(_ source: LXSource) -> SourceCheck.Outcome? { answers[source.id] }
    public func failing(in sources: [LXSource]) -> [LXSource] { sources.filter { outcome($0)?.isFailure == true } }
    /// The sources nothing is known about: added since, or skipped because the device was offline or out of requests.
    public func unchecked(in sources: [LXSource]) -> [LXSource] { sources.filter { outcome($0) == nil } }
    /// The sources that answered, quickest first, with how long each took.
    public func responding(in sources: [LXSource]) -> [(source: LXSource, seconds: Double)] {
        sources.compactMap { source -> (source: LXSource, seconds: Double)? in
            guard case .working(let seconds) = outcome(source) else { return nil }
            return (source, seconds)
        }.sorted { $0.seconds < $1.seconds }
    }

    /// Checks `sources`; a check already running stops first. `songs` finds the song in the catalogs, once for them all.
    public func start(_ sources: [LXSource],
                      songs: @escaping @Sendable (Set<MusicPlatform>) async -> [MusicPlatform: MusicTrack] = MusicSourceCheck.songs,
                      probe: @escaping @Sendable (LXSource, [MusicPlatform: MusicTrack]) async -> SourceCheck.Outcome = MusicSourceCheck.probe) {
        guard !sources.isEmpty else { return }
        task?.cancel()
        generation += 1
        let current = generation
        total = sources.count; done = 0; running = true
        task = Task { [weak self] in
            let found = await songs(Set(sources.flatMap(\.platforms)))
            guard !Task.isCancelled else { return }
            await SourceCheck.run(sources, width: Self.width, probe: { await probe($0, found) }) { source, outcome in
                guard let self, self.generation == current else { return }
                self.done += 1
                // Offline, out of requests or cancelled: it says nothing about the source.
                if outcome != .skipped { self.answers[source.id] = outcome }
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
        finish()
    }

    private func finish() {
        running = false
        task = nil
        finishedAt = Date()
    }

    /// The song in each of `platforms`' catalogs that answers.
    public nonisolated static let songs: @Sendable (Set<MusicPlatform>) async -> [MusicPlatform: MusicTrack] = { platforms in
        await withTaskGroup(of: (MusicPlatform, MusicTrack?).self) { group in
            for catalog in MusicSearchModel.defaultCatalogs() where platforms.contains(catalog.platform) {
                group.addTask { (catalog.platform, try? await catalog.search(keyword, page: 1).first) }
            }
            var found: [MusicPlatform: MusicTrack] = [:]
            for await (platform, track) in group { found[platform] = track }
            return found
        }
    }

    /// One source against the deadline: it works once it gives an address for the song in any catalog it covers.
    public nonisolated static let probe: @Sendable (LXSource, [MusicPlatform: MusicTrack]) async -> SourceCheck.Outcome = { source, songs in
        let asked = source.platforms.compactMap { platform in songs[platform].flatMap { track in track.ids[platform].map { (platform, track, $0) } } }
        guard !asked.isEmpty, let provider = LXMusicProvider(sources: [source]) else { return .skipped }
        let limited = Limited()
        let outcome = await SourceCheck.probe(timeout: .seconds(deadline)) {
            var failure = MusicProviderError.noResource
            for (platform, track, songID) in asked {
                do {
                    _ = try await provider.resolve(songID, platform: platform, track: track, quality: .standard)
                    return
                } catch {
                    failure = MusicProviderError(error)
                    if case .rateLimited = failure { await limited.set(); throw failure }
                    if failure == .cancelled { throw CancellationError() }
                }
            }
            throw failure
        }
        guard outcome.isFailure else { return outcome }
        if await limited.value { return .skipped }
        return await NovelSourceCheck.isConnected() ? outcome : .skipped
    }

    /// The app's own request budget ran out: not the source's failure.
    private actor Limited {
        private(set) var value = false
        func set() { value = true }
    }
}

import Foundation
import Observation
import TVCore

/// Tells the accounts server which TMDB-matched titles the signed-in viewer watches, for those titles' audiences
/// (Discover's covers, the Audience page). The player calls it at the same events as Trakt: playing, paused, ended,
/// closed. Only from the main profile, never in Incognito, and not once the viewer turned sharing off.
actor WatchAudienceReporter {
    static let shared = WatchAudienceReporter()
    typealias Resolver = @Sendable (TraktPlayback) async -> TraktScrobble.Item?

    /// Below this much of the video (percent) nothing is shared: opening a title by mistake doesn't count.
    static let minimumProgress = 2.0
    /// Between two reports of the same episode while it plays; a stop is always sent.
    static let interval: TimeInterval = 120

    private let resolve: Resolver
    /// TMDB items found so far, by video.
    private var found: [TraktPlayback: TraktScrobble.Item] = [:]
    /// When each episode (or movie) was last reported.
    private var sent: [String: Date] = [:]

    init(resolve: @escaping Resolver = TraktScrobbler.lookUp) { self.resolve = resolve }

    /// From the player, on the main thread: returns at once.
    nonisolated func report(_ playback: TraktPlayback, progress: Double, final: Bool) {
        guard Incognito.shared.remembers, progress >= Self.minimumProgress else { return }
        Task { await send(playback, progress: progress, final: final) }
    }

    private func send(_ playback: TraktPlayback, progress: Double, final: Bool) async {
        // Signed in is enough here: the server knows whether sharing is on (it answers not_sharing and keeps nothing),
        // and this device's copy of the account can be stale when the switch was changed on another one.
        guard Incognito.shared.remembers, let token = AccountKeychain.token(),
              await MainActor.run(body: { AccountStore.shared.signedIn }) else { return }
        var item = playback.item ?? found[playback]
        if item == nil {
            item = await resolve(playback)
            if found.count > 50 { found = [:] }
            found[playback] = item
        }
        guard let item else { return }
        let report = Audience.report(for: item)
        let key = "\(report.work)|\(report.season ?? 0)|\(report.episode ?? 0)"
        let now = Date()
        if !final, let last = sent[key], now.timeIntervalSince(last) < Self.interval { return }
        sent[key] = now
        do {
            try await AccountService.reportWatched(work: report.work, progress: progress, season: report.season,
                                                   episode: report.episode, token: token)
            await AudienceStore.shared.forget(report.work)
        } catch {
            Diagnostics.shared.record(.debug, "audience", "report failed: \(error.localizedDescription)")
        }
    }
}

/// The covers' line-ups (`Audience.Summary`), asked for in batches as covers appear and kept a few minutes. Each title
/// has its own observable entry, so a batch landing redraws only the covers it is about. The newest line-ups are also
/// kept on disk (`AnswerCache`), so covers show their faces at once on the next launch while they are asked for again.
@MainActor final class AudienceStore {
    static let shared = AudienceStore()

    private struct Saved: Codable { let work: String; let summary: Audience.Summary }
    /// Line-ups kept on disk, at most this many (the most recently asked for).
    static let keptLimit = 120
    private static let keptKey = AnswerCache.key("audience", "summaries")
    /// Read from disk on first use; oldest first.
    private var kept: [Saved]?
    private var saving: Task<Void, Never>?

    @Observable final class Entry {
        var summary: Audience.Summary?
    }

    static let freshFor: TimeInterval = 300
    private var entries: [String: Entry] = [:]
    private var fetched: [String: Date] = [:]
    private var wanted: [String] = []
    private var flush: Task<Void, Never>?

    func entry(_ work: String) -> Entry {
        if let entry = entries[work] { return entry }
        let entry = Entry()
        entry.summary = keptLineups().last { $0.work == work }?.summary
        entries[work] = entry
        return entry
    }

    private func keptLineups() -> [Saved] {
        if let kept { return kept }
        let saved = AnswerCache.shared.kept([Saved].self, for: Self.keptKey)?.value ?? []
        kept = saved
        return saved
    }

    /// What a batch answered goes to the kept line-ups (works nobody watched leave them), saved a moment later.
    private func remember(_ batch: [String], _ found: [String: Audience.Summary]) {
        let asked = Set(batch)
        var list = keptLineups().filter { !asked.contains($0.work) }
        list += batch.compactMap { work in found[work].map { Saved(work: work, summary: $0) } }
        kept = Array(list.suffix(Self.keptLimit))
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, let list = self.kept else { return }
            self.saving = nil
            let key = Self.keptKey
            await Task.detached(priority: .utility) { AnswerCache.shared.store(list, for: key) }.value
        }
    }

    /// A cover with this title is on screen: its line-up comes with the next batch unless it is fresh.
    func want(_ work: String) {
        if let at = fetched[work], Date().timeIntervalSince(at) < Self.freshFor { return }
        guard !wanted.contains(work) else { return }
        wanted.append(work)
        guard flush == nil else { return }
        flush = Task { [weak self] in
            // A moment for the rest of the row to ask too: one request for the row.
            try? await Task.sleep(for: .milliseconds(200))
            await self?.run()
        }
    }

    /// After the viewer's own report: the next cover asks again, now with them in it.
    func forget(_ work: String) { fetched[work] = nil }

    private func run() async {
        while !wanted.isEmpty {
            let batch = Array(wanted.prefix(Audience.worksPerRequest))
            wanted.removeFirst(batch.count)
            let now = Date()
            for work in batch { fetched[work] = now }
            do {
                let found = try await Audience.summaries(batch)
                for work in batch {
                    let entry = entry(work)
                    if entry.summary != found[work] { entry.summary = found[work] }
                }
                remember(batch, found)
            } catch {
                // Asked again when the cover next appears.
                for work in batch { fetched[work] = nil }
            }
        }
        flush = nil
    }
}

/// Discover's Douban covers' TMDB titles (`DoubanCatalog.tmdbMatches`), asked for in batches as the covers appear and
/// kept while the app runs: for the line-up on each cover, and so a tap opens the title's page at once.
@MainActor final class DoubanMatchStore {
    static let shared = DoubanMatchStore()

    @Observable final class Entry {
        var match: TMDBMatch.SearchResult?
        /// The Worker answered: `match` is the title, or nil when TMDB has none that fits.
        var known = false
    }

    /// The Worker looks a few new titles up each request: those left are asked about again, a moment apart.
    private static let retries = 6
    private var entries: [String: Entry] = [:]
    private var asked: Set<String> = []
    private var wanted: [DoubanCatalog.Item] = []
    private var flush: Task<Void, Never>?

    func entry(_ id: String) -> Entry {
        if let entry = entries[id] { return entry }
        let entry = Entry()
        entries[id] = entry
        return entry
    }

    /// A Douban cover is on screen: its TMDB title comes with the next batch unless it is known or on its way.
    func want(_ item: DoubanCatalog.Item) {
        guard !asked.contains(item.id) else { return }
        asked.insert(item.id)
        wanted.append(item)
        guard flush == nil else { return }
        flush = Task { [weak self] in
            // A moment for the rest of the row to ask too: one request for the row.
            try? await Task.sleep(for: .milliseconds(200))
            await self?.run()
        }
    }

    private func run() async {
        var retried = 0
        while !wanted.isEmpty {
            let batch = Array(wanted.prefix(DoubanCatalog.matchesPerRequest))
            wanted.removeFirst(batch.count)
            do {
                let found = try await DoubanCatalog.tmdbMatches(batch)
                for (id, match) in found.matches {
                    let entry = entry(id)
                    if entry.match != match { entry.match = match }
                    entry.known = true
                }
                let pending = batch.filter { found.pending.contains($0.id) }
                guard !pending.isEmpty else { continue }
                if retried < Self.retries {
                    retried += 1
                    wanted += pending
                    try? await Task.sleep(for: .seconds(1.5))
                } else {
                    for item in pending { asked.remove(item.id) }
                }
            } catch {
                // Asked again when the cover next appears.
                for item in batch { asked.remove(item.id) }
            }
        }
        flush = nil
    }
}

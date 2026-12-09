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
/// has its own observable entry, so a batch landing redraws only the covers it is about.
@MainActor final class AudienceStore {
    static let shared = AudienceStore()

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
        entries[work] = entry
        return entry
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
            } catch {
                // Asked again when the cover next appears.
                for work in batch { fetched[work] = nil }
            }
        }
        flush = nil
    }
}

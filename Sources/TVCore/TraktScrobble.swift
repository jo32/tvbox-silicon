import Foundation

// MARK: Trakt scrobbling (#2957)
// While a movie or an episode that matched TMDB plays, Trakt hears when it starts, pauses and stops, with how far in it
// is; it marks the video watched when it stops at 80% or more. Only at those player events, never on a timer, and
// nothing at all while Incognito is on.

public enum TraktScrobble {
    public enum Action: String, Codable, Sendable { case start, pause, stop }

    /// What Trakt is told about, by TMDB ID: a movie, or a show's episode in TMDB's season numbering.
    public enum Item: Codable, Hashable, Sendable {
        case movie(tmdb: Int)
        case episode(show: Int, season: Int, number: Int)

        /// QA's stand-in for a TMDB match: `movie:603` or `episode:1399:1:3` (show, season, episode).
        public init?(spec: String) {
            let words = spec.split(separator: ":").map(String.init)
            let parts = words.map { Int($0) }
            switch words.first ?? "" {
            case "movie" where parts.count == 2: guard let id = parts[1], id > 0 else { return nil }; self = .movie(tmdb: id)
            case "episode" where parts.count == 4:
                guard let show = parts[1], let season = parts[2], let number = parts[3], show > 0 else { return nil }
                self = .episode(show: show, season: season, number: number)
            default: return nil
            }
        }
    }

    /// The video's TMDB match, as the online intro and outro lookup names it: a movie, or an episode whose number
    /// maps onto TMDB's season. Nil for a match it can't name safely; better nothing on Trakt than the wrong episode.
    public static func item(match: TMDBMatch.Match, details: TMDBMatch.Details?, episodeName: String) -> Item? {
        guard let media = PlaybackSkipLookup.Media(match: match, details: details, episodeName: episodeName, duration: 1),
              let id = media.tmdbID else { return nil }
        if media.isMovie { return .movie(tmdb: id) }
        guard let season = media.season, let episode = media.episode else { return nil }
        return .episode(show: id, season: season, number: episode)
    }

    /// How far in, in percent as Trakt takes it; nil without a length (a live stream).
    public static func progress(position: Double, duration: Double) -> Double? {
        guard position.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(100, max(0, position / duration * 100))
    }

    /// The JSON body of /scrobble/start, /pause and /stop.
    public static func body(_ item: Item, progress: Double) -> Data {
        var object: [String: Any] = ["progress": (min(100, max(0, progress)) * 100).rounded() / 100]
        switch item {
        case .movie(let id):
            object["movie"] = ["ids": ["tmdb": id]]
        case .episode(let show, let season, let number):
            object["show"] = ["ids": ["tmdb": show]]
            object["episode"] = ["season": season, "number": number]
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}

/// One player's video, from Trakt's side: which player events become scrobbles. A start once it plays (again), a pause
/// only after a start, a stop once at the end or on closing. Buffering, seeking and a second play in a row send nothing.
public struct TraktScrobbleSession: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        case playing
        case paused
        /// Played to the end.
        case ended
        /// Closed, or moved on to another video.
        case closed
    }

    public private(set) var last: TraktScrobble.Action?
    public init() {}

    /// The scrobble the event calls for, if any.
    public mutating func next(_ event: Event, progress: Double) -> TraktScrobble.Action? {
        let action: TraktScrobble.Action?
        switch event {
        case .playing: action = last == .start ? nil : .start
        // The player also pauses as the video ends; the stop that follows says it.
        case .paused: action = last == .start && progress < 99 ? .pause : nil
        case .ended, .closed: action = last == .start || last == .pause ? .stop : nil
        }
        if let action { last = action }
        return action
    }
}

/// Where the player's video can be found on TMDB: its match's key (TMDBMatchStore), and the episode's name for its number.
public struct TraktPlayback: Hashable, Sendable {
    public let matchKey: String
    public let episodeName: String
    /// Set instead of a match (QA).
    public let item: TraktScrobble.Item?

    public init(matchKey: String, episodeName: String, item: TraktScrobble.Item? = nil) {
        self.matchKey = matchKey
        self.episodeName = episodeName
        self.item = item
    }
}

/// Sends the scrobbles, one at a time and in order, off the main thread. A pause or stop that fails (offline, Trakt
/// busy) waits in a small queue on disk and is tried once more with the next scrobble; a late start would claim
/// something plays now, so a failed start is dropped.
public actor TraktScrobbler {
    public static let shared = TraktScrobbler()
    public typealias Resolver = @Sendable (TraktPlayback) async -> TraktScrobble.Item?

    struct Report: Sendable {
        let action: TraktScrobble.Action
        let playback: TraktPlayback
        let progress: Double
    }

    struct Pending: Codable, Equatable {
        let action: TraktScrobble.Action
        let item: TraktScrobble.Item
        let progress: Double
        let date: Date
    }

    enum Outcome: Equatable { case done, retry, drop }

    private let account: TraktAccount
    private let incognito: Incognito
    private let queueURL: URL
    private let resolve: Resolver
    private let now: @Sendable () -> Date
    private let reports: AsyncStream<Report>.Continuation
    /// Items found so far, by video; not one that wasn't found, since the match may come in later.
    private var found: [TraktPlayback: TraktScrobble.Item] = [:]
    static let queueLimit = 20
    /// A queued scrobble older than this is let go: it no longer says anything true about now.
    static let queueAge: TimeInterval = 3 * 24 * 3600

    public init(account: TraktAccount = .shared, incognito: Incognito = .shared, queueURL: URL? = nil,
                resolve: @escaping Resolver = TraktScrobbler.lookUp, now: @escaping @Sendable () -> Date = { Date() }) {
        self.account = account
        self.incognito = incognito
        self.queueURL = queueURL ?? URL.keptFiles
            .appending(path: "trakt-scrobbles.json")
        self.resolve = resolve
        self.now = now
        let (stream, continuation) = AsyncStream.makeStream(of: Report.self)
        reports = continuation
        Task { [weak self] in
            for await report in stream {
                guard let self else { return }
                await self.process(report)
            }
        }
    }

    /// From the player, on the main thread: returns at once; the work happens on this actor, in order.
    public nonisolated func report(_ action: TraktScrobble.Action, _ playback: TraktPlayback, progress: Double) {
        // What plays in Incognito isn't remembered anywhere, Trakt included (#3021).
        guard Trakt.isAvailable, incognito.remembers else { return }
        reports.yield(Report(action: action, playback: playback, progress: progress))
    }

    func process(_ report: Report) async {
        // Asked again: Incognito may have come on since the event.
        guard incognito.remembers, await account.isSignedIn else { return }
        await retryQueued()
        guard let item = await item(for: report.playback) else {
            Diagnostics.shared.record(.debug, "trakt", "\(report.action.rawValue) skipped: no TMDB match")
            return
        }
        let outcome = await send(report.action, item, progress: report.progress)
        if outcome == .retry, report.action != .start {
            enqueue(Pending(action: report.action, item: item, progress: report.progress, date: now()))
        }
    }

    private func item(for playback: TraktPlayback) async -> TraktScrobble.Item? {
        if let item = playback.item ?? found[playback] { return item }
        guard let item = await resolve(playback) else { return nil }
        if found.count > 50 { found = [:] }
        found[playback] = item
        return item
    }

    func send(_ action: TraktScrobble.Action, _ item: TraktScrobble.Item, progress: Double) async -> Outcome {
        do {
            let (_, status) = try await account.send("scrobble/\(action.rawValue)", json: TraktScrobble.body(item, progress: progress))
            Diagnostics.shared.record(.info, "trakt", "\(action.rawValue) \(Int(progress))% status=\(status)")
            switch status {
            // 409: Trakt already has this one (the same stop again within the hour).
            case 200..<300, 409:
                if action == .stop { NotificationCenter.default.post(name: .traktHistoryChanged, object: self) }
                return .done
            case 429, 500...: return .retry
            // Trakt doesn't know the title, or turned the request down: sending it again won't change that.
            default: return .drop
            }
        } catch TraktAccount.Failure.signedOut {
            return .drop
        } catch {
            Diagnostics.shared.record(.debug, "trakt", "\(action.rawValue) failed: \(error.localizedDescription)")
            return .retry
        }
    }

    // MARK: The queue

    func queued() -> [Pending] {
        guard let data = try? Data(contentsOf: queueURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([Pending].self, from: data)) ?? []
    }

    private func save(_ queue: [Pending]) {
        if queue.isEmpty { try? FileManager.default.removeItem(at: queueURL); return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try? FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(queue).write(to: queueURL, options: .atomic)
    }

    private func enqueue(_ pending: Pending) {
        save(Array((queued() + [pending]).suffix(Self.queueLimit)))
    }

    /// Each queued scrobble gets its one more try, whatever comes of it.
    private func retryQueued() async {
        let queue = queued()
        guard !queue.isEmpty else { return }
        save([])
        for pending in queue where now().timeIntervalSince(pending.date) < Self.queueAge {
            _ = await send(pending.action, pending.item, progress: pending.progress)
        }
    }

    /// The video's match as the player's online intro and outro lookup finds it: the viewer's choice, else the kept answer.
    public static func lookUp(_ playback: TraktPlayback) async -> TraktScrobble.Item? {
        let choice = await TMDBMatchStore.shared.choice(for: playback.matchKey)
        let answer = await TMDBMatchStore.shared.kept(for: playback.matchKey)
        guard let match = PlaybackSkipLookup.Media.match(answer: answer, choice: choice) else { return nil }
        return TraktScrobble.item(match: match, details: answer?.details, episodeName: playback.episodeName)
    }
}

import Foundation

// MARK: Watch progress on Emby, Jellyfin and Plex servers (#3658)
// While a server's film or episode plays, the server hears where playback is: when it starts, every 10 seconds while it
// plays, when it pauses and when it stops, so the server's own apps carry on from there and mark it watched. A file
// opened again starts where the server says, unless this device played it more recently.

/// A film or episode of an Emby, Jellyfin or Plex server.
public struct MediaServerItem: Hashable, Sendable {
    public let server: AListServer
    public let id: String
    public init(server: AListServer, id: String) { self.server = server; self.id = id }

    /// The item a Cloud Files drive's file is, when the drive is a media server.
    public init?(drive: CloudFilesDrive, id: String) {
        guard case .alist(let server) = drive, server.isEmby || server.isPlex, !id.isEmpty else { return nil }
        self.init(server: server, id: id)
    }
}

/// Where the server says the viewer is in an item.
public struct MediaServerState: Equatable, Sendable {
    public var position: Double
    public var duration: Double?
    public var watched: Bool
    /// When it was last played, by the server's clock.
    public var updatedAt: Date?
    public init(position: Double, duration: Double? = nil, watched: Bool = false, updatedAt: Date? = nil) {
        self.position = position; self.duration = duration; self.watched = watched; self.updatedAt = updatedAt
    }

    /// The position to start at by the server's word: none for a watched item, a start in its first seconds or one at
    /// its very end.
    public var resumePosition: Double? {
        guard !watched, position.isFinite, position >= MediaServerResume.minimum else { return nil }
        if let duration, duration > 0, position >= duration * MediaServerResume.finished { return nil }
        return position
    }
}

/// Where an item starts: this device's position, or the server's when the server's is newer.
public enum MediaServerResume {
    /// Positions before this are a start.
    static let minimum: Double = 5
    /// Past this share the item is over, not part-watched.
    static let finished = 0.95
    /// The server's clock and this device's may disagree by this much; within it this device's position wins.
    public static let slack: TimeInterval = 60

    /// `local` is where this device would start (0 for an item it finished) and when it saved that, nil when it has
    /// no position for the item. Nil means from the start.
    public static func position(local: Double?, localDate: Date?, server: MediaServerState?) -> Double? {
        let own = local.flatMap { $0 > 1 ? $0 : nil }
        guard let server else { return own }
        // Nothing here: the server's word, which may be another device's.
        guard local != nil else { return server.resumePosition }
        // A position kept with no date (a download's) stays; so does one as recent as the server's.
        guard let localDate, let serverDate = server.updatedAt, serverDate > localDate.addingTimeInterval(slack) else { return own }
        return server.resumePosition
    }
}

/// One report to the server.
public struct MediaServerReport: Equatable, Sendable {
    public enum Event: String, Sendable {
        /// Playback started.
        case start
        /// Still playing, further on.
        case progress
        case pause
        /// Playing again after a pause.
        case resume
        /// Stopped: closed, moved on, or played to the end.
        case stop
    }
    public let event: Event
    public let position: Double
    public let duration: Double
    /// Past 90% for the first time: Plex marks it watched (`/:/scrobble`).
    public let watched: Bool
    public init(event: Event, position: Double, duration: Double, watched: Bool = false) {
        self.event = event; self.position = position; self.duration = duration; self.watched = watched
    }
}

/// One player's item, from the server's side: which player events become reports. A start once it plays, then a
/// report every `interval` while it plays, one on each pause and on playing again, and a stop at the end or on
/// closing. Nothing before it starts, and nothing twice for the same pause.
public struct MediaServerReportSession: Equatable, Sendable {
    public enum Event: Sendable, Equatable {
        case playing
        case paused
        /// The player's clock: once a second.
        case tick
        /// Played to the end.
        case ended
        /// Closed, or moved on to another video.
        case closed
    }

    public static let interval: TimeInterval = 10
    /// The share of an item that counts as watched.
    public static let watchedShare = 0.9
    public private(set) var started = false
    public private(set) var paused = false
    public private(set) var markedWatched = false
    private var lastSent: Date?
    public init() {}

    public mutating func next(_ event: Event, position: Double, duration: Double, now: Date) -> MediaServerReport? {
        guard position.isFinite, duration.isFinite, duration > 0 else { return nil }
        let position = min(max(0, event == .ended ? duration : position), duration)
        let kind: MediaServerReport.Event
        switch event {
        case .playing:
            if !started { kind = .start; started = true }
            else if paused { kind = .resume }
            else { return nil }
            paused = false
        case .tick:
            guard started, !paused, lastSent.map({ now.timeIntervalSince($0) >= Self.interval }) ?? true else { return nil }
            kind = .progress
        case .paused:
            // The player also pauses as the video ends; the stop that follows says it.
            guard started, !paused, position < duration * 0.99 else { return nil }
            kind = .pause; paused = true
        case .ended, .closed:
            guard started else { return nil }
            kind = .stop
        }
        lastSent = now
        let watched = !markedWatched && position >= duration * Self.watchedShare
        if watched { markedWatched = true }
        if kind == .stop { started = false; paused = false; lastSent = nil }
        return MediaServerReport(event: kind, position: position, duration: duration, watched: watched)
    }
}

/// Sends the reports, one at a time and in order, off the main thread. One that fails is let go: the next one says
/// where playback is anyway. Nothing is sent while Incognito is on.
public actor MediaServerReporter {
    public static let shared = MediaServerReporter()
    public typealias Sender = @Sendable (MediaServerItem, MediaServerReport) async throws -> Void

    struct Job: Sendable { let item: MediaServerItem; let report: MediaServerReport }
    private let incognito: Incognito
    private let sender: Sender
    private let jobs: AsyncStream<Job>.Continuation

    public init(incognito: Incognito = .shared, sender: @escaping Sender = MediaServerReporter.send) {
        self.incognito = incognito
        self.sender = sender
        let (stream, continuation) = AsyncStream.makeStream(of: Job.self)
        jobs = continuation
        Task { [weak self] in
            for await job in stream {
                guard let self else { return }
                await self.process(job)
            }
        }
    }

    /// From the player, on the main thread: returns at once.
    public nonisolated func report(_ report: MediaServerReport, for item: MediaServerItem) {
        guard incognito.remembers else { return }
        jobs.yield(Job(item: item, report: report))
    }

    private func process(_ job: Job) async {
        guard incognito.remembers else { return }
        do { try await sender(job.item, job.report) }
        catch { Diagnostics.shared.record(.debug, "files", "server progress \(job.report.event.rawValue) failed: \(error.localizedDescription)") }
    }

    public static func send(_ item: MediaServerItem, _ report: MediaServerReport) async throws {
        if item.server.isPlex { try await Plex.shared.report(item.server, id: item.id, report) }
        else if item.server.isEmby { try await Emby.shared.report(item.server, id: item.id, report) }
    }
}

/// Which server item an address the player opens plays. Cloud Files' own `tvbox-files:` addresses name it; a stream
/// address a server's source handed over is remembered when it is made (`CloudFiles.stream`).
public enum MediaServerPlayback {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var streams: [String: MediaServerItem] = [:]
    static let limit = 64

    static func remember(_ url: URL, _ item: MediaServerItem) {
        lock.withLock {
            if streams.count >= limit { streams.removeAll() }
            streams[url.absoluteString] = item
        }
    }

    public static func item(for url: URL) -> MediaServerItem? {
        if CloudFiles.isFile(url) {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let key = items.first(where: { $0.name == "drive" })?.value, let id = items.first(where: { $0.name == "id" })?.value,
                  let drive = CloudFiles.drive(key: key) else { return nil }
            return MediaServerItem(drive: drive, id: id)
        }
        return lock.withLock { streams[url.absoluteString] }
    }

    /// Where the server says the viewer is in the item; nil when it doesn't answer within `wait` seconds, so a slow
    /// server never holds up playback for long.
    public static func state(_ item: MediaServerItem, wait: TimeInterval = 4) async -> MediaServerState? {
        await withTaskGroup(of: MediaServerState?.self) { group in
            group.addTask {
                do {
                    if item.server.isPlex { return try await Plex.shared.state(item.server, id: item.id) }
                    return try await Emby.shared.state(item.server, id: item.id)
                } catch {
                    Diagnostics.shared.record(.debug, "files", "server position not read: \(error.localizedDescription)")
                    return nil
                }
            }
            group.addTask { try? await Task.sleep(for: .seconds(wait)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

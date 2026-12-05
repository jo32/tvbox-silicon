import Foundation

/// A player waiting for bytes that stopped coming, with nothing failing to say so (#2109), or downloading megabytes
/// while playback and the forward buffer stay frozen (such as a tvOS AVPlayer seek deadlock on dense MP4 sample tables).
public struct SilentStall: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Hardly any bytes arrived for `limit` seconds (#2109).
        case silent
        /// Megabytes kept arriving while playback position and buffered ahead made no headway.
        case unbuffered
    }

    /// Long enough for a drive that pauses between connections (the stream's request timeout is 20 s, its retries
    /// a few seconds), short of the minute viewers waited before giving up.
    public static let limit: TimeInterval = 25
    /// Bytes that count as coming in again: a fraction of a second of any video worth waiting for.
    public static let progress: Int64 = 64 * 1024
    /// How long a waiting player may keep downloading without buffering ahead before it counts as stuck.
    public static let unbufferedLimit: TimeInterval = 15
    /// Minimum bytes received during `unbufferedLimit` to distinguish an active deadlock from a quiet network wait.
    public static let unbufferedBytes: Int64 = 8 << 20
    /// Minimum forward buffer (seconds) indicating the player is genuinely reading ahead rather than frozen.
    public static let unbufferedHeadroom: TimeInterval = 2

    private var since: TimeInterval?
    private var bytes: Int64 = -1
    private var unbufferedSince: TimeInterval?
    private var unbufferedStartBytes: Int64 = -1
    private var unbufferedPosition = Double.nan
    private var unbufferedAhead = 0.0

    public init() {}

    /// Whether the player has waited `limit` seconds for data with almost no bytes arriving: `waiting` while it waits to play
    /// (not paused, not seeking), `received` the bytes the stream has received so far, `now` a monotonic clock in
    /// seconds. True once per stall: the count starts again after it.
    public mutating func update(waiting: Bool, received: Int64, now: TimeInterval) -> Bool {
        guard waiting else { since = nil; bytes = received; return false }
        guard let start = since, received - bytes < Self.progress else {
            since = now; bytes = received
            return false
        }
        guard now - start >= Self.limit else { return false }
        since = nil
        return true
    }

    /// Classifies both silent stalls and active-download deadlocks where `position` and buffered `ahead` make no headway.
    public mutating func update(waiting: Bool, unbufferedWaiting: Bool? = nil,
                                received: Int64, position: Double, ahead: Double, now: TimeInterval) -> Reason? {
        if update(waiting: waiting, received: received, now: now) {
            clearUnbuffered()
            return .silent
        }
        guard unbufferedWaiting ?? waiting, position.isFinite, ahead.isFinite, ahead < Self.unbufferedHeadroom else {
            clearUnbuffered()
            return nil
        }
        let clampedAhead = max(0, ahead)
        guard let start = unbufferedSince,
              received >= unbufferedStartBytes,
              abs(position - unbufferedPosition) < 0.5,
              clampedAhead < unbufferedAhead + 0.5 else {
            unbufferedSince = now
            unbufferedStartBytes = received
            unbufferedPosition = position
            unbufferedAhead = clampedAhead
            return nil
        }
        guard now - start >= Self.unbufferedLimit,
              received - unbufferedStartBytes >= Self.unbufferedBytes else { return nil }
        clearUnbuffered()
        since = nil
        return .unbuffered
    }

    /// Forgets the wait (a new item, a reopening).
    public mutating func reset() {
        since = nil; bytes = -1
        clearUnbuffered()
    }

    private mutating func clearUnbuffered() {
        unbufferedSince = nil
        unbufferedStartBytes = -1
        unbufferedPosition = .nan
        unbufferedAhead = 0
    }
}

import Foundation

/// A player waiting for bytes that stopped coming, with nothing failing to say so (#2109). A 4–7 GB drive file showed
/// 努力加载 at 0 bytes/s for 35–80 s at a time on a working network: no chunk finished, retried, timed out or was
/// refused, so neither the stream's own retries nor the failure chain (`PlaybackDropRecovery`, `PlaybackRescue`)
/// ran, and only closing the player and opening the episode again played on. Fed once a second, this says when the
/// wait has gone on `limit` seconds with next to nothing arriving (less than `progress`, so a connection that
/// trickles a byte now and then counts too): the player then opens the episode again where it was.
public struct SilentStall: Sendable, Equatable {
    /// Long enough for a drive that pauses between connections (the stream's request timeout is 20 s, its retries
    /// a few seconds), short of the minute viewers waited before giving up.
    public static let limit: TimeInterval = 25
    /// When the player asks its stream for nothing either: no server can answer that, so there is nothing to wait for
    /// (#11245: after a jump in a drive file, 25 s of a still picture before it was opened again).
    public static let unaskedLimit: TimeInterval = 8
    /// Bytes that count as coming in again: a fraction of a second of any video worth waiting for.
    public static let progress: Int64 = 64 * 1024

    private var since: TimeInterval?
    private var bytes: Int64 = -1
    private var unaskedSince: TimeInterval?

    public init() {}

    /// Whether the player has waited `limit` seconds for data with almost no bytes arriving: `waiting` while it waits to play
    /// (not paused, not seeking), `received` the bytes the stream has received so far, `now` a monotonic clock in
    /// seconds, `asking` whether the player has a request open. True once per stall: the count starts again after it.
    public mutating func update(waiting: Bool, received: Int64, asking: Bool = true, now: TimeInterval) -> Bool {
        guard waiting else { since = nil; unaskedSince = nil; bytes = received; return false }
        unaskedSince = asking ? nil : unaskedSince ?? now
        guard let start = since, received - bytes < Self.progress else {
            since = now; bytes = received
            if !asking { unaskedSince = now }
            return false
        }
        guard now - start >= Self.limit || unaskedSince.map({ now - $0 >= Self.unaskedLimit }) == true else { return false }
        since = nil; unaskedSince = nil
        return true
    }

    /// Forgets the wait (a new item, a reopening).
    public mutating func reset() { since = nil; unaskedSince = nil; bytes = -1 }

    /// Whether a quiet stream at `url` is reopened where it was: a drive file (`CloudStreams`), an episode with other lines
    /// to move on to, and a file streamed straight from a server (#6493: an Apple TV MP4 whose server stopped sending
    /// every ten minutes or so played on only once the episode was opened again). The app's own servers on this device
    /// (the remuxer, the local media server) have their own recovery and are left to it. `relay`: the address on this
    /// device is a source's own relay, which goes quiet with the server behind it, and nothing else notices (#10466: a
    /// drive file waited at 0 bytes/s for two minutes, until the viewer closed it).
    public static func watches(_ url: URL, lines: Int, relay: Bool = false) -> Bool {
        if url.scheme == CloudStreams.scheme || lines > 1 || relay { return true }
        guard url.scheme == "http" || url.scheme == "https", url.host() != nil else { return false }
        return !LoopbackPlaylist.isLoopback(url)
    }
}

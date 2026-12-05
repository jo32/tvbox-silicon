import Foundation

/// A player that waits at one position while the video keeps coming in faster than it plays (#4716). On an Apple TV
/// 4K (1st gen), a drive's 4K H.264 transcode opened, showed its first frame and then sat on it for 15 minutes while
/// 3–4 GB arrived at twice its bitrate. Nothing failed, and the other watches don't see this wait: `SilentStall` looks
/// for bytes that stopped coming, `LineWait` for a line that isn't ready yet. The viewer saw 正在缓冲 until giving up.
/// Fed once a second, this says when the wait has gone on `limit` seconds at the same position while at least that
/// many seconds of video came in: more waiting won't play it, so the player tries another line or says so.
public struct StuckPlayback: Sendable, Equatable {
    /// Far past any wait for a buffer to fill: by then at least a minute of video is in.
    public static let limit: TimeInterval = 60
    /// How far the position moves when it plays on (or the viewer seeks): the wait starts again.
    static let moved: Double = 1

    private var since: TimeInterval?
    private var position: Double = 0
    private var bytes: Int64 = 0

    public init() {}

    /// `waiting` while the player waits to play (not paused, seeking or restoring a position), `position` its time in
    /// seconds, `received` the bytes the stream received so far, `required` the bytes a second the video needs (nil
    /// when not known: never a stall then), `now` a monotonic clock in seconds. True once per stall.
    public mutating func update(waiting: Bool, position: Double, received: Int64, required: Double?, now: TimeInterval) -> Bool {
        guard waiting, position.isFinite, let required, required > 0 else { since = nil; return false }
        guard let start = since, abs(position - self.position) < Self.moved, received >= bytes else {
            since = now; self.position = position; bytes = received
            return false
        }
        let waited = now - start
        // A slow download waits as long, but brings in less than it plays: buffering, which may yet play.
        guard waited >= Self.limit, Double(received - bytes) >= required * waited else { return false }
        since = nil
        return true
    }

    /// Forgets the wait (a new item).
    public mutating func reset() { since = nil }
}

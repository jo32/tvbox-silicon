import Foundation

/// A drive's original that comes in too slowly to play (#10035). Aliyun Drive sent a 4K film at 10 MB/s for the first
/// 300 MB, then at 0.2 MB/s, a fresh link and more connections no faster: the picture stood still for good, though
/// the drive's own smaller copy of the video was there. Fed once a second, this says when the player has waited
/// `limit` seconds of the last `window`; a jump or the opening alone doesn't wait that long on a drive that keeps up.
public struct SlowOriginal: Sendable, Equatable {
    public static let limit: TimeInterval = 20
    public static let window: TimeInterval = 120

    private var waits: [Wait] = []
    private var last: TimeInterval?
    private var file: URL?
    private struct Wait: Sendable, Equatable { let at: TimeInterval, seconds: TimeInterval }

    public init() {}

    /// `waiting` while the player waits for `file`'s bytes (not paused), `now` a monotonic clock in seconds. True once,
    /// then the count starts again.
    public mutating func update(waiting: Bool, file: URL, now: TimeInterval) -> Bool {
        if file != self.file { self = SlowOriginal(); self.file = file }
        defer { last = waiting ? now : nil }
        // A gap in the feed (the app was suspended) is no wait.
        if waiting, let last { waits.append(Wait(at: now, seconds: min(2, max(0, now - last)))) }
        waits.removeAll { now - $0.at > Self.window }
        guard waits.reduce(0, { $0 + $1.seconds }) >= Self.limit else { return false }
        waits = []
        return true
    }
}

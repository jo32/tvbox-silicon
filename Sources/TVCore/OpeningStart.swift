import Foundation

/// How fast an opening video comes in, read from the item's loaded time ranges (#3796). AVFoundation counts a
/// segment's bytes only once the whole segment is in, but it parses media as it arrives: the loaded range grows while
/// a slow server is still sending the first segment. Fed once a second from when the player starts opening, this tells
/// the waiting screen that video is arriving, and says when it arrives fast enough to start on a short buffer.
///
/// Left to choose its own buffer, AVPlayer isn't even ready to play until the first segment and a margin past it are
/// in: 7.2 s for an 8 s, 1.6 MB segment at 300 KB/s, against 2.2 s when asked for 2 s. Started that early on a
/// server slower than the video, it stalls right after the first frame (30 s at 180 KB/s), so it starts early only
/// once the video has come in at least as fast as time passed since the player started opening (connecting and the
/// playlist count against it), with `minimumLoaded` seconds in, and the last two seconds kept up too.
public struct OpeningStart: Sendable {
    /// The forward buffer AVPlayer is asked for once the stream keeps up; automatic again as soon as it plays.
    public static let buffer: TimeInterval = 2
    /// Seconds of video per second since opening. The loaded range lags the bytes (AVPlayer parses the end of a
    /// segment once all of it is in), so this reads low: 1.0–1.2 by 3 s at 300 KB/s for a video needing 200 KB/s,
    /// 0.6–0.7 at 180 KB/s.
    public static let pace = 1.0
    /// Seconds of video in before the short buffer is asked for: a second more than it.
    static let minimumLoaded: TimeInterval = 3
    /// What each of the last two seconds must have brought: a server that sends its first megabyte at once and then
    /// trickles (nginx's limit_rate_after) averages fast for a while after the burst.
    static let recentPace = 0.75

    /// Seconds of video in ahead of the play position, at the last sample.
    public private(set) var loaded: TimeInterval = 0
    /// Seconds of video per second since the player started opening, or since the position moved; nil before a sample.
    public private(set) var pace: Double?
    private var since: TimeInterval?
    private var samples: [(time: TimeInterval, loaded: TimeInterval)] = []

    public init() {}

    /// `loaded`: seconds of video in ahead of the play position; `now`: a monotonic clock in seconds, first fed when the
    /// player starts opening. True when the stream keeps up as described above: time to ask for the short buffer.
    public mutating func update(loaded: TimeInterval, now: TimeInterval) -> Bool {
        self.loaded = loaded.isFinite ? max(0, loaded) : 0
        if since == nil { since = now }
        // The position moved past what was in (a resume's seek): count from the sample before.
        if let last = samples.last, self.loaded < last.loaded { since = last.time; samples.removeAll() }
        samples.append((now, self.loaded))
        if samples.count > 3 { samples.removeFirst() }
        guard let since, now > since else { pace = nil; return false }
        pace = self.loaded / (now - since)
        guard samples.count == 3, self.loaded >= Self.minimumLoaded, (pace ?? 0) >= Self.pace else { return false }
        return zip(samples, samples.dropFirst()).allSatisfy { earlier, later in
            later.time > earlier.time && (later.loaded - earlier.loaded) / (later.time - earlier.time) >= Self.recentPace
        }
    }
}

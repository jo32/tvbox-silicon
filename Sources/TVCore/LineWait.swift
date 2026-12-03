import Foundation

/// Whether a channel line that isn't ready to play yet should give way to the channel's next line (#679). Every line
/// used to get 15 s: a dead IPTV address can keep AVPlayer waiting a minute before it says so. But AVPlayer isn't
/// ready on a slow server either while the first segments still come in, so a line that was loading was cut off at the
/// same 15 s as a dead one, and once every line was tried the player stayed on the last, dead or not.
///
/// Fed once a second with the seconds of video in ahead of the play position (the loaded time ranges `OpeningStart`
/// reads) and the bytes counted so far, it gives up on a line:
/// - at `deadline`, when nothing at all came from it (`silent`), as before;
/// - past `deadline`, when video came and then stopped for `stallLimit` (`stalled`);
/// - past `deadline`, when video comes slower than it plays (`tooSlow`): both over the last `window` and since it began
///   to come, under `keepUp`. AVPlayer then holds off until most of the video is in: in the throttle rig, a 96 s video
///   coming in at 0.77 s a second showed its first frame after 80 s, at 0.9 after 66 s; a live stream never gets there.
/// - at `limit`, when it still isn't ready however it loads (`tooSlow`).
/// A line keeping up starts by itself well before that: within 5 s at 1.06 (`OpeningStart`).
public struct LineWait: Sendable {
    public enum Verdict: Equatable, Sendable {
        case wait
        case next(Reason)
    }

    public enum Reason: String, Sendable {
        /// Nothing came in by `deadline`.
        case silent
        /// Video came in, then nothing for `stallLimit`.
        case stalled
        /// Video comes slower than it plays, or the line still isn't ready at `limit`.
        case tooSlow
    }

    /// The earliest a line is given up on for not being ready, and the latest one nothing came from keeps its turn.
    public static let deadline: TimeInterval = 15
    /// Past `deadline`, how long a line that brought video may go without bringing more.
    public static let stallLimit: TimeInterval = 8
    /// The longest a line that keeps loading keeps its turn, from when it started opening.
    public static let limit: TimeInterval = 60
    /// Seconds of video per second below which a line comes in slower than its video plays.
    public static let keepUp = 0.95
    /// The recent pace is measured over this many seconds, once video has come in for that long.
    static let window: TimeInterval = 6

    /// Seconds since the line started opening, at the last sample.
    public private(set) var elapsed: TimeInterval = 0
    /// Seconds of video in per second over the last `window`; nil until video has come in for that long.
    public private(set) var pace: Double?
    /// The same since video began to come (or since the position last moved); nil with `pace`.
    public private(set) var overallPace: Double?
    private var opened: TimeInterval?
    /// When the line last brought something.
    private var lastProgress: TimeInterval?
    /// The sample before video began to come in (or the one the position moved at): what `overallPace` counts from.
    private var base: (time: TimeInterval, loaded: TimeInterval)?
    private var last: (time: TimeInterval, loaded: TimeInterval, received: Int64)?
    private var samples: [(time: TimeInterval, loaded: TimeInterval)] = []

    public init() {}

    /// `loaded`: seconds of video in ahead of the play position; `received`: bytes counted so far; `now`: a monotonic
    /// clock in seconds, first fed when the line starts opening.
    public mutating func update(loaded: TimeInterval, received: Int64, now: TimeInterval) -> Verdict {
        let loaded = loaded.isFinite ? max(0, loaded) : 0
        if opened == nil { opened = now }
        if let last {
            if loaded < last.loaded {
                // The position moved past what was in (a resume's seek): the pace counts from here.
                samples.removeAll()
                if base != nil { base = (now, loaded) }
            } else if loaded > last.loaded {
                if base == nil { base = (last.time, last.loaded) }
                lastProgress = now
            }
            if received > last.received { lastProgress = now }
        } else if loaded > 0 || received > 0 {
            lastProgress = now
            if loaded > 0 { base = (now, 0) }
        }
        last = (now, loaded, received)
        samples.append((now, loaded))
        samples.removeAll { now - $0.time > Self.window + 0.5 }
        measure(now)
        guard let opened else { return .wait }
        elapsed = now - opened
        guard elapsed >= Self.deadline else { return .wait }
        guard let lastProgress else { return .next(.silent) }
        if now - lastProgress >= Self.stallLimit { return .next(.stalled) }
        if elapsed >= Self.limit { return .next(.tooSlow) }
        // Too soon after the video began to come to tell its pace; a dip in the last seconds alone is no verdict.
        guard let pace, let overallPace, max(pace, overallPace) < Self.keepUp else { return .wait }
        return .next(.tooSlow)
    }

    /// Both paces, once video has come in for `window`.
    private mutating func measure(_ now: TimeInterval) {
        pace = nil; overallPace = nil
        guard let base, now - base.time >= Self.window - 0.5,
              let first = samples.first(where: { $0.time >= base.time }), let latest = samples.last,
              latest.time - first.time >= Self.window - 0.5 else { return }
        pace = (latest.loaded - first.loaded) / (latest.time - first.time)
        overallPace = (latest.loaded - base.loaded) / (latest.time - base.time)
    }
}

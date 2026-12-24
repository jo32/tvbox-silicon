import Foundation

/// The brief feedback for a sequence of relative seeks. Report the requested landing point, not a promise that
/// the decoder has already reached it. A second seek sent while the first is still pending may ask for the same
/// point; use the latest actual target rather than adding a step which the engine never requested.
public struct SeekFeedback: Sendable {
    public struct Sample: Equatable, Sendable {
        public let delta: Double
        public let target: Double
        public let duration: Double

        public var text: String {
            let seconds = min(Double(Int32.max), abs(delta)).rounded()
            let sign = delta < 0 ? "−" : "+"
            let pattern: Duration.TimeFormatStyle.Pattern = duration >= 3600 ? .hourMinuteSecond : .minuteSecond
            return "\(sign)\(Int(seconds))s · \(Duration.seconds(target).formatted(.time(pattern: pattern))) / \(Duration.seconds(duration).formatted(.time(pattern: pattern)))"
        }
    }

    public static let interval: TimeInterval = 1.2
    private var previous: (delta: Double, start: Double, target: Double, duration: Double, at: TimeInterval)?

    public init() {}

    /// Both the starting clock and the target can be unchanged while an AVPlayer seek is resolving. A fresh
    /// clock away from the earlier request (for instance after scrubbing) starts a new burst instead.
    public mutating func record(from current: Double, to target: Double, duration: Double, at now: TimeInterval) -> Sample? {
        guard current.isFinite, target.isFinite, duration.isFinite, duration > 0,
              duration < Double(Int32.max), now.isFinite else {
            reset()
            return nil
        }
        let start = max(0, min(duration, current))
        let end = max(0, min(duration, target))
        let delta: Double
        if let previous, now >= previous.at, now - previous.at <= Self.interval,
           abs(duration - previous.duration) < 0.1 {
            if abs(start - previous.target) <= 2 {
                // The previous request landed: don't include ordinary playback between button presses.
                delta = previous.delta + end - start
            } else if abs(start - previous.start) <= 2 {
                // The engine still reports the starting clock; only the change in the requested landing point counts.
                delta = previous.delta + end - previous.target
            } else {
                delta = end - start
            }
        } else {
            delta = end - start
        }
        let bounded = min(duration, max(-duration, delta))
        previous = (bounded, start, end, duration, now)
        return Sample(delta: bounded, target: end, duration: duration)
    }

    public mutating func reset() { previous = nil }
}

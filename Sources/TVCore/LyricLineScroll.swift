import Foundation

/// How a floating lyric line too wide for its place moves across it (#9434): it holds, then scrolls evenly until its end
/// shows. A line whose own time is known moves fast enough to be read to its end before the next one comes.
public struct LyricLineScroll: Equatable, Sendable {
    public let overflow: Double
    /// Seconds still before it moves.
    public let hold: Double
    /// Points (or pixels) a second.
    public let speed: Double

    /// `overflow`: how much wider the line is than its place; `seconds`: until the next line, if known; `pace`: the
    /// slowest it moves.
    public init(overflow: Double, seconds: Double?, pace: Double) {
        let overflow = max(0, overflow)
        self.overflow = overflow
        let own = seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        hold = min(1.2, (own ?? 4.8) * 0.25)
        speed = max(pace, own.map { overflow / max(0.25, $0 * 0.5) } ?? 0)
    }

    /// Seconds from the line showing until its end does.
    public var duration: Double { hold + overflow / speed }
    /// How far it has moved `elapsed` seconds after it showed.
    public func shift(at elapsed: Double) -> Double { min(overflow, max(0, elapsed - hold) * speed) }
}

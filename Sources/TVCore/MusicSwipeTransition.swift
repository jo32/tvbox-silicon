import Foundation

/// The mini-player's horizontal swipe (#2117). Playback remains the existing queue operation; this only interprets
/// the gesture and provides enough travel to send the old label out of the clip.
public enum MusicSwipeTransition {
    public enum Direction: Equatable, Sendable {
        case next, previous

        /// The outgoing label's signed distance; its successor enters from the opposite side.
        public func exitOffset(width: Double, drag: Double) -> Double {
            let distance = max(120, max(width.isFinite ? width : 0, drag.isFinite ? abs(drag) : 0))
            return self == .next ? -distance : distance
        }
    }

    /// A deliberate sideways swipe. At a queue edge (or when the gesture is too short), it returns in place.
    public static func direction(dx: Double, dy: Double, canNext: Bool, hasPrevious: Bool) -> Direction? {
        guard dx.isFinite, dy.isFinite, abs(dx) > 60, abs(dx) > abs(dy) * 2 else { return nil }
        if dx < 0 { return canNext ? .next : nil }
        return hasPrevious ? .previous : nil
    }

    public static func dragOffset(dx: Double, dy: Double, canNext: Bool, hasPrevious: Bool) -> Double {
        guard dx.isFinite, dy.isFinite, abs(dx) > abs(dy) else { return 0 }
        return (dx < 0 ? canNext : hasPrevious) ? dx : dx / 4
    }
}

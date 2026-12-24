import Foundation

/// A deliberate horizontal drag across the Turntable song title; taps, vertical motion and short or diagonal
/// drags must not skip the song (#5167).
public enum TurntableTrackSwipe {
    public enum Direction: Equatable, Sendable { case previous, next }

    public static func direction(dx: Double, dy: Double) -> Direction? {
        guard dx.isFinite, dy.isFinite, abs(dx) >= 48, abs(dx) >= 1.5 * abs(dy) else { return nil }
        return dx < 0 ? .next : .previous
    }
}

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

/// Turning the Turntable deck by dragging it (#10299): the deck follows the finger, so a drag down tips the
/// view down over it (the top of the deck comes toward the viewer) and a drag up tips it back. The pitch
/// used to run against the finger on the phone, where the same drag showed the deck from below.
public enum TurntableOrbit {
    /// Degrees of pitch for a vertical drag of `dragY` points (down positive), at half the yaw's rate.
    public static func pitch(dragY: Double, degreesPerPoint: Double) -> Double {
        dragY * degreesPerPoint * 0.5
    }
}

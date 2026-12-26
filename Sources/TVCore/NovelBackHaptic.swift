import Foundation

/// Rate-limited one-shot gate for the reading page's swipe-up back haptic.
/// The reader only asks for a tap after a bottom-edge upward drag has actually committed to
/// leaving the book; scrolling, page turns, chapter switches and mis-drags never reach it.
/// The gate keeps duplicate gesture callbacks and rapid successive gestures from producing
/// more than one short, light vibration.
public struct NovelBackHaptic: Sendable {
    /// Minimum time between two delivered taps. Longer than a duplicated gesture callback,
    /// shorter than a deliberate close-and-reopen followed by another swipe up.
    public static let minimumInterval: TimeInterval = 0.35

    private var lastFired: TimeInterval?

    public init() {}

    /// Returns true at most once per `minimumInterval` for a confirmed swipe-up back at `now`.
    /// Use a monotonic clock (`ProcessInfo.processInfo.systemUptime`) so clock adjustments
    /// cannot delay or repeat the feedback.
    public mutating func shouldFire(at now: TimeInterval) -> Bool {
        guard now.isFinite else { return false }
        if let lastFired, now - lastFired < Self.minimumInterval { return false }
        lastFired = now
        return true
    }

    public mutating func reset() { lastFired = nil }
}

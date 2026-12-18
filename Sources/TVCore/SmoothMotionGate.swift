import Foundation

/// Whether source frames come too fast on screen for in-between frames (Smooth Motion): 47 fps and up, as at 2x speed
/// or from a 50/60 fps video. Read from one frame gap at a time, a single late or dropped frame (a gap twice as long)
/// read as slow enough for the next frame or so, and the interpolator was built and torn down again every 0.1 to 1 s
/// while a 30 fps short drama played at 2x: more than 1,400 restarts in one log, and a fast-draining battery (#7224).
/// So the first reading is taken once it held for a moment, and later ones only once the other side held for `hold`.
public struct SmoothMotionGate: Sendable {
    /// Frames this close together on screen gain nothing from in-between frames on a 60 Hz screen.
    public static let fastest = 1 / 47.0
    /// Seconds a reading must last before it is taken: the first one, and a change after that.
    public var firstHold = 0.25, hold = 1.0
    /// The decision: nil until the first reading held.
    public private(set) var tooFast: Bool?
    private var pending: (fast: Bool, since: Double)?

    public init() {}

    /// Takes the seconds between source frames as shown (nil: not known yet) at host time `now`, and returns the decision.
    @discardableResult
    public mutating func update(shownInterval: Double?, now: Double) -> Bool? {
        guard let shownInterval else { return tooFast }
        let fast = shownInterval <= Self.fastest
        if fast == tooFast { pending = nil; return tooFast }
        guard let pending, pending.fast == fast else {
            pending = (fast, now)
            return tooFast
        }
        if now - pending.since >= (tooFast == nil ? firstHold : hold) {
            tooFast = fast
            self.pending = nil
        }
        return tooFast
    }
}

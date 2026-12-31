import Foundation

/// A hero's page dragged sideways on the Mac, by a finger on a touch display or by the mouse: what counts as a swipe, and
/// where the page and the covers behind it go when it is let go.
public enum HeroSwipe {
    /// Sideways enough to turn the page; anything else is the page's own scrolling.
    public static func isSideways(dx: Double, dy: Double) -> Bool { abs(dx) > abs(dy) * 1.2 }

    /// The page a drag uncovers: 1 is the next, -1 the one before.
    public static func side(dx: Double) -> Int { dx < 0 ? 1 : dx > 0 ? -1 : 0 }

    /// Whether letting go here turns the page: a quarter of the way over, or a flick the same way. A flick back keeps it.
    public static func turns(dx: Double, velocity: Double, width: Double) -> Bool {
        guard width > 0, dx != 0 else { return false }
        let along = dx < 0 ? -velocity : velocity
        return along > 400 || (along > -400 && abs(dx) > width / 4)
    }

    /// Where the covers' mix ends (`HeroLoop.blend`), a hair before the whole page where that page starts the next pair:
    /// at the whole number the two covers would change places while the mix still runs.
    public static func rest(index: Int, side: Int, turns: Bool) -> Double {
        switch (side, turns) {
        case (1, true): Double(index) + 0.9999
        case (-1, true): Double(index) - 1
        case (-1, false): Double(index) - 0.0001
        default: Double(index)
        }
    }
}

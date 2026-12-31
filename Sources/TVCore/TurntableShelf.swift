import Foundation

/// Which sleeves of the turntable's shelf are drawn: the front one and a few on each side.
public enum TurntableShelf {
    public static let window = 7

    /// The records shown at `scroll`. The shelf glides, so a queue that has just become much shorter is still scrolled
    /// past its end for a moment: then its last records are shown.
    public static func visible(scroll: Float, count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let place = scroll.isFinite ? max(0, min(scroll.rounded(), Float(count - 1))) : 0
        let center = min(Int(place), count - 1)
        return Array(max(0, center - window)...min(count - 1, center + window))
    }
}

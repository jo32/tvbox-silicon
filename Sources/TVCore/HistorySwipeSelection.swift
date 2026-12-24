import CoreGraphics

/// A single swipe applies the first card's new state to each subsequently crossed card, once per swipe.
public struct HistorySwipeSelection {
    private var last: CGPoint
    private let adding: Bool
    private var visited = Set<String>()

    public init(start: CGPoint, adding: Bool) {
        last = start
        self.adding = adding
    }

    public mutating func visit(_ point: CGPoint, frames: [String: CGRect], eligible: Set<String>, selected: inout Set<String>) {
        for (id, frame) in frames where eligible.contains(id) && !visited.contains(id) {
            guard Self.crosses(frame, from: last, to: point) else { continue }
            visited.insert(id)
            if adding { selected.insert(id) } else { selected.remove(id) }
        }
        last = point
    }

    /// Clip the actual segment, rather than its bounding rectangle, so diagonals don't pick untouched cards.
    private static func crosses(_ rect: CGRect, from a: CGPoint, to b: CGPoint) -> Bool {
        guard !rect.isEmpty else { return false }
        var enter: CGFloat = 0, exit: CGFloat = 1
        for (start, delta, lower, upper) in [
            (a.x, b.x - a.x, rect.minX, rect.maxX),
            (a.y, b.y - a.y, rect.minY, rect.maxY)
        ] {
            if delta == 0 {
                if start < lower || start > upper { return false }
            } else {
                let t1 = (lower - start) / delta, t2 = (upper - start) / delta
                enter = max(enter, min(t1, t2))
                exit = min(exit, max(t1, t2))
                if enter > exit { return false }
            }
        }
        return true
    }
}

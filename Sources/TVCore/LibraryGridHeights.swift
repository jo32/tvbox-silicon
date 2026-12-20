import CoreGraphics
import Foundation

/// What the Sources page's lazy subscriptions grid (`LibraryLazyGrid`) knows of its cards' heights. A class, so the layout
/// records them as it measures without drawing the page again; it is read and written on the main thread only.
public final class LibraryGridHeights: @unchecked Sendable {
    public static let firstBuilt = 24
    /// The most contexts kept. Laying out a page asks for a few widths that aren't its own (none, half), and a rotation or
    /// a resized window adds one; past this, the one used longest ago goes.
    public static let contextsKept = 4
    /// What is known at one column width and text size.
    private struct Known {
        var measured: [AnyHashable: CGFloat] = [:]
        /// The first height measured of each kind: what the cards of that kind not built yet count as.
        var kinds: [Int: CGFloat] = [:]
        /// Every item's height, in the order of `ids`, kept between layouts: looking each one up again whenever a card
        /// was built made scrolling a long list stutter. `ids` and `kinds` are kept too, so their storage can tell
        /// whether the layout still has the same items.
        var ids: [AnyHashable] = []
        var kindsOfItems: [Int] = []
        var items: [CGFloat] = []
    }
    /// The heights at each column width and text size the grid was laid out at: a rotation, or a window being resized,
    /// measures again without forgetting the other widths' cards.
    private var known: [[CGFloat]: Known] = [:]
    /// The contexts in `known`, the one used last at the end.
    private var recent: [[CGFloat]] = []
    /// The top of each row as last placed, then the bottom of the last one plus the spacing.
    public private(set) var tops: [CGFloat] = [0]
    public private(set) var columns = 1

    public init() {}

    /// Every item's height at `context` (the column's width, then the text size), after measuring the built ones
    /// (`built`: an item's index and height).
    public func heights(ids: [AnyHashable], kinds: [Int], context asked: [CGFloat], built: [(index: Int, height: CGFloat)]) -> [CGFloat] {
        // One width comes back from layout to layout with floating-point noise (388.0, 388.00000000000006,
        // 388.0000000000002…). Kept apart, those filled the contexts, and each new one forgot every height measured: the
        // cards not built took their kind's guess again, the rows moved, the scroll view showed other rows, other cards
        // were built, and round it went without end in one update, until the system stopped the frozen app (#8131,
        // #8113, #8050, #8122). A width within a hundredth of a point of one already known is that one.
        let context = recent.last { Self.alike($0, asked) } ?? asked
        if known[context] == nil, known.count >= Self.contextsKept, let oldest = recent.first {
            // Only the context used longest ago goes, never all of them: the cards' heights at this width stay.
            known[oldest] = nil
            recent.removeFirst()
        }
        if recent.last != context {
            recent.removeAll { $0 == context }
            recent.append(context)
        }
        var heights = known.removeValue(forKey: context) ?? Known()
        defer { known[context] = heights }
        var stale = !same(ids, heights.ids) || !same(kinds, heights.kindsOfItems)
        for (index, height) in built where ids.indices.contains(index) {
            let id = ids[index]
            guard heights.measured[id] != height else { continue }
            heights.measured[id] = height
            if heights.kinds[kinds[index]] == nil {
                // The first of its kind: the others not built yet count as tall as it from now on.
                heights.kinds[kinds[index]] = height
                stale = true
            } else if !stale {
                heights.items[index] = height
            }
        }
        if stale {
            let fallback = heights.kinds.values.first ?? 0
            heights.items = ids.indices.map { heights.measured[ids[$0]] ?? heights.kinds[kinds[$0]] ?? fallback }
            heights.ids = ids
            heights.kindsOfItems = kinds
        }
        return heights.items
    }

    /// Two contexts that differ by no more than floating-point noise.
    static func alike(_ a: [CGFloat], _ b: [CGFloat]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.01 }
    }

    /// Whether two arrays are the same storage, which the copies kept here make sure no other array can be given.
    private func same<T>(_ a: [T], _ b: [T]) -> Bool {
        a.count == b.count && a.withUnsafeBufferPointer { x in b.withUnsafeBufferPointer { y in x.baseAddress == y.baseAddress } }
    }

    public func remember(tops: [CGFloat], columns: Int) {
        self.tops = tops
        self.columns = columns
    }

    /// The items of the rows within a screenful of `shown`, which is in the grid's space.
    public func items(near shown: CGRect, count: Int) -> Range<Int> {
        guard !shown.isNull, count > 0, tops.count > 1 else { return 0..<min(count, Self.firstBuilt) }
        let margin = max(shown.height, 400)
        let low = shown.minY - margin, high = shown.maxY + margin
        let rows = tops.count - 1
        // The first row that ends below `low`, and the last that starts above `high`.
        var first = 0
        while first < rows - 1, tops[first + 1] <= low { first += 1 }
        var last = first
        while last < rows - 1, tops[last + 1] < high { last += 1 }
        return min(count, first * columns)..<min(count, (last + 1) * columns)
    }
}

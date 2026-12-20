import CoreGraphics
import Foundation
import Testing
@testable import TVCore

// The Sources page's subscriptions grid builds only the cards near the screen and counts the others as tall as they were
// measured. One width came back from layout to layout with floating-point noise, each noisy width was a context of its
// own, and past four contexts every measured height was forgotten: with cards of one kind not all the same height, the
// rows moved with every card built, and the page froze in an endless layout (#8131, #8113, #8050, #8122).

/// Six cards of one kind, of two heights (a status beside the counts, or under them).
nonisolated(unsafe) private let ids: [AnyHashable] = (0..<6).map { AnyHashable("subscription.\($0)") }
private let kinds = [Int](repeating: 4, count: 6)
private let real: [CGFloat] = [100, 140, 100, 140, 100, 140]
/// What layout proposed for one column of 388 points, as logged in the simulator.
private let noisy: [CGFloat] = [388.0, 388.00000000000006, 388.0000000000001, 388.00000000000017, 388.0000000000002]

private func built(_ range: Range<Int>) -> [(index: Int, height: CGFloat)] { range.map { ($0, real[$0]) } }

@Test func noisyWidthsKeepTheHeightsMeasured() {
    let heights = LibraryGridHeights()
    #expect(heights.heights(ids: ids, kinds: kinds, context: [388.0, 3], built: built(0..<6)) == real)
    // Scrolled down: the first cards aren't built any more, and every layout proposes the width a little differently.
    for _ in 0..<3 {
        for width in noisy {
            #expect(heights.heights(ids: ids, kinds: kinds, context: [width, 3], built: built(3..<6)) == real)
        }
    }
}

@Test func noiseIsTheSameWidthButAPixelIsNot() {
    #expect(LibraryGridHeights.alike([388.0, 3], [388.0000000000002, 3]))
    #expect(!LibraryGridHeights.alike([388.0, 3], [388.33333333333331, 3]))
    #expect(!LibraryGridHeights.alike([388.0, 3], [388.0, 4]))
}

@Test func aNewWidthForgetsOnlyTheOneUsedLongestAgo() {
    let heights = LibraryGridHeights()
    // The widths a page's first layout asks about (none, half a page), then its own.
    for width: CGFloat in [0, 191.33333333333334, 192, 388] {
        _ = heights.heights(ids: ids, kinds: kinds, context: [width, 3], built: built(0..<6))
    }
    // A fifth width (a rotation), then back: the cards measured at 388 points are still known, built or not.
    _ = heights.heights(ids: ids, kinds: kinds, context: [600, 3], built: built(0..<2))
    #expect(heights.heights(ids: ids, kinds: kinds, context: [388, 3], built: []) == real)
}

@Test func theBuiltCardsSettleWhileTheWidthIsNoisy() {
    let heights = LibraryGridHeights()
    let spacing: CGFloat = 12
    var range = 0..<6
    var ranges: [Range<Int>] = []
    // What the scroll view shows, in the grid's space: past the first cards, as when the drives come into view.
    let shown = CGRect(x: 0, y: 520, width: 388, height: 300)
    for pass in 0..<40 {
        let items = heights.heights(ids: ids, kinds: kinds, context: [noisy[pass % noisy.count], 3], built: built(range))
        var tops: [CGFloat] = [0]
        for height in items { tops.append(tops[tops.count - 1] + height + spacing) }
        heights.remember(tops: tops, columns: 1)
        range = heights.items(near: shown, count: ids.count)
        ranges.append(range)
    }
    // The cards near the screen don't change from one layout to the next once the page is laid out.
    #expect(Set(ranges.suffix(30)).count == 1)
    #expect(range.lowerBound > 0)
}

import CoreGraphics
import Foundation
import Testing
@testable import TVCore

// The Sources page's subscriptions grid builds only the cards near the screen and counts the others as tall as they were
// measured. One width came back from layout to layout with floating-point noise, each noisy width was a context of its
// own, and past four contexts every measured height was forgotten: with cards of one kind not all the same height, the
// rows moved with every card built, and the page froze in an endless layout (#8131, #8113, #8050, #8122).

private let real: [CGFloat] = [100, 140, 100, 140, 100, 140]
/// What layout proposed for one column of 388 points, as logged in the simulator.
private let noisy: [CGFloat] = [388.0, 388.00000000000006, 388.0000000000001, 388.00000000000017, 388.0000000000002]

private func built(_ range: Range<Int>) -> [(index: Int, height: CGFloat)] { range.map { ($0, real[$0]) } }

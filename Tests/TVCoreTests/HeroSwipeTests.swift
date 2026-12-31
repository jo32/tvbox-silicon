import XCTest
@testable import TVCore

final class HeroSwipeTests: XCTestCase {
    func testASwipeTurnsThePageAndAScrollDoesNot() {
        XCTAssertTrue(HeroSwipe.isSideways(dx: -30, dy: 8))
        XCTAssertFalse(HeroSwipe.isSideways(dx: 20, dy: 30))
        // Slowly past a quarter, a short flick, too short, and flicked back.
        XCTAssertTrue(HeroSwipe.turns(dx: -300, velocity: 0, width: 1000))
        XCTAssertTrue(HeroSwipe.turns(dx: 40, velocity: 900, width: 1000))
        XCTAssertFalse(HeroSwipe.turns(dx: -100, velocity: 0, width: 1000))
        XCTAssertFalse(HeroSwipe.turns(dx: -300, velocity: 900, width: 1000))
    }

    /// Settling keeps the two covers the drag was between, so neither jumps.
    func testTheCoversStayTheSamePairWhileSettling() {
        for (side, drag) in [(1, 0.4), (-1, -0.4)] {
            for index in 0..<3 {
                let held = HeroLoop.blend(at: Double(index) + drag, count: 3)
                for turns in [true, false] {
                    let end = HeroLoop.blend(at: HeroSwipe.rest(index: index, side: side, turns: turns), count: 3)
                    XCTAssertEqual(end.from, held.from)
                    XCTAssertEqual(end.to, held.to)
                    XCTAssertEqual(end.mix > 0.5 ? end.to : end.from, HeroLoop.title(at: turns ? index + side : index, count: 3))
                }
            }
        }
    }
}

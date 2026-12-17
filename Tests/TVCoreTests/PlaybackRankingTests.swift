import XCTest
@testable import TVCore

final class PlaybackRankingTests: XCTestCase {
    @MainActor func testEvidenceExpiresAndDoesNotCrossSources() async {
        let scores = PlaybackRanking(), now = Date()
        scores.record("A", startup: nil, now: now)
        XCTAssertLessThan(scores.bonus("A", now: now), 0)
        XCTAssertEqual(scores.bonus("B", now: now), 0)
        XCTAssertEqual(scores.bonus("A", now: now.addingTimeInterval(604800)), 0)
    }

    @MainActor func testStartupAndStalls() async {
        let scores = PlaybackRanking(), now = Date()
        let id = scores.record("fast", startup: 1, now: now)
        scores.record("slow", startup: 8, now: now)
        let fast = scores.bonus("fast", now: now)
        XCTAssertGreaterThan(fast, scores.bonus("slow", now: now))
        scores.stall("fast", sample: id)
        let stalled = scores.bonus("fast", now: now)
        XCTAssertLessThan(stalled, fast)
        scores.stall("fast", sample: id)
        XCTAssertEqual(scores.bonus("fast", now: now), stalled)
    }
}

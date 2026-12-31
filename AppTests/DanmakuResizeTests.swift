import TVCore
import XCTest
@testable import PlaybackHistoryQA

final class DanmakuResizeTests: XCTestCase {
    private let portrait = CGSize(width: 390, height: 844)
    private let landscape = CGSize(width: 844, height: 390)

    func testRotationKeepsProgressAndOriginalExpiryWhilePaused() throws {
        let engine = DanmakuEngine()
        engine.load([Danmaku(time: 1, position: .scroll, text: "Moving"),
                     Danmaku(time: 1, position: .top, text: "Top"),
                     Danmaku(time: 1, position: .bottom, text: "Bottom")])
        _ = engine.frame(time: 1, size: portrait, scale: 2)
        let before = engine.frame(time: 3, size: portrait, scale: 2, rate: 0)
        XCTAssertEqual(before.count, 3)
        var previous = before
        for size in [landscape, portrait] {
            let sprites = engine.frame(time: 3, size: size, scale: 2, rate: 0)
            XCTAssertEqual(sprites.count, 3)
            XCTAssertTrue(Set(previous.map(\.id)).isDisjoint(with: sprites.map(\.id)))
            previous = sprites
            let moving = try XCTUnwrap(sprites.first { $0.speed > 0 })
            XCTAssertEqual(moving.start, 1)
            XCTAssertEqual(moving.speed, (size.width + moving.frame.width) / 9, accuracy: 0.1)
            XCTAssertEqual(moving.frame.minX, size.width - 2 * moving.speed, accuracy: 0.01)
            for fixed in sprites where fixed.speed == 0 {
                XCTAssertEqual(fixed.frame.midX, size.width / 2, accuracy: 0.01)
                XCTAssertTrue(CGRect(origin: .zero, size: size).contains(fixed.frame))
            }
        }
        XCTAssertEqual(engine.frame(time: 4.9, size: portrait, scale: 2).count, 3)
        XCTAssertEqual(engine.frame(time: 5.1, size: landscape, scale: 2).count, 1)
    }

    func testResizeReservesTheOccupiedLaneAndStyleChangesStillReset() {
        let engine = DanmakuEngine()
        engine.load([Danmaku(time: 1, position: .top, text: "First"),
                     Danmaku(time: 2, position: .top, text: "Second")])
        _ = engine.frame(time: 1, size: portrait, scale: 2, area: .oneLine)
        XCTAssertEqual(engine.frame(time: 2, size: landscape, scale: 2, area: .oneLine).map(\.start), [1])
        XCTAssertTrue(engine.frame(time: 2.1, size: portrait, scale: 2, area: .full).isEmpty)
    }

    func testResizeWhilePlayingDoesNotReplayOrKeepCommentsAcrossSeek() {
        let engine = DanmakuEngine()
        engine.load([Danmaku(time: 1, position: .scroll, text: "First"),
                     Danmaku(time: 2, position: .scroll, text: "Second")])
        _ = engine.frame(time: 1, size: landscape, scale: 2)
        XCTAssertEqual(engine.frame(time: 2, size: portrait, scale: 2).map(\.start), [1, 2])
        XCTAssertEqual(engine.frame(time: 2, size: landscape, scale: 2).map(\.start), [1, 2])
        XCTAssertTrue(engine.frame(time: 6, size: portrait, scale: 2).isEmpty)
    }
}

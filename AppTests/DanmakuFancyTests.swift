import TVCore
import XCTest
@testable import PlaybackHistoryQA

final class DanmakuFancyTests: XCTestCase {
    func testPickingIsDeterministicAndRatioOnlyAdds() {
        XCTAssertNil(DanmakuFancy.kind(for: "哈哈哈", ratio: 0))
        XCTAssertNotNil(DanmakuFancy.kind(for: "哈哈哈", ratio: 1))
        for text in ["前方高能", "哈哈哈", "爷青回", "名场面", "泪目"] {
            XCTAssertEqual(DanmakuFancy.kind(for: text, ratio: 0.5),
                           DanmakuFancy.kind(for: text, ratio: 0.5))
            if DanmakuFancy.kind(for: text, ratio: 0.2) != nil {
                XCTAssertEqual(DanmakuFancy.kind(for: text, ratio: 0.2),
                               DanmakuFancy.kind(for: text, ratio: 1))
            }
        }
    }

    func testEveryStyleRendersWiderThanPlainText() throws {
        for kind in DanmakuFancyKind.allCases {
            let plain = DanmakuText.width("前方高能", size: 24)
            XCTAssertGreaterThan(DanmakuFancy.width("前方高能", size: 24, kind: kind), plain, "\(kind)")
            let image = try XCTUnwrap(DanmakuFancy.image("前方高能", color: 0xFFFFFF, size: 24, scale: 2, kind: kind))
            XCTAssertGreaterThan(Double(image.width) / 2, plain, "\(kind)")
            XCTAssertGreaterThan(image.height, 0, "\(kind)")
        }
    }

    func testEngineReservesTheDecoratedWidth() {
        let size = CGSize(width: 1280, height: 720)
        let plain = DanmakuEngine()
        plain.load([Danmaku(time: 1, position: .scroll, text: "前方高能")])
        let fancy = DanmakuEngine()
        fancy.load([Danmaku(time: 1, position: .scroll, text: "前方高能")])
        let plainSprite = plain.frame(time: 1, size: size, scale: 2)
        let fancySprite = fancy.frame(time: 1, size: size, scale: 2, fancy: true, fancyRatio: 1)
        XCTAssertEqual(plainSprite.count, 1)
        XCTAssertEqual(fancySprite.count, 1)
        XCTAssertGreaterThan(fancySprite[0].frame.width, plainSprite[0].frame.width)
        // The lane speed follows the reserved width, so the tail clears the right edge on time.
        XCTAssertGreaterThan(fancySprite[0].speed, plainSprite[0].speed)
    }
}

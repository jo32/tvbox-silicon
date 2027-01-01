import Foundation
import Testing
@testable import TVCore

@Suite struct CommentTimestampsTests {
    private func seconds(_ text: String, duration: Double = 0) -> [Int] {
        CommentTimestamps.find(in: text, duration: duration).map(\.seconds)
    }

    @Test func readsMinutesAndHours() {
        #expect(seconds("空降03:25，高能在1:02:03") == [205, 3723])
        #expect(seconds("12：30 和 75:10") == [750, 4510])
        let text = "😀看 0:45"
        #expect(CommentTimestamps.find(in: text).map { String(text[$0.range]) } == ["0:45"])
    }

    @Test func skipsWhatIsNotATime() {
        #expect(seconds("比例 16:9，3:75，1:75:00，1.5:20，12345:10，12:345").isEmpty)
        #expect(seconds("没有时间").isEmpty)
    }

    @Test func keepsOnlyTimesInsideTheVideo() {
        #expect(seconds("1:00 和 20:30", duration: 600) == [60])
    }

    /// A jump skips real video when it is wrong: two comments have to agree, on one place a short way ahead.
    @Test func jumpsNeedTwoCommentsThatAgree() {
        func jumps(_ comments: [(Double, String)], shifted: Double = 0) -> [PlaybackSkip] {
            DanmakuJumps.find(in: comments.map { Danmaku(time: $0.0, position: .scroll, text: $0.1) }, shifted: shifted, duration: 2700)
        }
        #expect(jumps([(130, "空降 3:25"), (128, "广告，跳到3：27")]) == [PlaybackSkip(start: 128, end: 205, kind: .jump)])
        // The viewer moved the comments five seconds later: the place they name moves too.
        #expect(jumps([(135, "空降 3:25"), (133, "空降 3:25")], shifted: 5) == [PlaybackSkip(start: 133, end: 210, kind: .jump)])
        #expect(jumps([(130, "空降 3:25")]).isEmpty)
        #expect(jumps([(130, "空降 3:25"), (131, "空降 4:40")]).isEmpty)
        #expect(jumps([(130, "3:25笑死"), (131, "3:25哈哈")]).isEmpty)
        #expect(jumps([(130, "空降 40:00"), (131, "空降 40:00")]).isEmpty)
        #expect(jumps([(300, "空降 3:25"), (301, "空降 3:25")]).isEmpty)
    }
}

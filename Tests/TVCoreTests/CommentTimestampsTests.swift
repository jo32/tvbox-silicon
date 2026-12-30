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
}

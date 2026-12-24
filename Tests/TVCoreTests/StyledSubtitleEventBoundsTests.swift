import Foundation
import Testing
@testable import TVCore

struct StyledSubtitleEventBoundsTests {
    @Test func unrepresentableDurationDoesNotConsumeReadOrder() {
        let events = StyledSubtitleEvents(name: "Fixture", header: Data(), fonts: [])
        let first = Data("1,0,Default,,0,0,0,,fixture".utf8)
        let second = Data("2,0,Default,,0,0,0,,fixture".utf8)
        events.add(first, start: Int64.min, end: Int64.max)
        events.add(second, start: Int64.max, end: Int64.min)
        #expect(events.count == 0)

        events.add(first, start: 1_000_000, end: 2_000_000)
        events.add(second, start: 4_000_000, end: 4_000_000)
        #expect(events.count == 2)
        #expect(events.events(from: 0).map(\.start) == [1_000_000, 4_000_000])
        #expect(events.events(from: 0).map(\.end) == [2_000_000, 4_000_000])
        events.add(first, start: 5_000_000, end: 6_000_000)
        #expect(events.count == 2)
    }
}

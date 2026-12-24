import Foundation
import Testing
@testable import TVCore

@Test func searchDeadlineSecondsRoundUpWithoutOverflow() {
    let largest = Duration(secondsComponent: Int64.max, attosecondsComponent: 1)
    #expect(SearchDeadline.Expired(limit: largest).seconds == Int.max)
    #expect(SearchDeadline.Expired(limit: .seconds(Int64.max)).seconds == Int.max)
    let almostLargest = Duration(secondsComponent: Int64.max - 1, attosecondsComponent: 1)
    #expect(SearchDeadline.Expired(limit: almostLargest).seconds == Int.max)
    #expect(SearchDeadline.Expired(limit: .zero).seconds == 1)
    #expect(SearchDeadline.Expired(limit: .seconds(-20)).seconds == 1)
}

@Test func searchDeadlineZeroDoesNotStartWork() async {
    await #expect(throws: SearchDeadline.Expired(limit: .zero)) {
        _ = try await SearchDeadline.run(within: .zero) { () -> Int in
            Issue.record("Work must not begin when the deadline has already expired")
            return 0
        }
    }
}

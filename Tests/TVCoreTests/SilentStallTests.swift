import Foundation
import Testing
@testable import TVCore

struct SilentStallTests {
    /// The seconds in `range` at which `stall` says the wait has gone on too long.
    private func fired(_ stall: inout SilentStall, _ range: ClosedRange<Int>, waiting: Bool = true,
                       received: (Int) -> Int64) -> [Int] {
        range.filter { stall.update(waiting: waiting, received: received($0), now: Double($0)) }
    }

    /// Issue #2109: a drive file waited at 1,601,194,434 bytes from 17:04:52 until the viewer gave up a minute later.
    @Test func waitingWithNoBytesReopensOnce() {
        var stall = SilentStall()
        // Once after `limit` seconds, then the count starts again.
        #expect(fired(&stall, 0...60) { _ in 1_601_194_434 } == [25, 51])
    }

    @Test func realProgressResetsTheCountAndATrickleDoesNot() {
        var stall = SilentStall()
        #expect(fired(&stall, 0...24) { _ in 10 }.isEmpty)
        // 64 KB more at 24 s: the 25 s count starts there.
        #expect(fired(&stall, 24...48) { _ in 10 + SilentStall.progress }.isEmpty)
        #expect(fired(&stall, 49...49) { _ in 10 + SilentStall.progress } == [49])
        // A byte every eight seconds keeps a connection from timing out, and is still a stall.
        var trickle = SilentStall()
        #expect(fired(&trickle, 0...30) { Int64($0 / 8) } == [25])
    }

    /// Issue #11245: after a jump AVPlayer asked for nothing more, and waited.
    @Test func aPlayerThatAsksForNothingReopensSooner() {
        var stall = SilentStall()
        #expect((0...20).filter { stall.update(waiting: true, received: 10, asking: $0 < 5, now: Double($0)) } == [13])
        var brief = SilentStall()
        #expect((0...20).filter { brief.update(waiting: true, received: 10, asking: $0 % 6 != 0, now: Double($0)) }.isEmpty)
    }

}

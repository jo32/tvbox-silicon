import Foundation
import Testing
@testable import TVCore

struct StuckPlaybackTests {
    /// The seconds in `range` at which `stuck` says the wait has gone on too long.
    private func fired(_ stuck: inout StuckPlayback, _ range: ClosedRange<Int>, waiting: Bool = true, required: Double? = 2_591_963,
                       position: (Int) -> Double = { _ in 403 }, received: (Int) -> Int64) -> [Int] {
        range.filter { stuck.update(waiting: waiting, position: position($0), received: received($0), required: required, now: Double($0)) }
    }

    /// Issue #4716: waiting at 403 s while 5.3 MB/s came in for a stream that needs 2.6 MB/s, for 15 minutes.
    @Test func waitingAtOnePlaceWhileTheVideoPoursInGivesUpOnce() {
        var stuck = StuckPlayback()
        #expect(fired(&stuck, 0...130) { Int64($0) * 5_300_000 } == [60, 121])
    }

    @Test func slowDownloadsPlayingOrPausedKeepItQuiet() {
        // 4.3 MB/s for a 6.4 MB/s original: it buffers, and may still play.
        var slow = StuckPlayback()
        #expect(fired(&slow, 0...300, required: 6_419_000) { Int64($0) * 4_300_000 }.isEmpty)
        // Playing on: the position moves.
        var playing = StuckPlayback()
        #expect(fired(&playing, 0...300, position: { 403 + Double($0) }) { Int64($0) * 5_300_000 }.isEmpty)
        // Paused, or a bitrate not known yet.
        var paused = StuckPlayback()
        #expect(fired(&paused, 0...300, waiting: false) { Int64($0) * 5_300_000 }.isEmpty)
        #expect(fired(&paused, 301...600, required: nil) { Int64($0) * 5_300_000 }.isEmpty)
    }

    @Test func theWaitCountsFromWhereItLastMoved() {
        var stuck = StuckPlayback()
        // Plays for 30 s, then sticks at 433 s: a minute from the 30th second.
        #expect(fired(&stuck, 0...30, position: { 403 + Double($0) }) { Int64($0) * 5_300_000 }.isEmpty)
        #expect(fired(&stuck, 31...100, position: { _ in 433 }) { Int64($0) * 5_300_000 } == [90])
        // A new item's bytes start from zero again: the wait starts again too.
        stuck.reset()
        #expect(fired(&stuck, 101...170) { Int64($0 - 101) * 5_300_000 } == [161])
    }
}

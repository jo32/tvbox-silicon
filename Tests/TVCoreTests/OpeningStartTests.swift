import Foundation
import Testing
@testable import TVCore

struct OpeningStartTests {
    /// The sample times at which `start` says to start early.
    private func fired(_ start: inout OpeningStart, _ samples: [(time: Double, loaded: Double)]) -> [Double] {
        samples.filter { start.update(loaded: $0.loaded, now: $0.time) }.map(\.time)
    }

    /// #3796's rig at 300 KB/s for a video needing 200 KB/s, as logged once a second from the player's start (2.81):
    /// seconds of video in while the first 8 s segment came in. AVPlayer alone showed the first frame 7.2 s in.
    @Test func videoKeepingUpStartsOnceThreeSecondsAreIn() {
        var start = OpeningStart()
        let logged: [(time: Double, loaded: Double)] = [(2.81, 0), (3.23, 0), (4.27, 0), (5.31, 2.4), (6.32, 3.8), (7.33, 4.3), (8.39, 5.8)]
        // At 6.32: 3.8 s in after 3.5 s, and the last two seconds brought 2.3 and 1.4 s. A lumpy second (0.5 s at 7.33)
        // holds it back again, which no longer matters once it asked.
        #expect(fired(&start, logged) == [6.32])
        #expect(abs((start.pace ?? 0) - 5.8 / 5.58) < 0.001)
        #expect(start.loaded == 5.8)
    }

    /// The same rig at 180 KB/s, as logged: started early, AVPlayer stalled 30 s right after the first frame.
    @Test func videoSlowerThanItPlaysNeverStartsEarly() {
        var start = OpeningStart()
        let logged: [(time: Double, loaded: Double)] = [(2.44, 0), (3.17, 0), (4.20, 0), (5.22, 1.4), (6.23, 2.4), (7.25, 2.9),
            (8.03, 3.8), (9.05, 4.3), (10.09, 4.8), (11.11, 5.3), (12.13, 6.8), (12.90, 7.7), (13.92, 7.9), (14.94, 8.4),
            (15.94, 9.4), (16.95, 9.8), (18.76, 11.8), (19.77, 12.8), (20.80, 13.3), (21.84, 13.3), (22.86, 15.2), (23.64, 15.9)]
        #expect(fired(&start, logged).isEmpty)
        #expect((start.pace ?? 1) < 0.8)
    }

    /// A server that sends its first megabyte at once and then trickles at half real time.
    @Test func aBurstThenATrickleNeverStartsEarly() {
        var start = OpeningStart()
        var samples: [(time: Double, loaded: Double)] = [(0, 0), (1, 0.5)]
        for second in 2...12 { samples.append((Double(second), 6.5 + Double(second - 2) * 0.5)) }
        #expect(fired(&start, samples).isEmpty)
    }

    @Test func aPositionThatMovedPastWhatWasInCountsAgain() {
        var start = OpeningStart()
        #expect(fired(&start, [(0, 0)]).isEmpty)
        #expect(start.pace == nil)
        #expect(fired(&start, [(1, 0), (2, 0), (3, 3), (4, 5)]) == [4])
        // A resume's seek: what is in ahead of the new position starts from little again, and is timed from the
        // sample before it.
        #expect(fired(&start, [(5, 0.5)]).isEmpty)
        #expect(start.pace == 0.5)
        #expect(fired(&start, [(6, 2), (7, 4)]) == [7])
        #expect(fired(&start, [(8, .infinity)]).isEmpty)
        #expect(start.loaded == 0)
    }
}

import Foundation
import Testing
@testable import TVCore

struct LineWaitTests {
    /// The first verdict other than `.wait`, and when, for samples of (seconds since the line started opening, seconds of
    /// video in, bytes counted).
    private func firstMove(_ samples: [(time: Double, loaded: Double, received: Int64)]) -> (time: Double, reason: LineWait.Reason)? {
        var wait = LineWait()
        for sample in samples {
            if case .next(let reason) = wait.update(loaded: sample.loaded, received: sample.received, now: sample.time) {
                return (sample.time, reason)
            }
        }
        return nil
    }

    private func seconds(_ range: ClosedRange<Int>, loaded: (Double) -> Double, received: Int64 = 0) -> [(time: Double, loaded: Double, received: Int64)] {
        range.map { (Double($0), loaded(Double($0)), received) }
    }

    /// Nothing at all from the server: the next line at 15 s, as every line got before.
    @Test func deadLineGivesWayAtTheDeadline() {
        let move = firstMove(seconds(0...30) { _ in 0 })
        #expect(move?.time == 15)
        #expect(move?.reason == .silent)
    }

    /// The throttle rig at 180 KB/s for a video AVPlayer counts as 1.57 Mbit/s (8 s segments of 1.6 MB), seconds of video
    /// ahead as logged once a second from the player's start. AVPlayer alone showed the first frame only after 80 s,
    /// with 58 s in: loading, but slower than the video plays, so the next line is tried once the pace is clear.
    @Test func steadySlowLineGivesWayOnceItsPaceIsClear() {
        let logged: [(Double, Double)] = [(0.5, 0), (1.5, 0), (2.5, 0.4), (3.6, 1.4), (4.6, 2.9), (5.6, 3.8), (6.6, 4.3), (7.7, 4.8),
            (8.7, 5.3), (9.7, 5.8), (10.7, 6.8), (11.8, 7.9), (12.8, 8.4), (13.8, 9.4), (14.8, 9.8), (15.8, 10.3), (16.9, 11.8),
            (17.9, 12.8), (18.9, 13.3), (19.9, 13.3), (21.0, 14.2), (22.0, 15.9)]
        var wait = LineWait()
        var moves: [(Double, LineWait.Verdict)] = []
        for (time, loaded) in logged { moves.append((time, wait.update(loaded: loaded, received: 0, now: time))) }
        #expect(moves.first { $0.1 != .wait }?.0 == 15.8)
        #expect(moves.first { $0.1 != .wait }?.1 == .next(.tooSlow))
        #expect((wait.pace ?? 1) < LineWait.keepUp)
        // The same line in the 220 KB/s run (0.9 s of video a second; first frame after 66 s) gives way too.
        let faster = (0...20).map { (Double($0), max(0, Double($0) - 2) * 0.9, Int64(0)) }
        #expect(firstMove(faster)?.reason == .tooSlow)
    }

    /// A line that keeps up but is slow to answer (its playlist 12 s late, then 300 KB/s) isn't cut off at 15 s; it
    /// keeps its turn while it may start within a minute.
    @Test func lateButKeepingUpLineKeepsItsTurn() {
        let samples = seconds(0...40) { $0 < 13 ? 0 : ($0 - 13) * 1.1 }
        #expect(firstMove(samples) == nil)
        var wait = LineWait()
        for sample in samples.prefix(through: 20) { _ = wait.update(loaded: sample.loaded, received: 0, now: sample.time) }
        #expect(abs((wait.pace ?? 0) - 1.1) < 0.01)
        #expect(wait.elapsed == 20)
    }

    /// Video came in, then stopped: the next line once it has brought nothing for 8 s, from 15 s on.
    @Test func lineThatStallsAfterStartingGivesWay() {
        // Stopped early: 8 s without progress is reached at 14, so it goes at the deadline.
        let early = seconds(0...30) { min($0, 6) * 1.2 }
        #expect(firstMove(early)?.time == 15)
        #expect(firstMove(early)?.reason == .stalled)
        // A fast line that stopped at 20 s: 8 s after that.
        let late = seconds(0...40) { min($0, 20) * 3 }
        #expect(firstMove(late)?.time == 28)
        #expect(firstMove(late)?.reason == .stalled)
        // Bytes still counted keep it going while the loaded range stands still.
        var wait = LineWait()
        var verdicts: [LineWait.Verdict] = []
        for second in 0...24 {
            let time = Double(second)
            verdicts.append(wait.update(loaded: min(time, 10) * 3, received: Int64(second) * 100_000, now: time))
        }
        #expect(verdicts.allSatisfy { $0 == .wait })
    }

    /// A server that sends its first 10 s of video at once and then trickles: the burst keeps it past the deadline
    /// only until the trickle shows.
    @Test func burstThenTrickleGivesWaySoonAfter() {
        let samples = seconds(0...30) { $0 < 3 ? 0 : 10 + ($0 - 3) * 0.3 }
        let move = firstMove(samples)
        #expect(move?.reason == .tooSlow)
        #expect((move?.time ?? 0) > 15 && (move?.time ?? 99) <= 20)
    }

    /// A fast line is ready long before the deadline; and one fast enough, still not ready, keeps its turn.
    @Test func fastLineIsNeverCutOff() {
        #expect(firstMove(seconds(0...14) { $0 * 4 }) == nil)
        #expect(firstMove(seconds(0...30) { $0 * 3 }) == nil)
    }

    /// However it loads, a line still not playing a minute in gives way.
    @Test func noLineKeepsItsTurnPastTheLimit() {
        let move = firstMove(seconds(0...90) { $0 * 1.5 })
        #expect(move?.time == 60)
        #expect(move?.reason == .tooSlow)
        // Bytes alone, with no loaded range to measure a pace from: the same limit.
        let bytes = (0...90).map { (Double($0), 0.0, Int64($0) * 50_000) }
        #expect(firstMove(bytes)?.time == 60)
    }

    /// A resume's seek leaves less in ahead of the new position: neither progress nor a stall, and the pace counts again.
    @Test func aSeekStartsThePaceOver() {
        var wait = LineWait()
        for second in 0...10 { _ = wait.update(loaded: Double(second), received: 0, now: Double(second)) }
        #expect(wait.pace == 1)
        _ = wait.update(loaded: 0.5, received: 0, now: 11)
        #expect(wait.pace == nil)
        for second in 12...17 { _ = wait.update(loaded: 0.5 + Double(second - 11) * 2, received: 0, now: Double(second)) }
        #expect(wait.pace == 2)
    }
}

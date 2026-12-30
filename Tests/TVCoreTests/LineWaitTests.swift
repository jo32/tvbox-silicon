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

    /// A fast line is ready long before the deadline; and one fast enough, still not ready, keeps its turn.
    @Test func fastLineIsNeverCutOff() {
        #expect(firstMove(seconds(0...14) { $0 * 4 }) == nil)
        #expect(firstMove(seconds(0...30) { $0 * 3 }) == nil)
    }

}

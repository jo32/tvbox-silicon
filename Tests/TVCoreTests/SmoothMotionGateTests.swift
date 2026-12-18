import Testing
@testable import TVCore

@Suite struct SmoothMotionGateTests {
    private let at30 = 1 / 30.0, at60 = 1 / 60.0

    /// Feeds frames `gap` apart in host time, each read as `shown`, and returns the last decision.
    private func feed(_ gate: inout SmoothMotionGate, shown: [Double], from start: Double, gap: Double) -> (Bool?, Double) {
        var now = start, decision: Bool?
        for interval in shown {
            decision = gate.update(shownInterval: interval, now: now)
            now += gap
        }
        return (decision, now)
    }

    @Test func nothingIsDecidedBeforeTheFirstReadingHeld() {
        var gate = SmoothMotionGate()
        #expect(gate.update(shownInterval: nil, now: 0) == nil)
        #expect(gate.update(shownInterval: at30, now: 0) == nil)
        #expect(gate.update(shownInterval: at30, now: 0.1) == nil)
        #expect(gate.update(shownInterval: at30, now: 0.3) == false)
    }

    /// #7224: a 30 fps short drama at 2x reads 1/60 s, and a late frame now and then reads 1/30 s for one frame.
    @Test func aLateFrameNowAndThenDoesNotFlipTheDecision() {
        var gate = SmoothMotionGate()
        var (decision, now) = feed(&gate, shown: Array(repeating: at60, count: 30), from: 0, gap: at60)
        #expect(decision == true)
        var flips = 0
        for frame in 0..<600 {
            let shown = frame % 4 == 0 ? at30 : at60
            let next = gate.update(shownInterval: shown, now: now)
            if next != decision { flips += 1 }
            decision = next; now += at60
        }
        #expect(flips == 0)
        #expect(decision == true)
    }

    /// Several slow frames in a row that still stop short of the hold don't flip it either.
    @Test func aShortRunOfSlowFramesDoesNotFlipIt() {
        var gate = SmoothMotionGate()
        var (_, now) = feed(&gate, shown: Array(repeating: at60, count: 30), from: 0, gap: at60)
        var decision: Bool?
        (decision, now) = feed(&gate, shown: Array(repeating: at30, count: 20), from: now, gap: at30)
        #expect(decision == true)
        (decision, now) = feed(&gate, shown: [at60], from: now, gap: at60)
        (decision, _) = feed(&gate, shown: Array(repeating: at30, count: 20), from: now, gap: at30)
        #expect(decision == true)
    }

    /// Going from 2x back to 1x (or the other way) is followed once the new speed held for a second.
    @Test func aRealChangeOfSpeedIsFollowed() {
        var gate = SmoothMotionGate()
        var (decision, now) = feed(&gate, shown: Array(repeating: at60, count: 30), from: 0, gap: at60)
        #expect(decision == true)
        (decision, now) = feed(&gate, shown: Array(repeating: at30, count: 40), from: now, gap: at30)
        #expect(decision == false)
        (decision, _) = feed(&gate, shown: Array(repeating: at60, count: 70), from: now, gap: at60)
        #expect(decision == true)
    }

    @Test func theThresholdIs47FramesASecond() {
        var gate = SmoothMotionGate()
        #expect(feed(&gate, shown: Array(repeating: 1 / 50.0, count: 20), from: 0, gap: 0.02).0 == true)
        var slower = SmoothMotionGate()
        #expect(feed(&slower, shown: Array(repeating: 1 / 45.0, count: 20), from: 0, gap: 0.02).0 == false)
    }

    @Test func anUnknownGapKeepsTheDecision() {
        var gate = SmoothMotionGate()
        let (decision, now) = feed(&gate, shown: Array(repeating: at30, count: 20), from: 0, gap: at30)
        #expect(decision == false)
        #expect(gate.update(shownInterval: nil, now: now) == false)
    }
}

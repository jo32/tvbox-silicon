import Testing
@testable import TVCore

struct SpeechCoverageBoundsTests {
    @Test func coverageBeyondNewDurationCannotProduceAReversedGap() {
        // Coverage from an earlier duration may extend beyond the new end of the video.
        let coverage = SpeechCoverage([0...20, 120...150])
        #expect(coverage.gap(from: 110, within: 30, duration: 100) == nil)
        #expect(coverage.gap(from: 100, within: 30, duration: 100) == nil)
        #expect(coverage.gap(from: 95, within: 30, duration: 100) == 95..<100)
    }

    @Test func emptyOrReversedWindowsHaveNoGapEvenWithFutureCoverage() {
        let coverage = SpeechCoverage([30...40])
        #expect(coverage.gap(from: 10, within: 0) == nil)
        #expect(coverage.gap(from: 10, within: -5) == nil)
        #expect(coverage.gap(from: 10, within: .nan) == nil)
        #expect(coverage.gap(from: 10, within: .infinity) == nil)
        #expect(coverage.gap(from: -.infinity, within: 5) == nil)
        #expect(coverage.gap(from: 10, within: .infinity, duration: 20) == 10..<20)
        #expect(coverage.gap(from: 10, within: 8) == 10..<18)
        #expect(coverage.gap(from: 10, within: 25) == 10..<30)
    }
}

import Testing
@testable import TVCore

@Suite struct PlaybackBufferTests {
    @Test func seekingKeepsUnloadedGapsVisible() {
        let ranges = PlaybackBuffer.ranges([(0, 30), (120, 160)], duration: 200)
        #expect(ranges == [0.0..<30, 120.0..<160])
        #expect(!ranges.contains { $0.contains(90) })
    }

    @Test func overlappingAndTouchingRangesMergeWithoutBridgingGaps() {
        let ranges = PlaybackBuffer.ranges([(40, 60), (5, 20), (15, 30), (30, 35), (36, 38)], duration: 100)
        #expect(ranges == [5.0..<35, 36.0..<38, 40.0..<60])
    }

    @Test func whatTheAppHoldsAheadCountsAsLoaded() {
        let ranges = [0.0..<30, 120.0..<160]
        #expect(PlaybackBuffer.extended(ranges, at: 125, by: 20, duration: 200) == [0.0..<30, 120.0..<180])
        // Into the next range, and no further than the end.
        #expect(PlaybackBuffer.extended(ranges, at: 10, by: 100, duration: 200) == [0.0..<160])
        #expect(PlaybackBuffer.extended(ranges, at: 125, by: 500, duration: 200) == [0.0..<30, 120.0..<200])
        // Nothing loaded where it plays, or nothing held: as it was.
        #expect(PlaybackBuffer.extended(ranges, at: 60, by: 20, duration: 200) == ranges)
        #expect(PlaybackBuffer.extended(ranges, at: 125, by: 0, duration: 200) == ranges)
    }

    @Test func invalidAndOutOfBoundsTimesDoNotReachTheTrack() {
        let ranges = PlaybackBuffer.ranges([(-20, 10), (90, 120), (50, 50), (60, 40), (110, 130),
                                            (.nan, 20), (20, .infinity), (-.infinity, 20)], duration: 100)
        #expect(ranges == [0.0..<10, 90.0..<100])
    }

    @Test func unknownDurationHasNoBufferedTrack() {
        for duration in [0.0, -1, .nan, .infinity] {
            #expect(PlaybackBuffer.ranges([(0, 30)], duration: duration).isEmpty)
        }
        #expect(PlaybackBuffer.ranges([], duration: 100).isEmpty)
    }

    @Test func mpvCacheStateUsesSeekableTimeRanges() {
        let state = #"{"cache-end":180,"fw-bytes":5242880,"seekable-ranges":[{"start":120,"end":160},{"start":0,"end":30}]}"#
        #expect(PlaybackBuffer.mpvRanges(state, duration: 200) == [0.0..<30, 120.0..<160])
    }

    @Test func missingOrMalformedCacheStateClearsTheTrack() {
        for state in [nil, "", "not JSON", "{}", #"{"seekable-ranges":[]}"#,
                      #"{"seekable-ranges":[{"start":10}]}"#] as [String?] {
            #expect(PlaybackBuffer.mpvRanges(state, duration: 200).isEmpty)
        }
    }
}

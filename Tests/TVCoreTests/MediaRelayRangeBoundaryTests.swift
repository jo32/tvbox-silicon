import Testing
@testable import TVCore

@Test func relayRejectsInvalidNonemptyRangeBoundsRatherThanTreatingThemAsMissing() {
    for range in ["bytes=bad-5", "bytes=5-bad", "bytes=9223372036854775808-5", "bytes=5-9223372036854775808",
                  "bytes=-9223372036854775808", "bytes=invalid-"] {
        #expect(RelaySession.span(range, length: 100) == nil, "\(range)")
    }
}

@Test func relayKeepsOpenAndSuffixRangesAndClampsValidLargeBounds() {
    #expect(RelaySession.span(nil, length: 100) == 0...99)
    #expect(RelaySession.span("bytes=5-", length: 100) == 5...99)
    #expect(RelaySession.span("bytes=-5", length: 100) == 95...99)
    #expect(RelaySession.span("bytes=5-9223372036854775807", length: 100) == 5...99)
    #expect(RelaySession.span("bytes=-9223372036854775807", length: 100) == 0...99)
    #expect(RelaySession.span("bytes=9223372036854775807-", length: 100) == nil)
    #expect(RelaySession.span("bytes=5-200", length: 100) == 5...99)
    #expect(RelaySession.span("bytes=", length: 100) == 0...99)
}

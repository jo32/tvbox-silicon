import Testing
@testable import TVCore

struct MediaRelayTests {
    @Test func contentRangeNamesTheSpanAndTheTotal() {
        #expect(RelaySession.contentRange("bytes 0-99/1000")?.span == 0...99)
        #expect(RelaySession.contentRange("bytes 0-99/1000")?.total == 1000)
        #expect(RelaySession.contentRange("bytes 500-999/1000")?.span == 500...999)
        // A total the server won't name is not a length a copy can be made against.
        #expect(RelaySession.contentRange("bytes 0-99/*")?.span == 0...99)
        #expect(RelaySession.contentRange("bytes 0-99/*")?.total == nil)
        #expect(RelaySession.contentRange(nil) == nil)
        #expect(RelaySession.contentRange("bytes 99-0/1000") == nil)
        #expect(RelaySession.contentRange("1000") == nil)
    }
}

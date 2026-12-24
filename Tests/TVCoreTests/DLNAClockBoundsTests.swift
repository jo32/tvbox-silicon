import Foundation
import Testing
@testable import TVCore

@Test func dlnaClockRejectsTimesThatCannotBeRepresentedAsWholeSeconds() {
    for value in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, -.greatestFiniteMagnitude, Double(Int.max)] {
        #expect(DLNA.clock(value) == "0:00:00")
    }
    #expect(DLNA.clock(3725.9) == "1:02:05")
    #expect(DLNA.clock(-0.9) == "0:00:00")

    // UPnP REL_TIME has an unbounded hour field, not a 32-bit printf integer.
    #expect(DLNA.clock(Double(1 << 33) * 3600 + 65) == "8589934592:01:05")
}

@Test func dlnaRendererPositionParserRejectsInvalidOrOverflowingValues() {
    let answer = Data("""
    <GetPositionInfoResponse><RelTime>1e300:00:00</RelTime><TrackDuration>0:00:inf</TrackDuration></GetPositionInfoResponse>
    """.utf8)
    let values = DLNA.values(in: answer)
    #expect(values["RelTime"].flatMap(DLNA.seconds) == nil)
    #expect(values["TrackDuration"].flatMap(DLNA.seconds) == nil)
    for value in ["nan:00:00", "1:-2:03", "1::02:03", "1e308:00:00"] {
        #expect(DLNA.seconds(value) == nil)
    }
    #expect(DLNA.seconds("00:01:02.500") == 62.5)
}

import Foundation
import Testing
@testable import TVCore

@Test func lxMetadataDoesNotTrapFormattingMalformedDuration() {
    func interval(_ seconds: Double?) -> JSONValue? {
        let track = MusicTrack(platform: .qq, songID: "fixture", title: "Placeholder", artists: [], duration: seconds)
        return LXSourceKey.musicInfo(songID: "fixture", platform: .qq, track: track)["interval"]
    }

    for seconds in [Double.infinity, .nan, -.infinity, .greatestFiniteMagnitude, Double(Int64.max)] {
        #expect(interval(seconds) == .string(""))
    }
    #expect(interval(nil) == .string(""))
    #expect(interval(0) == .string(""))
    #expect(interval(-1) == .string(""))
    #expect(interval(59.4) == .string("00:59"))
    #expect(interval(59.5) == .string("01:00"))
    #expect(interval(269.4) == .string("04:29"))
    // Minutes beyond a signed 32-bit integer must still format correctly.
    #expect(interval(129_000_000_061) == .string("2150000001:01"))
}

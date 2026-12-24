import Foundation
import Testing
@testable import TVCore

@Test func serverMatchCacheRejectsUnrepresentableDurationBeforeSearch() async throws {
    let matches = MusicServerMatches()
    var track = MusicTrack(platform: .qq, songID: "sample", title: "Sample", artists: [],
                           album: "Example")
    let hit = MusicTrack(platform: .server, songID: "example/sample", title: "Sample", artists: [],
                         album: "Example")
    let unknownKey = try #require(MusicServerMatches.key(track, server: "example"))
    #expect(unknownKey.hasSuffix("|"))
    // A normal timed recording retains the existing rounded-seconds identity.
    track.duration = 120.6
    let timedKey = try #require(MusicServerMatches.key(track, server: "example"))
    #expect(timedKey.hasSuffix("|121"))
    for duration in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, Double(Int.max)] {
        track.duration = duration
        #expect(MusicServerMatches.key(track, server: "example") == nil)
        let found = try await matches.song(for: track, server: "example") { _ in
            Issue.record("Invalid duration must not trigger a search")
            return [hit]
        }
        #expect(found == nil)
    }
}

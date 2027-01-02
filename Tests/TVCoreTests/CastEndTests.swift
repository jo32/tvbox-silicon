import Testing
@testable import TVCore

@Test func aCastThatPlayedToTheEndContinuesAndOneStoppedPartWayDoesNot() {
    // The TV stops at the end, sometimes already reporting 0: the last place it reported is what counts (#11807).
    #expect(CastEnd.ended(state: "STOPPED", position: 2150, duration: 2154, played: true))
    #expect(CastEnd.ended(state: "NO_MEDIA_PRESENT", position: 2145, duration: 2154, played: true))
    // Stopped part-way, paused, still playing, or never started: no next episode is sent.
    #expect(!CastEnd.ended(state: "STOPPED", position: 600, duration: 2154, played: true))
    #expect(!CastEnd.ended(state: "PAUSED_PLAYBACK", position: 2154, duration: 2154, played: true))
    #expect(!CastEnd.ended(state: "PLAYING", position: 2154, duration: 2154, played: true))
    #expect(!CastEnd.ended(state: "STOPPED", position: 2154, duration: 2154, played: false))
    #expect(!CastEnd.ended(state: "STOPPED", position: 0, duration: 0, played: true))
}

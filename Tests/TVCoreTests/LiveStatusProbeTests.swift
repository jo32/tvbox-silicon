import Foundation
import Testing
@testable import TVCore

@Suite("LiveStatusProbe")
struct LiveStatusProbeTests {
    private let room = Channel(name: "Streamer", group: "Live", url: URL(string: "huya-live://room/12345")!)
    private let playlistChannel = Channel(name: "CCTV 1", group: "News", url: URL(string: "https://example.com/live/cctv1.m3u8")!)

    @Test("Hide Off-Air Rooms hides only confirmed offline live rooms")
    func showsInFavorites() {
        #expect(LiveStatusProbe.showsInFavorites(room, status: .offline, hidingOffline: true) == false)
        #expect(LiveStatusProbe.showsInFavorites(room, status: .live, hidingOffline: true) == true)
        #expect(LiveStatusProbe.showsInFavorites(room, status: nil, hidingOffline: true) == true)
        #expect(LiveStatusProbe.showsInFavorites(room, status: .offline, hidingOffline: false) == true)
        #expect(LiveStatusProbe.showsInFavorites(playlistChannel, status: .offline, hidingOffline: true) == true)
    }

    @Test("Only a room seen off air, then live, has come on air")
    func transitions() {
        let key = room.url.absoluteString
        // First sight live is the baseline being taken, not news.
        var result = LiveOnAirTransitions.evaluate(previous: [:], current: [(room, .live)])
        #expect(result.started.isEmpty)
        #expect(result.baseline == [key: .live])
        // Off air, then live: news, once.
        result = LiveOnAirTransitions.evaluate(previous: [key: .offline], current: [(room, .live)])
        #expect(result.started == [room])
        result = LiveOnAirTransitions.evaluate(previous: result.baseline, current: [(room, .live)])
        #expect(result.started.isEmpty)
        // No answer keeps the last known state: it neither announces nor re-arms.
        result = LiveOnAirTransitions.evaluate(previous: [key: .offline], current: [(room, nil)])
        #expect(result.started.isEmpty)
        #expect(result.baseline == [key: .offline])
        result = LiveOnAirTransitions.evaluate(previous: result.baseline, current: [(room, .live)])
        #expect(result.started == [room])
        // A room no longer favorited drops out of the baseline.
        result = LiveOnAirTransitions.evaluate(previous: [key: .offline], current: [])
        #expect(result.baseline.isEmpty)
    }
}

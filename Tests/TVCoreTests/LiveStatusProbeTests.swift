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
}

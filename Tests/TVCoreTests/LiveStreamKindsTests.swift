import Foundation
import Testing
@testable import TVCore

struct LiveStreamKindsTests {
    private func url(_ host: String, _ path: String) -> URL { URL(string: "http://\(host)/\(path)")! }

    @Test func aRescuedChannelTellsHowItsNeighboursOpen() {
        let host = "kinds-\(UUID().uuidString.lowercased()).invalid"
        #expect(LiveStreamKinds.expected(url(host, "bilibili/1")) == nil)
        LiveStreamKinds.note(url(host, "bilibili/1"), rung: "rescue-flv")
        #expect(LiveStreamKinds.expected(url(host, "bilibili/2")) == .flv)
        // Another part of the same server may send something else.
        #expect(LiveStreamKinds.expected(url(host, "douyu/2")) == nil)
        #expect(LiveStreamKinds.expected(url(host + ":8080", "bilibili/2")) == nil)
        LiveStreamKinds.note(url(host, "udp/239.0.0.1:1234"), rung: "rescue-ts")
        #expect(LiveStreamKinds.expected(url(host, "udp/239.0.0.2:1234")) == .transportStream)
        LiveStreamKinds.forget(url(host, "bilibili/3"))
        #expect(LiveStreamKinds.expected(url(host, "bilibili/2")) == nil)
    }

    @Test func playlistsAndOtherRescuesNoteNothing() {
        let host = "kinds-\(UUID().uuidString.lowercased()).invalid"
        LiveStreamKinds.note(url(host, "live/1"), rung: "rescue-hls")
        LiveStreamKinds.note(url(host, "live/1.m3u8"), rung: "rescue-flv")
        #expect(LiveStreamKinds.expected(url(host, "live/2")) == nil)
        LiveStreamKinds.note(url(host, "live/1"), rung: "rescue-flv")
        #expect(LiveStreamKinds.expected(url(host, "live/2.m3u8")) == nil)
    }
}

import Foundation
import Testing
@testable import TVCore

struct LiveRepairTests {
    let origin = URL(string: "https://edge.example.com/openhls/live/100r_2000.m3u8?sid=1&sub_m3u8=true")!

    @Test func addressesRoundTripThroughTheLoaderScheme() {
        let url = URL(string: "https://openhls-hw.douyucdn2.cn/live/100r_2000.m3u8?txSecret=a&token=b")!
        let address = LiveRepair.address(url)
        #expect(address.absoluteString == "tvbox-live-repair://openhls-hw.douyucdn2.cn/live/100r_2000.m3u8?txSecret=a&token=b")
        #expect(LiveRepair.upstream(address) == url)
        #expect(LiveRepair.upstream(url) == nil)
        #expect(LiveRepair.asset(for: url) == nil && LiveRepair.asset(for: address) != nil)
    }

    /// Rooms sharing one CDN host each keep their own headers: opening the second room must not
    /// overwrite the first room's Referer/Cookie, and a master's variants inherit its headers.
    @Test func headersBelongToThePlaylistNotTheHost() throws {
        let roomA = URL(string: "https://edge.example.com/live/room-a.m3u8?token=a")!
        let roomB = URL(string: "https://edge.example.com/live/room-b.m3u8?token=b")!
        let addressA = LiveRepair.address(roomA, headers: ["Referer": "https://a.example/", "Cookie": "a=1"])
        _ = LiveRepair.address(roomB, headers: ["Referer": "https://b.example/", "Cookie": "b=2"])
        // By the loader address and by the server address alike.
        #expect(LiveRepair.headers(for: addressA) == ["Referer": "https://a.example/", "Cookie": "a=1"])
        #expect(LiveRepair.headers(for: roomA) == ["Referer": "https://a.example/", "Cookie": "a=1"])
        #expect(LiveRepair.headers(for: roomB) == ["Referer": "https://b.example/", "Cookie": "b=2"])
        // Same path, different signed query: a different playlist.
        #expect(LiveRepair.headers(for: URL(string: "https://edge.example.com/live/room-a.m3u8?token=other")!).isEmpty)
        // A variant named by room A's master is fetched with room A's headers.
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nvariant.m3u8?token=v\n"
        let lines = LiveRepair.rewrite(master, origin: roomA, headers: LiveRepair.headers(for: roomA)).components(separatedBy: "\n")
        let variant = try #require(lines.first { $0.hasPrefix(LiveRepair.scheme) }.flatMap(URL.init(string:)))
        #expect(LiveRepair.headers(for: variant) == ["Referer": "https://a.example/", "Cookie": "a=1"])
    }

    @Test func masterSendsVariantsBackThroughTheLoader() {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=2560000\nhttps://edge.example.com/openhls/live/100r_2000.m3u8?sid=2&sub_m3u8=true\n"
        let lines = LiveRepair.rewrite(master, origin: origin).components(separatedBy: "\n")
        #expect(lines.contains("tvbox-live-repair://edge.example.com/openhls/live/100r_2000.m3u8?sid=2&sub_m3u8=true"))
    }

    /// A room's first playlist from a cold edge: the discontinuity before segment 0 comes and goes
    /// between reloads, which AVPlayer rejects (-12312), so it never reaches the player.
    @Test func dropsTheDiscontinuityBeforeTheStreamsFirstSegment() {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-TARGETDURATION:2
        #EXT-X-DISCONTINUITY
        #EXTINF:1.966,
        100r_2000_hw_0.ts?vhost=a&edge_slice=true
        #EXTINF:2.000,
        100r_2000_hw_1.ts?vhost=a&edge_slice=true
        """
        let lines = LiveRepair.rewrite(playlist, origin: origin).components(separatedBy: "\n")
        #expect(!lines.contains("#EXT-X-DISCONTINUITY"))
        // Segments load from the CDN directly, not through the loader.
        #expect(lines.contains("https://edge.example.com/openhls/live/100r_2000_hw_0.ts?vhost=a&edge_slice=true"))
        #expect(lines.filter { $0.hasPrefix("#EXTINF") }.count == 2)
    }

    @Test func keepsRealDiscontinuities() {
        // Later in the stream, or between segments, a discontinuity means something.
        let later = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:7\n#EXT-X-DISCONTINUITY\n#EXTINF:2.0,\na_7.ts\n"
        #expect(LiveRepair.rewrite(later, origin: origin).contains("#EXT-X-DISCONTINUITY"))
        let between = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:0\n#EXTINF:2.0,\na_0.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2.0,\na_1.ts\n"
        #expect(LiveRepair.rewrite(between, origin: origin).contains("#EXT-X-DISCONTINUITY"))
    }

    @Test func resolvesAttributeAddresses() {
        let playlist = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:3\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin?k=1\"\n#EXTINF:2.0,\na_3.ts\n"
        #expect(LiveRepair.rewrite(playlist, origin: origin).contains("URI=\"https://edge.example.com/openhls/live/key.bin?k=1\""))
    }

    /// A relay that signs each segment address anew in every reload: a segment keeps the address it first had.
    @Test func segmentsKeepTheirFirstAddressAcrossReloads() {
        func playlist(_ sequence: Int, _ names: [String]) -> String {
            "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:\(sequence)\n" + names.map { "#EXTINF:2.0,\nhttps://relay.example.com/segment?\($0)" }.joined(separator: "\n")
        }
        let key = "steady-test-\(UUID().uuidString)"
        let first = LiveRepair.steady(playlist(5, ["n=5&sig=a", "n=6&sig=a"]), playlist: key)
        #expect(first == playlist(5, ["n=5&sig=a", "n=6&sig=a"]))
        let second = LiveRepair.steady(playlist(6, ["n=6&sig=b", "n=7&sig=b"]), playlist: key)
        #expect(second == playlist(6, ["n=6&sig=a", "n=7&sig=b"]))
        // The stream started over: nothing of the old one is kept.
        let restarted = LiveRepair.steady(playlist(0, ["n=0&sig=c"]), playlist: key)
        #expect(restarted == playlist(0, ["n=0&sig=c"]))
        // A finished playlist and a master are left alone.
        let ended = playlist(6, ["n=6&sig=z"]) + "\n#EXT-X-ENDLIST"
        #expect(LiveRepair.steady(ended, playlist: key) == ended)
    }

    /// A live playlist with no MEDIA-SEQUENCE: counting from 0 on every reload would force each
    /// new window's segments back to the first window's addresses, freezing playback once that
    /// window had played. It is handed over as written, reload after reload.
    @Test func aPlaylistWithoutASequenceIsLeftAsWritten() {
        func window(_ names: [String]) -> String {
            "#EXTM3U\n#EXT-X-TARGETDURATION:2\n" + names.map { "#EXTINF:2.0,\nhttps://relay.example.com/segment?\($0)" }.joined(separator: "\n")
        }
        let key = "steady-noseq-\(UUID().uuidString)"
        #expect(LiveRepair.steady(window(["n=0", "n=1"]), playlist: key) == window(["n=0", "n=1"]))
        #expect(LiveRepair.steady(window(["n=2", "n=3"]), playlist: key) == window(["n=2", "n=3"]))
        // An unreadable sequence is no sequence.
        let garbled = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:soon\n#EXTINF:2.0,\nhttps://relay.example.com/segment?n=4"
        #expect(LiveRepair.steady(garbled, playlist: key) == garbled)
    }
}

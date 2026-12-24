import Foundation
import Testing
@testable import TVCore

struct HLSRemuxDurationTests {
    private let base = URL(string: "https://example.invalid/index.m3u8")!

    @Test func invalidSegmentDurationsKeepOrderAndUseExistingZeroFallback() throws {
        let playlist = """
        #EXTM3U
        #EXT-X-MEDIA-SEQUENCE:100
        #EXTINF:4.25,first
        a.ts
        #EXTINF:nan,
        b.ts
        #EXTINF:inf,
        c.ts
        #EXTINF:-inf,
        d.ts
        #EXTINF:-2,
        e.ts
        #EXTINF:1e30,
        f.ts
        #EXTINF:86400.5,
        g.ts
        #EXTINF:unknown,
        h.ts
        no-duration.ts
        #EXTINF:6.125,last
        i.ts
        #EXT-X-ENDLIST
        """
        let segments = try #require(HLSRemux.segments(playlist, base: base))
        #expect(segments.map(\.duration) == [4.25, 0, 0, 0, 0, 0, 0, 0, 0, 6.125])
        #expect(segments.map(\.sequence) == Array(100...109))
        #expect(segments.map { $0.url.lastPathComponent } == ["a.ts", "b.ts", "c.ts", "d.ts", "e.ts", "f.ts", "g.ts", "h.ts", "no-duration.ts", "i.ts"])
        #expect(HLSRemux.segmentTargetDuration(segments) == 7)
    }

    @Test func targetDurationRejectsInvalidValuesAndPreservesRounding() {
        for value in ["nan", "inf", "-inf", "-1", "1e30", "86400.01", "unknown"] {
            #expect(HLSRemux.targetDuration("#EXTM3U\n#EXT-X-TARGETDURATION:\(value)") == nil)
        }
        #expect(HLSRemux.targetDuration("#EXTM3U") == nil)
        #expect(HLSRemux.targetDuration("#EXTM3U\n#EXT-X-TARGETDURATION: 5.25") == 6)
        #expect(HLSRemux.targetDuration("#EXTM3U\n#EXT-X-TARGETDURATION:86400") == 86_400)
        #expect(HLSRemux.targetDuration("#EXTM3U\n#EXT-X-TARGETDURATION:0") == 0)
    }

    @Test func tinyPositiveDurationUsesExistingBandwidthFallback() throws {
        let segments = try #require(HLSRemux.segments("#EXTM3U\n#EXTINF:1e-300,\na.ts", base: base))
        #expect(segments[0].duration == 1e-300)
        let seconds = segments[0].duration
        #expect(HLSRemuxSession.bandwidth(bytes: 1_000_000, seconds: seconds, width: 1280, height: 720) == 8_000_000)
        #expect(HLSRemuxSession.bandwidth(bytes: 1_000_000, seconds: 0, width: 1280, height: 720) == 8_000_000)
        #expect(HLSRemuxSession.bandwidth(bytes: 1_000_000, seconds: 2, width: 1280, height: 720) == 6_000_000)
        #expect(HLSRemuxSession.bandwidth(bytes: 1_000_000, seconds: seconds, width: 3840, height: 2160) == 100_000_000)
    }

    @Test func refreshedPlaylistUsesOnlyBoundedDurationsForItsTarget() throws {
        let initial = try #require(HLSRemux.segments("#EXTM3U\n#EXTINF:2.1,\na.ts", base: base))
        let fresh = try #require(HLSRemux.segments("#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:1\n#EXTINF:1e300,\nb.ts\n#EXTINF:8.25,\nc.ts", base: base))
        let boundary = try #require(HLSRemux.segments("#EXTM3U\n#EXTINF:86400,\nd.ts", base: base))
        #expect(HLSRemux.segmentTargetDuration(initial) == 3)
        #expect(HLSRemux.segmentTargetDuration(fresh) == 9)
        #expect(HLSRemux.segmentTargetDuration(boundary) == 86_400)
        #expect(HLSRemux.segmentTargetDuration([]) == nil)
        #expect(fresh.map(\.duration) == [0, 8.25])
    }
}

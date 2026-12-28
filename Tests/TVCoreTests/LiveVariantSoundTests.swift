import Foundation
import Testing
@testable import TVCore

/// A live plugin's quality that is one variant of a demuxed master plays with the master's audio rendition.
struct LiveVariantSoundTests {
    let master = URL(string: "https://manifest.example.com/api/manifest/hls_variant/id/1/demuxed/1/maudio/1/file/index.m3u8")!
    let text = """
    #EXTM3U
    #EXT-X-INDEPENDENT-SEGMENTS
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES,URI="../audio/234/playlist/index.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="999",NAME="Other",URI="https://cdn.example.com/audio/999/index.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=4500000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,FRAME-RATE=30,AUDIO="234"
    https://manifest.example.com/api/manifest/hls_playlist/itag/301/playlist/index.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=2500000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720,AUDIO="234"
    ../variant/720p/playlist/index.m3u8?sig=a%2Fb

    """

    @Test func keepsOnlyThePickedVariantAndItsAudio() throws {
        let variant = URL(string: "https://manifest.example.com/api/manifest/hls_variant/id/1/demuxed/1/maudio/1/variant/720p/playlist/index.m3u8?sig=a%2Fb")!
        let trimmed = try #require(LiveVariantSound.trimmed(text, origin: master, to: variant))
        #expect(trimmed == """
        #EXTM3U
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES,URI="https://manifest.example.com/api/manifest/hls_variant/id/1/demuxed/1/maudio/1/audio/234/playlist/index.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=2500000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=1280x720,AUDIO="234"
        https://manifest.example.com/api/manifest/hls_variant/id/1/demuxed/1/maudio/1/variant/720p/playlist/index.m3u8?sig=a%2Fb

        """)
    }

    @Test func matchesAVariantWhoseQueryIsSpelledDifferently() {
        let variant = URL(string: "https://manifest.example.com/api/manifest/hls_variant/id/1/demuxed/1/maudio/1/variant/720p/playlist/index.m3u8?sig=a/b")!
        #expect(LiveVariantSound.trimmed(text, origin: master, to: variant)?.contains("RESOLUTION=1280x720") == true)
    }

    @Test func leavesAloneWhatItCannotPair() {
        // Not listed by this master.
        #expect(LiveVariantSound.trimmed(text, origin: master, to: URL(string: "https://elsewhere.example.com/live/index.m3u8")!) == nil)
        // A variant naming no audio group carries its own sound.
        let muxed = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\nlow.m3u8\n"
        #expect(LiveVariantSound.trimmed(muxed, origin: master, to: URL(string: "low.m3u8", relativeTo: master)!.absoluteURL) == nil)
        // A media playlist is no master.
        #expect(LiveVariantSound.trimmed("#EXTM3U\n#EXTINF:2,\na.ts\n", origin: master, to: master) == nil)
    }

    @Test func servesTheTrimmedMasterThroughTheLoader() throws {
        let variant = URL(string: "https://manifest.example.com/api/manifest/hls_playlist/itag/301/playlist/index.m3u8")!
        let address = try #require(LiveVariantSound.serve(variant, of: master, text: text, headers: ["User-Agent": "libmpv"]))
        #expect(address.scheme == LiveRepair.scheme)
        // The player's checks read the whole master from the server.
        #expect(LiveRepair.upstream(address) == master)
        #expect(LiveRepair.headers(for: address) == ["User-Agent": "libmpv"])
        let served = try #require(LiveVariantSound.text(for: address))
        #expect(served.contains("RESOLUTION=1920x1080") && !served.contains("RESOLUTION=1280x720"))
        #expect(LiveVariantSound.text(for: LiveRepair.address(master)) == nil)
    }

    /// A server that signs each reading's addresses in their paths lists the picked quality under another one (#10601).
    @Test func aQualitySignedAnewIsFoundByItsHeight() throws {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,URI="https://live.example.com/sig/B/audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=1280x720,AUDIO="234"
        https://live.example.com/sig/B/itag/232/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=1920x1080,AUDIO="234"
        https://live.example.com/sig/B/itag/270/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3000,RESOLUTION=1920x1080,AUDIO="234"
        https://live.example.com/sig/B/itag/614/index.m3u8
        """
        let master = URL(string: "https://live.example.com/master.m3u8")!, picked = URL(string: "https://live.example.com/sig/A/itag/614/index.m3u8")!
        #expect(LiveVariantSound.trimmed(text, origin: master, to: picked) == nil)
        let trimmed = try #require(LiveVariantSound.trimmed(text, origin: master, to: picked, height: 1080))
        #expect(trimmed.contains("sig/B/itag/614") && trimmed.contains("sig/B/audio.m3u8") && !trimmed.contains("itag/270"))
        #expect(LiveVariantSound.trimmed(text, origin: master, to: picked, height: 480) == nil)
        #expect(LiveVariantSound.trimmed(text, origin: master, to: URL(string: "https://elsewhere.example.com/a.m3u8")!, height: 1080) == nil)
    }
}

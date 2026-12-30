import Foundation
import Testing
@testable import TVCore

private func media(_ segments: [String], target: Int? = 10, seconds: Double = 9.97667, header: String = "#EXTM3U") -> String {
    var lines = header.isEmpty ? [] : [header]
    if let target { lines.append("#EXT-X-TARGETDURATION:\(target)") }
    lines += ["#EXT-X-VERSION:3", "#EXT-X-MEDIA-SEQUENCE:0"]
    for segment in segments { lines += ["#EXTINF:\(seconds),", segment] }
    return (lines + ["#EXT-X-ENDLIST"]).joined(separator: "\n") + "\n"
}

@Test func aWellFormedPlaylistComesBackAsItWas() {
    let text = media(["s0.ts", "https://cdn.example/v/s1.ts?token=a%20b&x=1"])
    let result = HLSSanitizer.sanitize(text)
    #expect(result.fixes.isEmpty)
    #expect(result.text == text)
    let master = "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"aac\",NAME=\"English\",URI=\"en.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=800000,CODECS=\"avc1.4d401f,mp4a.40.2\",AUDIO=\"aac\"\nv.m3u8\n"
    #expect(HLSSanitizer.sanitize(master).fixes.isEmpty)
}

@Test func textBeforeThePlaylistOrNoHeaderIsRepaired() {
    // AVPlayer answers either with -1002, "unsupported URL".
    let notice = "<br />\n<b>Notice</b>: Undefined index: id in <b>/www/index.php</b><br />\n" + media(["s0.ts"])
    let repaired = HLSSanitizer.sanitize(notice)
    #expect(repaired.fixes == ["header"])
    #expect(repaired.text.hasPrefix("#EXTM3U\n#EXT-X-TARGETDURATION:10"))
    let bare = HLSSanitizer.sanitize(media(["s0.ts"], header: ""))
    #expect(bare.fixes == ["header"])
    #expect(bare.text.hasPrefix("#EXTM3U\n"))
}

@Test func malformedDurationsDoNotTrap() {
    // Playlists come from servers nobody vetted: `Int(1e30)`, `Int(.infinity)` and `Int(.nan)` all trap, so a
    // malformed numeric tag used to crash the app instead of failing to play. Each declares version 3, as its decimal
    // durations need, so only the durations are at stake.
    for target in ["inf", "nan", "-1e30"] {
        let text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:\(target)\n#EXTINF:9.97667,\ns0.ts\n#EXT-X-ENDLIST\n"
        let result = HLSSanitizer.sanitize(text)
        #expect(result.fixes == ["target-duration"])
        #expect(result.text.contains("#EXT-X-TARGETDURATION:10\n"))
    }
    // A target duration beyond Int's range clamps to a day instead of trapping on conversion.
    #expect(HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:1e30\n#EXTINF:9.97667,\ns0.ts\n#EXT-X-ENDLIST\n").fixes.isEmpty)
    for seconds in ["1e400", "inf", "nan"] {
        let text = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:\(seconds),\ns0.ts\n#EXT-X-ENDLIST\n"
        #expect(HLSSanitizer.sanitize(text).fixes.isEmpty)
    }
    // A finite but absurd segment length is clamped to a day, and the target follows it there.
    let huge = HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:10\n#EXTINF:1e30,\ns0.ts\n#EXT-X-ENDLIST\n")
    #expect(huge.text.contains("#EXT-X-TARGETDURATION:86400\n"))
    // A resolution height no picture has must not overflow the bandwidth guess either.
    let master = "#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=1280x9999999999999999\nv.m3u8\n"
    #expect(HLSSanitizer.sanitize(master).text.contains("BANDWIDTH=17280000"))
    // A target duration of 0 is raised to 1, not "repaired" back to 0.
    let zero = HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:0\n#EXTINF:0,\ns0.ts\n#EXT-X-ENDLIST\n")
    #expect(zero.text.contains("#EXT-X-TARGETDURATION:1\n"))
    // A BANDWIDTH that isn't a positive number is replaced in place, not left for AVPlayer to refuse,
    // and never duplicated.
    for bandwidth in ["0", "abc", "-5"] {
        let variant = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=\(bandwidth),RESOLUTION=1280x720\nv.m3u8\n"
        let result = HLSSanitizer.sanitize(variant)
        #expect(result.fixes == ["bandwidth"])
        #expect(result.text.contains("BANDWIDTH=2880000,RESOLUTION=1280x720"))
        #expect(result.text.components(separatedBy: "BANDWIDTH").count == 2)
    }
}

@Test func addressesWithSpacesOrChineseAreEncoded() {
    // AVPlayer sends them unencoded and the server answers 400.
    let result = HLSSanitizer.sanitize(media(["seg 0.ts", "片段1.ts", "a|b.ts", "ok%20already.ts", "100%.ts"]))
    #expect(result.fixes == ["uri-encoding"])
    #expect(result.text.contains("\nseg%200.ts\n"))
    #expect(result.text.contains("\n%E7%89%87%E6%AE%B51.ts\n"))
    #expect(result.text.contains("\na%7Cb.ts\n"))
    #expect(result.text.contains("\nok%20already.ts\n"))
    #expect(result.text.contains("\n100%25.ts\n"))
    // A literal `#` in a segment starts a fragment and is never sent to the server (#3457).
    let fragment = HLSSanitizer.sanitize(media(["seg#1.ts", "sig.ts?x=1#2"]))
    #expect(fragment.fixes == ["uri-encoding"])
    #expect(fragment.text.contains("\nseg%231.ts\n"))
    #expect(fragment.text.contains("\nsig.ts?x=1%232\n"))
    let key = HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXT-X-KEY:METHOD=AES-128,URI=\"key 1.key\",IV=0x1\n#EXTINF:10,\ns.ts\n")
    #expect(key.text.contains("URI=\"key%201.key\",IV=0x1"))
}

@Test func masterPlaylistRepairs() {
    let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="AAC",DEFAULT=YES,URI="a.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="AAC",DEFAULT=NO,URI="b.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="AAC",URI="s.m3u8"
    #EXT-X-STREAM-INF:RESOLUTION=1280x720,CODECS="avc,mp4a",AUDIO="aac"
    v.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=300000,CODECS="avc1.4d401f,mp4a.40.2"
    w.m3u8
    """
    let result = HLSSanitizer.sanitize(master)
    #expect(Set(result.fixes) == ["media-names", "bandwidth", "codecs"])
    #expect(result.text.contains("NAME=\"AAC 2\",DEFAULT=NO"))
    // Another group may use the same name.
    #expect(result.text.contains("GROUP-ID=\"subs\",NAME=\"AAC\","))
    #expect(result.text.contains("#EXT-X-STREAM-INF:BANDWIDTH=2880000,RESOLUTION=1280x720,AUDIO=\"aac\"\nv.m3u8"))
    #expect(result.text.contains("CODECS=\"avc1.4d401f,mp4a.40.2\"\nw.m3u8"))
    // A master playlist has no target duration to add.
    #expect(!result.text.contains("TARGETDURATION"))
}

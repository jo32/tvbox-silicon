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

@Test func aTargetDurationThatSegmentsExceedOrNoneIsRaised() {
    // AVPlayer: -12642, playlist parse error.
    let short = HLSSanitizer.sanitize(media(["s0.ts", "s1.ts"], target: 4))
    #expect(short.fixes == ["target-duration"])
    #expect(short.text.contains("#EXT-X-TARGETDURATION:10\n"))
    let missing = HLSSanitizer.sanitize(media(["s0.ts"], target: nil, seconds: 6.006))
    #expect(missing.fixes == ["target-duration"])
    #expect(missing.text.hasPrefix("#EXTM3U\n#EXT-X-TARGETDURATION:7\n"))
    // 10.4 rounds to 10: within a target of 10.
    #expect(HLSSanitizer.sanitize(media(["s0.ts"], target: 10, seconds: 10.4)).fixes.isEmpty)
}

@Test func malformedDurationsDoNotTrap() {
    // Playlists come from servers nobody vetted: `Int(1e30)`, `Int(.infinity)` and `Int(.nan)` all trap, so a
    // malformed numeric tag used to crash the app instead of failing to play.
    for target in ["inf", "nan", "-1e30"] {
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:\(target)\n#EXTINF:9.97667,\ns0.ts\n#EXT-X-ENDLIST\n"
        let result = HLSSanitizer.sanitize(text)
        #expect(result.fixes == ["target-duration"])
        #expect(result.text.contains("#EXT-X-TARGETDURATION:10\n"))
    }
    // A target duration beyond Int's range clamps to a day instead of trapping on conversion.
    #expect(HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-TARGETDURATION:1e30\n#EXTINF:9.97667,\ns0.ts\n#EXT-X-ENDLIST\n").fixes.isEmpty)
    for seconds in ["1e400", "inf", "nan"] {
        let text = "#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:\(seconds),\ns0.ts\n#EXT-X-ENDLIST\n"
        #expect(HLSSanitizer.sanitize(text).fixes.isEmpty)
    }
    // A finite but absurd segment length is clamped to a day, and the target follows it there.
    let huge = HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-TARGETDURATION:10\n#EXTINF:1e30,\ns0.ts\n#EXT-X-ENDLIST\n")
    #expect(huge.text.contains("#EXT-X-TARGETDURATION:86400\n"))
    // A resolution height no picture has must not overflow the bandwidth guess either.
    let master = "#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=1280x9999999999999999\nv.m3u8\n"
    #expect(HLSSanitizer.sanitize(master).text.contains("BANDWIDTH=17280000"))
    // A target duration of 0 is raised to 1, not "repaired" back to 0.
    let zero = HLSSanitizer.sanitize("#EXTM3U\n#EXT-X-TARGETDURATION:0\n#EXTINF:0,\ns0.ts\n#EXT-X-ENDLIST\n")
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

@Test func onlyPlaylistBytesAreReadAsText() {
    #expect(HLSSanitizer.text(Data("\u{FEFF}#EXTM3U\n#EXTINF:1,\na.ts\n".utf8)) == "#EXTM3U\n#EXTINF:1,\na.ts\n")
    #expect(HLSSanitizer.text(Data("{\"code\":403}".utf8)) == nil)
    #expect(HLSSanitizer.text(Data("<html>502 Bad Gateway</html>".utf8)) == nil)
    var ts = Data(repeating: 0, count: 188 * 3); ts[0] = 0x47
    #expect(HLSSanitizer.text(ts) == nil)
    let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    let chinese = "#EXTM3U\n#EXTINF:10,\n片段.ts\n"
    #expect(HLSSanitizer.text(chinese.data(using: gb18030)!) == chinese)
}

@Test func aLongNoticeBeforeThePlaylistIsStillReadAsText() {
    // A PHP notice stack past a kilobyte: `sanitize` could always repair it, but `text` used to
    // refuse the bytes before it got the chance.
    let notice = String(repeating: "<br />\n<b>Warning</b>: Undefined variable in <b>/www/player.php</b><br />\n", count: 30)
    let bytes = Data((notice + media(["s0.ts"])).utf8)
    let text = HLSSanitizer.text(bytes)
    #expect(text != nil)
    #expect(HLSSanitizer.sanitize(text ?? "").fixes == ["header"])
    // Binary bytes stay refused however far in the playlist text sits.
    var binary = Data([0x47, 0x40, 0x11, 0x10]) + Data(repeating: 0, count: 100)
    binary += Data(media(["s0.ts"]).utf8)
    #expect(HLSSanitizer.text(binary) == nil)
}

@Test func addressesInAPlaylistAndWhichArePlaylists() {
    let origin = URL(string: "https://cdn.example/live/master.m3u8")!
    let master = "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"x\",URI=\"audio/a.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhi/index.m3u8\n"
    let found = HLSProxy.addresses(in: master, origin: origin)
    #expect(found.map(\.url.absoluteString) == ["https://cdn.example/live/audio/a.m3u8", "https://cdn.example/live/hi/index.m3u8"])
    let allPlaylists = found.allSatisfy { $0.playlist }
    #expect(allPlaylists)
    let segments = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"data:text/plain;base64,AAAA\"\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\n../s0.m4s\n"
    let media = HLSProxy.addresses(in: segments, origin: origin)
    #expect(media.map(\.url.absoluteString) == ["https://cdn.example/live/init.mp4", "https://cdn.example/s0.m4s"])
    let anyPlaylist = media.contains { $0.playlist }
    #expect(!anyPlaylist)
}

@Test func defineVariablesAreExpanded() {
    // Address lines, quoted attribute values and a hexadecimal value alike; the definitions themselves go, so a
    // playlist served from the proxy's loopback name carries nothing left to expand.
    let media = """
    #EXTM3U
    #EXT-X-VERSION:8
    #EXT-X-DEFINE:NAME="prefix",VALUE="https://cdn.example/v"
    #EXT-X-DEFINE:NAME="iv",VALUE="0123456789abcdef0123456789abcdef"
    #EXT-X-TARGETDURATION:10
    #EXT-X-KEY:METHOD=AES-128,URI="{$prefix}/key.key",IV=0x{$iv}
    #EXT-X-MAP:URI="{$prefix}/init.mp4"
    #EXTINF:10,
    {$prefix}/s0.ts
    #EXT-X-ENDLIST

    """
    let result = HLSSanitizer.sanitize(media)
    #expect(result.fixes == ["define"])
    #expect(!result.text.contains("EXT-X-DEFINE") && !result.text.contains("{$"))
    #expect(result.text.contains("URI=\"https://cdn.example/v/key.key\",IV=0x0123456789abcdef0123456789abcdef"))
    #expect(result.text.contains("URI=\"https://cdn.example/v/init.mp4\""))
    #expect(result.text.contains("\nhttps://cdn.example/v/s0.ts\n"))
    #expect(result.variables == ["prefix": "https://cdn.example/v", "iv": "0123456789abcdef0123456789abcdef"])

    // A multivariant playlist's definitions are what the playlists it lists may import, used there or not.
    let master = """
    #EXTM3U
    #EXT-X-DEFINE:NAME="lang",VALUE="English"
    #EXT-X-DEFINE:NAME="token",VALUE="abc"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="{$lang}",URI="{$lang}.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aac"
    hi.m3u8?token={$token}

    """
    let expanded = HLSSanitizer.sanitize(master)
    #expect(expanded.fixes == ["define"])
    #expect(expanded.text.contains("NAME=\"English\",URI=\"English.m3u8\""))
    #expect(expanded.text.contains("\nhi.m3u8?token=abc\n"))
    #expect(expanded.variables == ["lang": "English", "token": "abc"])
}

@Test func queryParamAndImportVariablesAreExpanded() {
    // `QUERYPARAM` reads the playlist's own address, percent-decoded: a decoded space is encoded again on the
    // way into an address, a decoded slash is the path separator it was meant to be, and `?empty=` is a value.
    let origin = URL(string: "https://cdn.example/live/index.m3u8?token=a%20b&path=x%2Fy&empty=")!
    let media = """
    #EXTM3U
    #EXT-X-VERSION:11
    #EXT-X-DEFINE:QUERYPARAM="token"
    #EXT-X-DEFINE:QUERYPARAM="path"
    #EXT-X-DEFINE:QUERYPARAM="empty"
    #EXT-X-TARGETDURATION:10
    #EXTINF:10,
    {$path}/s0.ts?token={$token}&e={$empty}x
    #EXT-X-ENDLIST

    """
    let result = HLSSanitizer.sanitize(media, origin: origin)
    #expect(Set(result.fixes) == ["define", "uri-encoding"])
    #expect(result.text.contains("\nx/y/s0.ts?token=a%20b&e=x\n"))
    #expect(result.variables == ["token": "a b", "path": "x/y", "empty": ""])

    // `IMPORT` reads what the multivariant playlist defined; a reference that forgot its `IMPORT` is repaired
    // from the same definitions.
    let imported = """
    #EXTM3U
    #EXT-X-DEFINE:IMPORT="prefix"
    #EXT-X-DEFINE:IMPORT="token"
    #EXT-X-TARGETDURATION:10
    #EXTINF:10,
    {$prefix}/s0.ts?token={$token}
    #EXTINF:10,
    {$prefix}/s1.ts?other={$other}
    #EXT-X-ENDLIST

    """
    let fromMaster = HLSSanitizer.sanitize(imported, imported: ["prefix": "https://cdn.example/v", "token": "abc", "other": "xyz"])
    #expect(fromMaster.fixes == ["define"])
    #expect(fromMaster.text.contains("\nhttps://cdn.example/v/s0.ts?token=abc\n"))
    #expect(fromMaster.text.contains("\nhttps://cdn.example/v/s1.ts?other=xyz\n"))
    #expect(fromMaster.variables == ["prefix": "https://cdn.example/v", "token": "abc"])
}

@Test func unresolvableVariablesAreLeftForThePlayer() {
    // An unknown `IMPORT`, a missing query parameter, an undefined name and a cycle: definition and references
    // stay exactly as written, and nothing is reported repaired.
    let imported = "#EXTM3U\n#EXT-X-DEFINE:IMPORT=\"prefix\"\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\n{$prefix}/s0.ts\n#EXT-X-ENDLIST\n"
    let unknown = HLSSanitizer.sanitize(imported)
    #expect(unknown.fixes.isEmpty && unknown.text == imported && unknown.variables.isEmpty)
    let query = "#EXTM3U\n#EXT-X-DEFINE:QUERYPARAM=\"token\"\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\ns0.ts?token={$token}\n#EXT-X-ENDLIST\n"
    for origin in [nil, URL(string: "https://cdn.example/index.m3u8?other=1"), URL(string: "https://cdn.example/index.m3u8?token")] {
        let missing = HLSSanitizer.sanitize(query, origin: origin)
        #expect(missing.fixes.isEmpty && missing.text == query)
    }
    let undefined = media(["{$missing}/s0.ts"])
    #expect(HLSSanitizer.sanitize(undefined).text == undefined)
    // Names are case-sensitive, and a definition without its `VALUE` defines nothing.
    let cased = "#EXTM3U\n#EXT-X-DEFINE:NAME=\"token\",VALUE=\"abc\"\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\ns0.ts?token={$Token}\n#EXT-X-ENDLIST\n"
    #expect(HLSSanitizer.sanitize(cased).text.contains("{$Token}"))
    let malformed = "#EXTM3U\n#EXT-X-DEFINE:NAME=\"token\"\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\ns0.ts?token={$token}\n#EXT-X-ENDLIST\n"
    #expect(HLSSanitizer.sanitize(malformed).text == malformed)
    let cycle = """
    #EXTM3U
    #EXT-X-DEFINE:NAME="a",VALUE="{$b}"
    #EXT-X-DEFINE:NAME="b",VALUE="{$a}"
    #EXT-X-TARGETDURATION:10
    #EXTINF:10,
    {$a}/s0.ts
    #EXT-X-ENDLIST

    """
    let cyclic = HLSSanitizer.sanitize(cycle)
    #expect(cyclic.fixes.isEmpty && cyclic.text == cycle)

    // Another repair in the same playlist must not encode the reference it leaves behind.
    let spaced = HLSSanitizer.sanitize(media(["{$missing}/seg 0.ts"]))
    #expect(spaced.fixes == ["uri-encoding"])
    #expect(spaced.text.contains("\n{$missing}/seg%200.ts\n"))
    // A definition nothing references is dropped even when it can't be resolved: a `QUERYPARAM` left in a
    // playlist served from the proxy's loopback name would fail the whole playlist over a variable nobody uses.
    let unused = "#EXTM3U\n#EXT-X-DEFINE:QUERYPARAM=\"token\"\n#EXT-X-TARGETDURATION:10\n#EXTINF:10,\ns0.ts\n#EXT-X-ENDLIST\n"
    let dropped = HLSSanitizer.sanitize(unused)
    #expect(dropped.fixes == ["define"] && !dropped.text.contains("EXT-X-DEFINE"))
}

@Test func duplicateAndChainedDefinitions() {
    // A name defined twice fails a strict parser; the first definition wins and both lines go. A value may
    // reference an earlier (or later) variable, and may be empty.
    let text = """
    #EXTM3U
    #EXT-X-DEFINE:NAME="base",VALUE="https://cdn.example"
    #EXT-X-DEFINE:NAME="prefix",VALUE="{$base}/v"
    #EXT-X-DEFINE:NAME="prefix",VALUE="https://other.example"
    #EXT-X-DEFINE:NAME="suffix",VALUE=""
    #EXT-X-TARGETDURATION:10
    #EXTINF:10,
    {$prefix}/s0{$suffix}.ts
    #EXT-X-ENDLIST

    """
    let result = HLSSanitizer.sanitize(text)
    #expect(result.fixes == ["define"])
    #expect(result.text.contains("\nhttps://cdn.example/v/s0.ts\n"))
    #expect(!result.text.contains("EXT-X-DEFINE"))
    #expect(result.variables["prefix"] == "https://cdn.example/v")
}

@Test func addressesExpandDefinesAndSkipUnresolvableOnes() {
    let origin = URL(string: "https://cdn.example/live/master.m3u8")!
    let master = """
    #EXTM3U
    #EXT-X-DEFINE:NAME="prefix",VALUE="https://cdn.example/live/hi"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="audio/a.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=1
    {$prefix}/index.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=2
    {$missing}/index.m3u8

    """
    let found = HLSProxy.addresses(in: master, origin: origin)
    #expect(found.map(\.url.absoluteString) == ["https://cdn.example/live/audio/a.m3u8", "https://cdn.example/live/hi/index.m3u8"])
}

@Test func failuresTheProxyGetsPast() {
    func failure(_ domain: String, _ code: Int, under: NSError? = nil) -> NSError {
        NSError(domain: domain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
    #expect(HLSProxy.recovers(failure(NSURLErrorDomain, -1008, under: failure("CoreMediaErrorDomain", -12884))))
    #expect(HLSProxy.recovers(failure(NSURLErrorDomain, -1002, under: failure("CoreMediaErrorDomain", -1002))))
    #expect(HLSProxy.recovers(failure("CoreMediaErrorDomain", -12642)))
    #expect(HLSProxy.recovers(failure("AVFoundationErrorDomain", -11848, under: failure("CoreMediaErrorDomain", -15517))))
    let onDemandFailure = failure("CoreMediaErrorDomain", -12718)
    #expect(!HLSProxy.recovers(onDemandFailure))
    #expect(HLSProxy.recovers(failure("AVFoundationErrorDomain", -11800, under: onDemandFailure), onDemandPlaylist: true))
    #expect(!HLSProxy.recovers(failure(NSOSStatusErrorDomain, -12718), onDemandPlaylist: true))
    // An expired link, a missing file, a refused codec: asking again through the proxy changes nothing.
    #expect(!HLSProxy.recovers(failure(NSURLErrorDomain, -1102, under: failure("CoreMediaErrorDomain", -12660))))
    #expect(!HLSProxy.recovers(failure(NSURLErrorDomain, -1100, under: failure("CoreMediaErrorDomain", -12938))))
    #expect(!HLSProxy.recovers(failure("AVFoundationErrorDomain", -11821)))
    #expect(!HLSProxy.recovers(nil))
    let badRequest = NSError(domain: "CoreMediaErrorDomain", code: -16845, userInfo: [NSLocalizedDescriptionKey: "The operation couldn’t be completed. (CoreMediaErrorDomain error -16845 - HTTP 400: (unhandled))"])
    #expect(HLSProxy.recovers(failure(NSURLErrorDomain, -1008, under: badRequest)))
    let tooMany = NSError(domain: "CoreMediaErrorDomain", code: -16845, userInfo: [NSLocalizedDescriptionKey: "(CoreMediaErrorDomain error -16845 - HTTP 429: (unhandled))"])
    #expect(!HLSProxy.recovers(failure(NSURLErrorDomain, -1008, under: tooMany)))
    #expect(HLSProxy.transient(URLError(.timedOut)))
    #expect(HLSProxy.transient(URLError(.networkConnectionLost)))
    #expect(!HLSProxy.transient(URLError(.notConnectedToInternet)))
    #expect(!HLSProxy.transient(URLError(.serverCertificateUntrusted)))
    #expect(HLSProxy.transient(status: 502) && HLSProxy.transient(status: 503) && !HLSProxy.transient(status: 404) && !HLSProxy.transient(status: 403))
    #expect(HLSProxy.gatewayStatus(for: URLError(.timedOut)) == 504)
    #expect(HLSProxy.gatewayFailure(failure(NSURLErrorDomain, -1008, under: failure("CoreMediaErrorDomain", -16848))))
    #expect(HLSProxy.gatewayFailure(failure(NSURLErrorDomain, -1008, under: failure("CoreMediaErrorDomain", -16850))))
    #expect(!HLSProxy.gatewayFailure(failure(NSURLErrorDomain, -1008, under: failure("CoreMediaErrorDomain", -16847))))
    #expect(!HLSProxy.gatewayFailure(nil))
    #expect(HLSProxy.gatewayStatus(for: URLError(.cannotFindHost)) == 502)
}

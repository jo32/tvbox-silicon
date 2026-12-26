import Foundation
import Testing
import VideoToolbox
@testable import TVCore

/// One at a time: some set the files `DashFileProtocol` serves.
@Suite(.serialized) struct DashStreamsTests {
    /// Resolving the next episode ahead every few minutes of a long video must not drop the playback a player
    /// still reads (#4802): AVPlayer then failed mid-video with "This playback has expired".
    @Test func aPlayedStreamOutlivesLaterResolutions() throws {
        let store = PlaylistStore()
        func add() -> URL {
            let token = PlaylistStore.token()
            store.add(["master.m3u8": "#EXTM3U"], token: token)
            return URL(string: "\(DashStreams.scheme)://\(token)/master.m3u8")!
        }
        let playing = add()
        store.keep(playing)
        let later = (0..<12).map { _ in add() }
        #expect(store.playlist(playing) == "#EXTM3U")
        // Only the four newest of the others stay.
        #expect(later.filter { store.playlist($0) != nil } == Array(later.suffix(4)))
        // Once players moved on to newer playbacks, the old one goes the usual way.
        for url in later.suffix(3) { store.keep(url) }
        _ = (0..<5).map { _ in add() }
        #expect(store.playlist(playing) == nil)
        #expect(later.suffix(3).allSatisfy { store.playlist($0) != nil })
    }

    @Test func recommendedSourcesRequireAnExplicitSubscription() throws {
        let data = Data(#"{"spider":"./x.jar","sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/api"}],"lives":[{"name":"TV","url":"https://example.com/tv.m3u"}]}"#.utf8)
        let subscription = try Subscription.parse(data, origin: URL(string: "https://example.com/sub.json")!)
        let cloud = try Subscription.parse(Data(#"""
        {"yingxia":{"version":1},
         "sites":[{"key":"builtin.bilibili","name":"Bilibili","type":3,"api":"https://s.example/v1/js/bili.1.js","ext":{"builtin":true},
                    "yingxia":{"builtin":true,"account":"bilibili","names":{"zh-Hans":"哔哩哔哩","en":"Bilibili"}}},
                   {"key":"a","name":"Clash","type":3,"api":"https://s.example/v1/js/a.js","yingxia":{"builtin":true}}],
         "lives":[{"name":"Douyu Live","url":"douyu-live://rooms"}],
         "yingxiaLive":[{"id":"douyu","scheme":"douyu-live","api":"https://s.example/v1/js/live-douyu.1.js","name":"Douyu Live","tint":"#FF6B1A","glyph":"斗"}]}
        """#.utf8), origin: URL(string: "https://s.example/sub.json")!)
        #expect(CloudSources.accepts(cloud))
        let shown = try #require(Subscription.merge([subscription, cloud]))
        // Drives signed in on this machine add their "My <drive>" sources too; they don't matter here.
        let keys = { (subscription: Subscription) in subscription.sites.map(\.key).filter { !$0.hasPrefix(CloudFilesSource.keyPrefix) } }
        // Only explicit subscription merging adds the recommended source; clashes keep provenance.
        #expect(keys(shown).prefix(2) == ["a", "builtin.bilibili"])
        #expect(keys(try #require(Subscription.merge([shown, cloud]))) == keys(shown))
        #expect(shown.lives.map(\.url.absoluteString) == ["https://example.com/tv.m3u", "douyu-live://rooms"])
        #expect(keys(subscription.withCloudFiles()) == ["a"])
        let site = try #require(shown.sites.first { $0.key == "builtin.bilibili" })
        #expect(site.isBuiltIn && site.isBilibili && site.runsInProcess && site.account == "bilibili")
        let ext = try #require(try site.pluginExtension(origin: nil)?.object)
        #expect(ext["builtin"] == .bool(true) && ext["lang"]?.string?.isEmpty == false && ext["cookie"] != nil)
        #expect(ext["decodes"] == .array([.string("bvc2")]))
        #expect(Site.localizedName(["yingxia": .object(["names": .object(["zh-Hans": .string("哔哩哔哩")])])], language: "zh-Hans") == "哔哩哔哩")
        // The live platforms are read from the copy the app keeps.
        let saved = CloudSources.current
        defer { CloudSources.current = saved }
        CloudSources.current = cloud
        #expect(try CloudSources.address == cloud.origin)
        let douyu = try #require(LivePlatform(rawValue: "douyu"))
        #expect(LivePlatform(scheme: "douyu-live") == douyu && douyu.glyph == "斗" && douyu.searchable)
        #expect(shown.lives.last?.platform == douyu && shown.lives.first?.platform == nil)
        #expect(LiveCatalog.room(URL(string: "douyu-live://room/9999")!)?.id == "9999" && !LiveCatalog.isRoom(URL(string: "huya-live://room/1")!))
        // Disabling/removing the explicit subscription clears services instead of keeping an automatic copy.
        CloudSources.current = nil
        #expect(CloudSources.site(where: \.isBilibili) == nil)
        #expect(CloudSources.platforms.isEmpty && CloudMusic.current == nil)
        #expect(throws: TVError.self) { try CloudSources.address }
        // An app reads only the subscription versions it knows.
        #expect(!CloudSources.accepts(try Subscription.parse(Data(#"{"yingxia":{"version":2},"sites":[{"key":"x","type":3,"api":"https://x/x.js"}]}"#.utf8), origin: URL(string: "https://s.example/sub.json")!)))
    }

    @Test func biliProxyAddressesAndDanmakuFeedsNameTheirVideo() {
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:9978/proxy?do=bili&aid=1&cid=2&ep=3") == "1_2_3")
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:9978/proxy?do=bili&aid=1&cid=2") == "1_2")
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:9978/proxy?do=other&aid=1&cid=2") == nil)
        // #4101: the film and TV Bili spider's play result, as it answers on the device.
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:9978/proxy?do=biliys&type=mpd&media=1&aid=1455924625&bvid=BV15i421v7FQ&cid=1602741036&qn=32") == "1455924625_1602741036")
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:-1/proxy?do=biliys&aid=1&cid=2") == "1_2")
        #expect(CatalogClient.bilibiliProxyID("http://127.0.0.1:9978/proxy?do=biliys&bvid=BV15i421v7FQ&cid=2") == nil)
        #expect(DanmakuSource.bilibiliCID("https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=12345") == "12345")
        #expect(DanmakuSource.bilibiliCID("https://example.com/dm?oid=12345") == nil)
    }

    @Test func segmentIndexListsFragmentsAfterTheBox() throws {
        // sidx v0: timescale 1000, first_offset 0, two references of 100 and 50 bytes.
        var box: [UInt8] = []
        func u32(_ value: Int) { box += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        u32(56); box += Array("sidx".utf8); u32(0); u32(1); u32(1000); u32(0); u32(0); box += [0, 0, 0, 2]
        u32(100); u32(2000); u32(0x9000_0000)
        u32(50); u32(1500); u32(0x9000_0000)
        let index = try SegmentIndex(sidx: Data(box), at: 900, initialization: 0...899, url: URL(string: "https://cdn.example/v.m4s")!)
        #expect(index.references.map(\.offset) == [956, 1056])
        #expect(index.references.map(\.size) == [100, 50])
        #expect(index.bitRates.peak == 400)
        #expect(index.bitRates.average == 342)
    }

    /// HDR10 episodes whose play result or manifest names no range were declared SDR, which AVPlayer refuses with
    /// -12927 (#7092). The range comes from the file's initialization section: its `colr` box, else its HEVC parameter sets.
    @Test func initializationSectionsNameTheirTransfer() {
        let fixture = HDRFixture()
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.hvcC + fixture.colr(16))) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(18))) == 18)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(1))) == 1)
        // No colr box, or one that says "unspecified": the parameter sets' VUI says PQ.
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.hvcC)) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization(fixture.colr(2) + fixture.hvcC)) == 16)
        #expect(DashStreams.transfer(initialization: fixture.initialization([])) == nil)
        #expect(DashStreams.transfer(initialization: Data([0, 0, 0, 200] + Array("moov".utf8) + [0, 0])) == nil)
    }

    @Test func anHDR10PictureWithoutANamedRangeIsDeclaredPQ() async throws {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) else { return }
        let fixture = HDRFixture()
        func file(_ entry: [UInt8]) -> (Data, [String: JSONValue]) {
            let head = fixture.initialization(entry)
            let file = head + fixture.sidx
            return (file, ["codecs": .string("hvc1.2.4.L153.90"), "width": .number(3840), "height": .number(2160), "bandwidth": .number(9_000_000),
                           "initialization": .string("0-\(head.count - 1)"), "indexRange": .string("\(head.count)-\(file.count - 1)")])
        }
        let (hdr, hdrFields) = file(fixture.hvcC)
        let (sdr, sdrFields) = file(fixture.colr(1))
        DashFileProtocol.files = ["/hdr.m4s": hdr, "/sdr.m4s": sdr]
        var hdrItem = hdrFields, sdrItem = sdrFields, named = hdrFields
        hdrItem["id"] = .number(125); hdrItem["urls"] = .array([.string("https://dash.example/hdr.m4s")])
        sdrItem["id"] = .number(80); sdrItem["urls"] = .array([.string("https://dash.example/sdr.m4s")])
        named["id"] = .number(126); named["urls"] = .array([.string("https://dash.example/hdr.m4s")]); named["range"] = .string("HLG")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DashFileProtocol.self]
        let master = try #require(try await DashStreams.stream(["video": .array([.object(hdrItem), .object(sdrItem), .object(named)])], headers: [:], danmaku: nil,
                                                               session: URLSession(configuration: configuration)))
        let text = try #require(PlaylistStore.shared.playlist(master.deletingLastPathComponent().appendingPathComponent("master.m3u8")))
        let ranges = text.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF") }.map { $0.firstMatch(of: /VIDEO-RANGE=(\w+)/).map { String($0.1) } }
        // Quality 126 keeps the range its result names; 125 reads PQ from its file; 80's file says BT.709.
        #expect(ranges == ["HLG", "PQ", "SDR"])
        // AVPlayer drops an HDR quality that names no FRAME-RATE, as these don't.
        let rates = text.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF") }.map { $0.contains("FRAME-RATE=30.000") }
        #expect(rates == [true, true, false])
    }

    /// The highest-bandwidth audio's index failing used to leave the stream with no audio group at
    /// all, even when a lower rendition was reachable. It falls back in descending order.
    @Test func unreachableBestAudioFallsBackToTheNextRendition() async throws {
        let fixture = HDRFixture()
        let head = fixture.initialization(fixture.colr(1))
        let file = head + fixture.sidx
        DashFileProtocol.files = ["/video.m4s": file, "/audio-low.m4s": file]
        func item(_ id: Int, _ codecs: String, _ bandwidth: Int, _ path: String, video: Bool = false) -> JSONValue {
            var fields: [String: JSONValue] = ["id": .number(Double(id)), "codecs": .string(codecs), "bandwidth": .number(Double(bandwidth)),
                                               "urls": .array([.string("https://dash.example\(path)")]),
                                               "initialization": .string("0-\(head.count - 1)"),
                                               "indexRange": .string("\(head.count)-\(file.count - 1)")]
            if video { fields["width"] = .number(1920); fields["height"] = .number(1080) }
            return .object(fields)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DashFileProtocol.self]
        let master = try #require(try await DashStreams.stream(
            ["video": .array([item(80, "avc1.640032", 5_000_000, "/video.m4s", video: true)]),
             "audio": .array([item(30280, "mp4a.40.2", 192_000, "/audio-missing.m4s"),
                              item(30232, "mp4a.40.5", 64_000, "/audio-low.m4s")])],
            headers: [:], danmaku: nil, session: URLSession(configuration: configuration)))
        let text = try #require(PlaylistStore.shared.playlist(master.deletingLastPathComponent().appendingPathComponent("master.m3u8")))
        #expect(text.contains("TYPE=AUDIO"))
        #expect(text.contains("mp4a.40.5") && !text.contains("mp4a.40.2"))
        #expect(PlaylistStore.shared.sources(master).first?.audio.map(\.path) == ["/audio-low.m4s"])
    }

    /// #4011: Bilibili's Dolby Vision and Atmos come in fields of their own, and the file says which Dolby Vision it is.
    @Test func dolbyVisionAndAtmosAreDescribedFromTheFile() async throws {
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) else { return }
        let fixture = HDRFixture()
        func dovi(_ type: String, _ record: [UInt8]) -> [UInt8] { fixture.box(type, record + [UInt8](repeating: 0, count: 24 - record.count)) }
        // dvcC of profile 5 (level 7), dvvC of 8.1 and of 8.4 (level 7), one of no known kind, and none.
        let entries = ["p5": fixture.hvcC + dovi("dvcC", [1, 0, 0x0A, 0x3D, 0x00]), "p81": fixture.hvcC + dovi("dvvC", [1, 0, 0x10, 0x3D, 0x10]),
                       "p84": fixture.hvcC + dovi("dvvC", [1, 0, 0x10, 0x3D, 0x40]), "odd": fixture.hvcC + dovi("dvvC", [1, 0, 0x10, 0x3D, 0x90]), "none": fixture.hvcC]
        let sdr = fixture.initialization(fixture.colr(1))
        var files = ["/dolby/sdr.m4s": sdr + fixture.sidx]
        for (name, entry) in entries { files["/dolby/\(name).m4s"] = fixture.initialization(entry) + fixture.sidx }
        DashFileProtocol.files = files
        func item(_ id: Int, _ name: String, _ codecs: String, _ channels: String? = nil) -> JSONValue {
            let count = files["/dolby/\(name).m4s"]!.count, head = count - fixture.sidx.count
            var fields: [String: JSONValue] = ["id": .number(Double(id)), "codecs": .string(codecs), "bandwidth": .number(1000), "width": .number(3840), "height": .number(2160),
                                               "urls": .array([.string("https://dash.example/dolby/\(name).m4s")]),
                                               "initialization": .string("0-\(head - 1)"), "indexRange": .string("\(head)-\(count - 1)")]
            if let channels { fields["channels"] = .string(channels) }
            return .object(fields)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DashFileProtocol.self]
        let session = URLSession(configuration: configuration)
        func master(_ name: String, _ codecs: String, shows: Bool = true) async throws -> (text: String, qualities: [Int]) {
            let url = try #require(try await DashStreams.stream(
                ["video": .array([item(120, "sdr", "hvc1.1.6.L153.90")]), "dolbyVision": .array([item(126, name, codecs)]),
                 "audio": .array([item(30280, "sdr", "mp4a.40.2")]), "dolbyAudio": .array([item(30250, "sdr", "ec-3", "16/JOC")])],
                headers: [:], danmaku: nil, session: session, showsDolbyVision: shows))
            return (try #require(PlaylistStore.shared.playlist(url)), DashStreams.qualities(for: url).map(\.id))
        }
        let five = try await master("p5", "dvh1.05.07")
        #expect(five.qualities == [126, 120])
        #expect(five.text.contains("CODECS=\"dvh1.05.07,ec-3\"") && five.text.contains("VIDEO-RANGE=PQ") && !five.text.contains("SUPPLEMENTAL-CODECS"))
        #expect(five.text.contains("CHANNELS=\"16/JOC\"") && !five.text.contains("mp4a"))
        let eight = try await master("p81", "hvc1.2.4.L153.90")
        #expect(eight.text.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.07/db1p\"") && eight.text.contains("VIDEO-RANGE=PQ") && eight.text.contains("CODECS=\"hvc1.2.4."))
        let phone = try await master("p84", "hvc1.2.4.H150.90")
        #expect(phone.text.contains("SUPPLEMENTAL-CODECS=\"dvh1.08.07/db4h\"") && phone.text.contains("VIDEO-RANGE=HLG"))
        // A file that doesn't say, one of a kind HLS can't name, and a screen without Dolby Vision: the others play.
        for (name, shows) in [("none", true), ("odd", true), ("p5", false), ("p81", false)] {
            #expect(try await master(name, name == "p5" ? "dvh1.05.07" : "hvc1.2.4.L153.90", shows: shows).qualities == [120], "\(name) \(shows)")
        }
    }

    @Test func representationsReadThePlayResultAndKeepOneCodecPerQuality() throws {
        func stream(_ quality: Int, _ codecs: String, range: String = "SDR") -> Representation? {
            Representation(["id": .number(Double(quality)), "label": .string("Q\(quality)"), "codecs": .string(codecs), "width": .number(1920), "height": .number(1080),
                            "bandwidth": .number(1000), "frameRate": .string("30000/1001"), "range": .string(range),
                            "urls": .array([.string("https://a.example/v.m4s"), .string("ftp://b.example/v")]),
                            "initialization": .string("0-999"), "indexRange": .string("1000-1500")])
        }
        let item = try #require(stream(80, "avc1.640032"))
        #expect(item.urls.map(\.absoluteString) == ["https://a.example/v.m4s"] && item.label == "Q80")
        #expect(item.index == 1000...1500 && item.initialization == 0...999)
        #expect(abs((item.frameRate ?? 0) - 29.97) < 0.01)
        #expect(stream(80, "") == nil)
        // AVC labelled HDR is left out; HEVC and AV1 only where hardware decodes them.
        let chosen = DashStreams.choose([item, stream(80, "hev1.1.6.L150.90")!, stream(64, "avc1.64001F")!, stream(125, "avc1.640033", range: "PQ")!, stream(32, "mp4a")!])
        #expect(chosen.map(\.quality) == [80, 64])
    }

    @Test func segmentBaseOnAnAdaptationSetIsInheritedAndOwnRangesOverride() throws {
        let manifest = """
        <MPD mediaPresentationDuration="PT60S"><Period>
          <AdaptationSet mimeType="video/mp4" codecs="avc1.640032">
            <SegmentBase indexRange="1000-1500"><Initialization range="0-999"/></SegmentBase>
            <Representation id="80" bandwidth="1000" width="1920" height="1080"><BaseURL>https://cdn.example/v80.m4s</BaseURL></Representation>
            <Representation id="64" bandwidth="500" width="1280" height="720">
              <BaseURL>https://cdn.example/v64.m4s</BaseURL>
              <SegmentBase indexRange="2000-2500"><Initialization range="0-499"/></SegmentBase>
            </Representation>
            <Representation id="32" bandwidth="250" width="640" height="360">
              <BaseURL>https://cdn.example/v32.m4s</BaseURL>
              <SegmentBase><Initialization range="0-249"/></SegmentBase>
            </Representation>
          </AdaptationSet>
        </Period></MPD>
        """
        let dash = try #require(DashManifest.dash(Data(manifest.utf8), url: URL(string: "https://cdn.example/manifest.mpd")!))
        let video = try #require(dash["video"]?.array?.compactMap { $0.object })
        #expect(video.count == 3)
        // Inherited whole, overridden whole, and overridden in one range only.
        #expect(video[0]["indexRange"]?.string == "1000-1500" && video[0]["initialization"]?.string == "0-999")
        #expect(video[1]["indexRange"]?.string == "2000-2500" && video[1]["initialization"]?.string == "0-499")
        #expect(video[2]["indexRange"]?.string == "1000-1500" && video[2]["initialization"]?.string == "0-249")
    }
}

/// An HEVC initialization section, as a 10-bit HDR10 encode writes it (parameter sets from x265 with
/// transfer=smpte2084), with or without a `colr` box, and a one-fragment `sidx` to follow it.
private struct HDRFixture {
    func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: (body.count + 8) >> $0) } + Array(type.utf8) + body
    }
    func hex(_ text: String) -> [UInt8] {
        stride(from: 0, to: text.count, by: 2).map { UInt8(text.dropFirst($0).prefix(2), radix: 16)! }
    }
    func colr(_ transfer: UInt8) -> [UInt8] { box("colr", Array("nclx".utf8) + [0, 9, 0, transfer, 0, 9, 0]) }
    var hvcC: [UInt8] {
        let sets = [(32, "40010c01ffff02200000030090000003000003003c959809"),
                    (33, "42010102200000030090000003000003003ca00a080f1365959a4932bc05a84880482000000300200000030321"),
                    (34, "4401c172b46240")]
        return box("hvcC", hex("0102200000009000000000003cf000fcfdfafa00000f") + [UInt8(sets.count)] + sets.flatMap { type, text in
            let nal = hex(text)
            return [UInt8(0x80 | type), 0, 1, UInt8(nal.count >> 8), UInt8(nal.count & 0xff)] + nal
        })
    }
    func initialization(_ entry: [UInt8]) -> Data {
        let stsd = box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + box("hvc1", [UInt8](repeating: 0, count: 78) + entry))
        return Data(box("ftyp", Array("isom".utf8) + [0, 0, 2, 0]) + box("moov", box("trak", box("mdia", box("minf", box("stbl", stsd))))))
    }
    var sidx: Data {
        var box: [UInt8] = []
        func u32(_ value: Int) { box += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        u32(44); box += Array("sidx".utf8); u32(0); u32(1); u32(1000); u32(0); u32(0); box += [0, 0, 0, 1]
        u32(100_000); u32(2000); u32(0x9000_0000)
        return Data(box)
    }
}

/// Answers range requests from `files`, by path.
private final class DashFileProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let file = Self.files[url.path],
              let match = (request.value(forHTTPHeaderField: "Range") ?? "").firstMatch(of: /bytes=(\d+)-(\d+)/),
              let start = Int(match.1), let end = Int(match.2), start <= end, end < file.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: ["Content-Range": "bytes \(start)-\(end)/\(file.count)"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: file.subdata(in: start..<end + 1))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

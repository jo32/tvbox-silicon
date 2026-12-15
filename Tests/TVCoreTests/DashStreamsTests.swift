import Foundation
import Testing
@testable import TVCore

struct DashStreamsTests {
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

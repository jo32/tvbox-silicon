import Foundation
import Testing
@testable import TVCore

// Import Playlist (#3121): link recognition, the readers against saved answers, the text list, and matching.

private final class RoutedTransport: MusicTransport, @unchecked Sendable {
    let route: @Sendable (URLRequest) throws -> MusicHTTPResponse
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { _requests } }
    init(_ route: @escaping @Sendable (URLRequest) throws -> MusicHTTPResponse) { self.route = route }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        lock.withLock { _requests.append(request) }
        return try route(request)
    }
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/playlist-import"))
    return try Data(contentsOf: url)
}

private func ok(_ name: String, url: URL? = nil) throws -> MusicHTTPResponse {
    MusicHTTPResponse(status: 200, body: try fixture(name), url: url)
}

private let missing = MusicHTTPResponse(status: 404, body: Data())

// MARK: - Links

@Suite struct MusicPlaylistLinkTests {
    private func link(_ text: String) -> MusicPlaylistLink? { MusicPlaylistLinks.find(in: text) }

    @Test func neteaseLinks() {
        #expect(link("https://music.163.com/#/playlist?id=8725919816")?.id == "8725919816")
        #expect(link("https://music.163.com/playlist?id=8725919816&userid=1")?.id == "8725919816")
        #expect(link("https://y.music.163.com/m/playlist?id=8725919816&creatorId=1")?.id == "8725919816")
        #expect(link("https://music.163.com/m/playlist/8725919816")?.id == "8725919816")
        #expect(link("https://music.163.com/#/my/m/music/playlist?id=123456")?.id == "123456")
        #expect(link("https://music.163.com/#/discover/toplist?id=3778678")?.id == "3778678")
        // A song is not a playlist.
        #expect(link("https://music.163.com/#/song?id=186016") == nil)
        // Share text with a short link.
        let shared = link("分享Jo的歌单《夜跑》: http://163cn.tv/zoIxm3 (来自@网易云音乐)")
        #expect(shared?.service == .netease)
        #expect(shared?.isShort == true)
        #expect(shared?.url.absoluteString == "http://163cn.tv/zoIxm3")
    }

    @Test func qqLinks() {
        #expect(link("https://y.qq.com/n/ryqq/playlist/9744256455")?.id == "9744256455")
        #expect(link("https://y.qq.com/n/ryqq_v2/playlist/9744256455")?.id == "9744256455")
        #expect(link("https://i.y.qq.com/n2/m/share/details/taoge.html?platform=11&appshare=android_qq&appversion=13020008&hosteuin=oKSq&id=9744256455&ADTAG=wxfshare")?.id == "9744256455")
        #expect(link("https://y.qq.com/w/taoge.html?ADTAG=newyqq.taoge&id=7039335127")?.id == "7039335127")
        #expect(link("https://c6.y.qq.com/base/fcgi-bin/u?__=AbCdEf")?.isShort == true)
        #expect(link("https://y.qq.com/n/ryqq/songDetail/001zMQr71F1Qo8") == nil)
    }

    @Test func kugouLinks() {
        #expect(link("https://www.kugou.com/songlist/gcid_3zbivkavz4z072/")?.id == "gcid_3zbivkavz4z072")
        #expect(link("https://m.kugou.com/share/zlist.html?listid=2&uid=1&type=0&global_collection_id=collection_3_606105881_4_0&sign=x")?.id
                == "collection_3_606105881_4_0")
        #expect(link("https://www.kugou.com/yy/special/single/546903.html")?.id == "special_546903")
        let short = link("我分享了歌单《周杰伦》，快来听吧 https://t1.kugou.com/song.html?id=8JrV8c3Cfv2")
        #expect(short?.service == .kugou)
        #expect(short?.isShort == true)
    }

    @Test func kuwoMiguQishuiLinks() {
        #expect(link("https://www.kuwo.cn/playlist_detail/3460545427")?.id == "3460545427")
        #expect(link("https://m.kuwo.cn/newh5app/playlist_detail/3460545427?from=ip")?.id == "3460545427")
        #expect(link("http://m.kuwo.cn/h5app/playlist/2867567071")?.id == "2867567071")
        #expect(link("https://music.migu.cn/v3/music/playlist/228114498")?.id == "228114498")
        #expect(link("https://h5.nf.migu.cn/app/v4/p/share/playlist/index.html?id=228114498&channel=014000D")?.id == "228114498")
        #expect(link("https://c.migu.cn/00abcD")?.isShort == true)
        #expect(link("https://music.douyin.com/qishui/share/playlist?playlist_id=7351234567890123456&hybrid_sdk_version=bullet")?.id == "7351234567890123456")
        let qishui = link("《2026年热门歌曲》@汽水音乐 https://qishui.douyin.com/s/iABCdef1/")
        #expect(qishui?.service == .qishui)
        #expect(qishui?.isShort == true)
    }

    @Test func globalLinks() {
        let apple = link("https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb")
        #expect(apple?.service == .appleMusic)
        #expect(apple?.id == "pl.f4d106fed2bd41149aaacabb233eb5eb")
        #expect(apple?.storefront == "us")
        #expect(link("https://music.apple.com/cn/playlist/pl.u-AbCdEfGh123?l=en-GB")?.id == "pl.u-AbCdEfGh123")
        #expect(link("https://music.apple.com/us/album/1989/1440935467") == nil)
        #expect(link("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123")?.id == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(link("https://open.spotify.com/intl-de/playlist/37i9dQZF1DXcBWIGoYBM5M")?.id == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(link("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")?.id == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(link("https://spotify.link/AbCdEf")?.isShort == true)
        #expect(link("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT") == nil)
        #expect(link("https://music.youtube.com/playlist?list=PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i")?.id == "PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i")
        #expect(link("https://www.youtube.com/watch?v=abc&list=PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i&index=2")?.service == .youtube)
        #expect(link("https://youtube.com/playlist?list=OLAK5uy_kXyZ0123456789")?.id == "OLAK5uy_kXyZ0123456789")
        // Liked videos and Watch Later are private to their owner.
        #expect(link("https://www.youtube.com/playlist?list=WL") == nil)
        #expect(link("https://www.youtube.com/watch?v=dQw4w9WgXcQ") == nil)
    }

    @Test func bareDomainsAndPunctuation() {
        #expect(link("look: music.163.com/playlist?id=42，好听")?.id == "42")
        #expect(link("（https://y.qq.com/n/ryqq/playlist/9744256455）")?.id == "9744256455")
        #expect(MusicPlaylistLinks.hasLink("see https://example.com/x"))
        #expect(link("see https://example.com/x") == nil)
        #expect(!MusicPlaylistLinks.hasLink("晴天 - 周杰伦"))
    }
}

// MARK: - Readers

@Suite struct MusicPlaylistReaderTests {
    @Test func netease() async throws {
        let transport = RoutedTransport { request in
            let path = request.url!.path
            if path.contains("playlist/detail") { return try ok("netease-playlist.json") }
            if path.contains("song/detail") { return try ok("netease-songs.json") }
            return missing
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://music.163.com/#/playlist?id=8725919816")
        #expect(playlist.service == .netease)
        #expect(playlist.name == "华语旷世经典5000首（1960-2020）")
        // The ten listed in full, then the rest by ID, in the playlist's order whatever order the details come in.
        #expect(playlist.songs.map(\.title) == ["那些女孩教我的事", "午夜的微风", "愿爱无忧", "柏拉图式想念", "我会好好过"])
        #expect(playlist.songs.map(\.id) == [0, 1, 2, 3, 4])
        #expect(playlist.songs[0].track?.ids[.netease] == "141154")
        #expect(playlist.songs[0].artists == ["品冠"])
        #expect(playlist.unread == 0)
    }

    @Test func neteaseLimit() async throws {
        let transport = RoutedTransport { request in
            request.url!.path.contains("playlist/detail") ? try ok("netease-playlist.json") : try ok("netease-songs.json")
        }
        let playlist = try await MusicPlaylistReader(transport: transport, limit: 2).read("https://music.163.com/playlist?id=1")
        #expect(playlist.songs.count == 2)
        #expect(playlist.unread == 3)
        // Nothing past the limit was asked for.
        #expect(!transport.requests.contains { $0.url!.path.contains("song/detail") })
    }

    @Test func qq() async throws {
        let transport = RoutedTransport { _ in try ok("qq-playlist.json") }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://y.qq.com/n/ryqq/playlist/9744256455")
        #expect(playlist.service == .qq)
        #expect(playlist.name == "1000首经典老歌，8090青春回忆杀")
        #expect(playlist.songs.prefix(3).map(\.title) == ["夜曲", "你不知道的事", "星月神话"])
        #expect(playlist.songs[0].track?.ids[.qq] == "001zMQr71F1Qo8")
        #expect(playlist.total == 1269)
    }

    @Test func kuwo() async throws {
        let transport = RoutedTransport { request in
            // One page only: the second is empty, which ends the read.
            request.url!.query!.contains("pn=0") ? try ok("kuwo-playlist.json")
                : MusicHTTPResponse(status: 200, body: Data(#"{"result":"ok","title":"x","total":630,"musiclist":[]}"#.utf8))
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://www.kuwo.cn/playlist_detail/3460545427")
        #expect(playlist.name == "经典老歌")
        #expect(playlist.total == 630)
        #expect(playlist.songs.count == 3)
        #expect(playlist.songs[0].track?.ids[.kuwo] == "415958245")
        #expect(playlist.songs[0].duration == 260)
        #expect(playlist.songs[0].track?.artwork?.absoluteString == "https://img2.kuwo.cn/star/albumcover/500/45/64/737242735.jpg")
    }

    @Test func migu() async throws {
        let transport = RoutedTransport { request in
            request.url!.path.contains("resource/playlist") ? try ok("migu-info.json") : try ok("migu-songs.json")
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://music.migu.cn/v3/music/playlist/228114498")
        #expect(playlist.name == "最爱周杰伦 · 热门精选，青春记忆")
        #expect(playlist.songs.map(\.title) == ["晴天", "枫", "搁浅"])
        #expect(playlist.songs[0].track?.ids[.migu] == "600902000006889366_60054701923")
        #expect(playlist.songs[0].duration == 270)
        #expect(playlist.total == 50)
    }

    /// Migu serves at most 50 a page whatever pageSize asks, but counts the offset by the size asked, so asking 100
    /// imported 50 of a 96-song playlist and page 2 came back empty (#9597).
    @Test func miguReadsPastTheFirstFifty() async throws {
        let transport = RoutedTransport { request in
            if request.url!.path.contains("resource/playlist") {
                return MusicHTTPResponse(status: 200, body: Data(#"{"code":"000000","data":{"title":"九十六首","musicNum":96}}"#.utf8))
            }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = Int(query.first { $0.name == "pageNo" }?.value ?? "") ?? 1
            let size = Int(query.first { $0.name == "pageSize" }?.value ?? "") ?? 50
            let offset = (page - 1) * size
            let list = (offset..<min(offset + min(size, 50), 96)).map {
                ["contentId": "c\($0)", "copyrightId": "r\($0)", "songName": "歌\($0)", "singer": "歌手"]
            }
            let body = try JSONSerialization.data(withJSONObject: ["code": "000000", "totalCount": list.isEmpty ? 0 : 96, "list": list])
            return MusicHTTPResponse(status: 200, body: body)
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://music.migu.cn/v3/music/playlist/222694839")
        #expect(playlist.songs.count == 96)
        #expect(playlist.songs.last?.title == "歌95")
        #expect(transport.requests.count == 3)
    }

    @Test func kugou() async throws {
        let transport = RoutedTransport { request in
            let url = request.url!
            if url.path.contains("batch_decode") {
                return MusicHTTPResponse(status: 200, body: Data(#"{"status":1,"data":{"list":[{"global_collection_id":"collection_3_606105881_4_0"}]}}"#.utf8))
            }
            if url.path.contains("special/info_v2") {
                #expect(url.query!.contains("global_specialid=collection_3_606105881_4_0"))
                #expect(url.query!.contains("signature="))
                return try ok("kugou-info.json")
            }
            if url.path.contains("get_other_list_file") { return try ok("kugou-songs.json") }
            return missing
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://www.kugou.com/songlist/gcid_3zbivkavz4z072/")
        #expect(playlist.service == .kugou)
        #expect(playlist.name == "周杰伦出道26周年｜播放属于我们的青春记忆")
        #expect(playlist.songs.map(\.title) == ["反方向的钟", "晴天", "发如雪"])
        #expect(playlist.songs[1].artists == ["周杰伦"])
        #expect(playlist.songs[1].duration == 269)
        #expect(playlist.songs[1].track == nil)
        #expect(playlist.cover?.absoluteString == "https://imge.kugou.com/soft/collection/400/20261105/20261105174305581202.jpg")
    }

    @Test func kugouSignature() {
        // md5(key + sorted parameters + body + key), as Kugou's apps sign.
        let params = "b=2&a=1"
        let signed = MusicPlaylistReader.kugouSignature(params)
        #expect(signed.count == 32)
        #expect(signed == MusicPlaylistReader.kugouSignature("a=1&b=2"))
        #expect(signed != MusicPlaylistReader.kugouSignature(params, web: true))
        #expect(MusicPlaylistReader.kugouID(inPage: #"{"encode_gic":"gcid_3zbivkavz4z072"}"#) == "gcid_3zbivkavz4z072")
        #expect(MusicPlaylistReader.kugouID(inPage: "x global_collection_id=collection_3_1_4_0& y") == "collection_3_1_4_0")
    }

    @Test func qishui() async throws {
        let transport = RoutedTransport { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if body.contains(#""cursor":"0""#) { return try ok("qishui-page.json") }
            // The next page says there is no more.
            return MusicHTTPResponse(status: 200, body: Data(#"{"playlist":{"title":"x"},"media_resources":[],"has_more":false}"#.utf8))
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://music.douyin.com/qishui/share/playlist?playlist_id=7351234567890123456")
        #expect(playlist.service == .qishui)
        #expect(playlist.name == "2026年抖音超好听热门歌曲推荐｜持续更新")
        #expect(playlist.songs.map(\.title) == ["传说A Legend (feat.成龙/金喜善)", "演员", "恋人"])
        #expect(playlist.total == 808)
        #expect(playlist.cover?.absoluteString
                == "https://p3-luna.douyinpic.com/img/tos-cn-i-b829550vbb/d858565af0724ff2bde818009f9c9d9b~tplv-b829550vbb-resize:600:600.jpg")
        #expect(transport.requests.count == 2)
    }

    @Test func shortLinkFollowsRedirect() async throws {
        let transport = RoutedTransport { request in
            let url = request.url!
            if url.host == "163cn.tv" {
                return MusicHTTPResponse(status: 200, body: Data("<html></html>".utf8), url: URL(string: "https://y.music.163.com/m/playlist?id=8725919816&userid=1"))
            }
            if url.path.contains("playlist/detail") {
                #expect(url.query!.contains("id=8725919816"))
                return try ok("netease-playlist.json")
            }
            return try ok("netease-songs.json")
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("分享歌单: http://163cn.tv/zoIxm3 (来自@网易云音乐)")
        #expect(playlist.songs.count == 5)
    }

    @Test func appleMusicPage() async throws {
        // The Worker has no playlist route yet: the page is read instead.
        let transport = RoutedTransport { request in
            request.url!.host == "music.apple.com" ? try ok("applemusic-page.html", url: request.url) : missing
        }
        let playlist = try await MusicPlaylistReader(transport: transport)
            .read("https://music.apple.com/cn/playlist/x/pl.f4d106fed2bd41149aaacabb233eb5eb")
        #expect(playlist.service == .appleMusic)
        #expect(!playlist.name.isEmpty)
        #expect(playlist.songs.count == 3)
        #expect(playlist.songs.allSatisfy { !$0.artists.isEmpty && $0.duration != nil })
        #expect(playlist.total == 100)
        #expect(playlist.cover?.absoluteString.contains("600x600") == true)
    }

    @Test func spotifyEmbed() async throws {
        let transport = RoutedTransport { _ in try ok("spotify-embed.html") }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        #expect(playlist.service == .spotify)
        #expect(!playlist.name.isEmpty)
        #expect(playlist.songs.count == 3)
        #expect(playlist.songs.allSatisfy { !$0.title.isEmpty && !$0.artists.isEmpty })
        // Fewer than a full page: the whole playlist.
        #expect(playlist.total == 3)
    }

    // #5799: a full embed page whose title-less tracks are dropped still reads as truncated,
    // so the "first 100 only" notice shows instead of a silent 97.
    @Test func spotifyEmbedFullPageWithTitlelessTracks() throws {
        let titled = (1...97).map { #"{"title":"Song \#($0)","subtitle":"Artist"}"# }
        let tracks = (titled + [#"{"subtitle":"Artist"}"#, #"{"title":"","subtitle":"Artist"}"#, #"{}"#]).joined(separator: ",")
        let page = #"<script id="__NEXT_DATA__">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Big","trackList":[\#(tracks)]}}}}}}</script>"#
        let playlist = try #require(MusicPlaylistReader.spotifyEmbed(page))
        #expect(playlist.songs.count == 97)
        #expect(playlist.total == nil)
    }

    @Test func youTubeMusic() async throws {
        let transport = RoutedTransport { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            return try ok(body.contains("continuation") ? "youtube-music-continuation.json" : "youtube-music-browse.json")
        }
        let playlist = try await MusicPlaylistReader(transport: transport).read("https://music.youtube.com/playlist?list=PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i")
        #expect(playlist.service == .youtube)
        #expect(!playlist.name.isEmpty)
        #expect(playlist.songs.count == 6)
        #expect(playlist.total == 150)
        #expect(playlist.songs.allSatisfy { !$0.title.isEmpty && !$0.artists.isEmpty })
        #expect(transport.requests.count == 2)
    }

    @Test func videoTitles() {
        typealias R = MusicPlaylistReader
        #expect(R.cleanVideoTitle("Taylor Swift - Anti-Hero (Official Music Video)", channel: "TaylorSwiftVEVO") == ("Anti-Hero", "Taylor Swift"))
        #expect(R.cleanVideoTitle("晴天 (Official MV)", channel: "周杰倫 Jay Chou") == ("晴天", nil))
        #expect(R.cleanVideoTitle("Blinding Lights (Lyrics)", channel: "x") == ("Blinding Lights", nil))
        #expect(R.cleanVideoTitle("Shape of You (Live)", channel: "x").title == "Shape of You (Live)")
        #expect(R.channelName("Adele - Topic") == "Adele")
        #expect(R.channelName("AdeleVEVO") == "Adele")
    }

    @Test func errors() async throws {
        let transport = RoutedTransport { _ in missing }
        await #expect(throws: MusicPlaylistImportError.notFound) {
            try await MusicPlaylistReader(transport: transport).read("https://music.migu.cn/v3/music/playlist/1")
        }
        await #expect(throws: MusicPlaylistImportError.unrecognized) {
            try await MusicPlaylistReader(transport: transport).read("https://example.com/my-list")
        }
        await #expect(throws: MusicPlaylistImportError.empty) {
            try await MusicPlaylistReader(transport: transport).read("   \n  ")
        }
        #expect(transport.requests.count == 1)
    }

    @Test func secondsParsing() {
        #expect(MusicPlaylistReader.seconds("3:52") == 232)
        #expect(MusicPlaylistReader.seconds("00:04:30") == 270)
        #expect(MusicPlaylistReader.seconds("1:02:03") == 3723)
        #expect(MusicPlaylistReader.seconds("abc") == nil)
    }
}

// MARK: - Text

@Suite struct MusicPlaylistTextTests {
    @Test func lines() {
        let songs = MusicPlaylistText.songs(from: """
        1. 晴天 - 周杰伦
        2. Anti-Hero - Taylor Swift  3:20
        Shape of You by Ed Sheeran

        《后来》刘若英
        七里香-周杰伦
        Yesterday
        https://example.com/not-a-song
        """)
        #expect(songs.map(\.title) == ["晴天", "Anti-Hero", "Shape of You", "后来", "七里香", "Yesterday"])
        #expect(songs.map(\.id) == [0, 1, 2, 3, 4, 5])
        #expect(songs[0].artists == ["周杰伦"])
        #expect(songs[0].unordered)
        #expect(songs[1].artists == ["Taylor Swift"])
        #expect(songs[1].duration == 200)
        #expect(songs[2].artists == ["Ed Sheeran"])
        #expect(!songs[2].unordered)
        #expect(songs[3].artists == ["刘若英"])
        #expect(songs[4].artists == ["周杰伦"])
        #expect(songs[5].artists.isEmpty)
    }

    @Test func latinHyphenStaysInTitle() {
        #expect(MusicPlaylistText.parse("Anti-Hero")?.title == "Anti-Hero")
        #expect(MusicPlaylistText.parse("Anti-Hero")?.artists == [])
        #expect(MusicPlaylistText.parse("Self-Control — Frank Ocean")?.title == "Self-Control")
    }

    @Test func columnsCopiedFromAnApp() {
        let songs = MusicPlaylistText.songs(from: "歌曲\t歌手\t专辑\t时长\n晴天\t周杰伦\t叶惠美\t04:29\n稻香\t周杰伦\t魔杰座\t03:43")
        #expect(songs.map(\.title) == ["晴天", "稻香"])
        #expect(songs[0].album == "叶惠美")
        #expect(songs[1].duration == 223)
    }

    @Test func oneLineOnAppleTV() {
        let songs = MusicPlaylistText.songs(from: "晴天 - 周杰伦; Yellow - Coldplay；后来 - 刘若英")
        #expect(songs.map(\.title) == ["晴天", "Yellow", "后来"])
    }

    @Test func artistSplitting() {
        #expect(MusicPlaylistText.split("Calvin Harris feat. Rihanna") == ["Calvin Harris", "Rihanna"])
        #expect(MusicPlaylistText.split("周杰伦、费玉清") == ["周杰伦", "费玉清"])
        #expect(MusicPlaylistText.split("Silk Sonic & Bruno Mars, Anderson .Paak") == ["Silk Sonic", "Bruno Mars", "Anderson .Paak"])
    }
}

// MARK: - Matching

@Suite struct MusicPlaylistMatchingTests {
    private func track(_ title: String, _ artists: [String], _ duration: Double?, id: String = UUID().uuidString, platform: MusicPlatform = .qq,
                       album: String? = nil) -> MusicTrack {
        MusicTrack(platform: platform, songID: id, title: title, artists: artists, album: album, duration: duration)
    }

    private func song(_ title: String, _ artists: [String], _ duration: Double? = nil, unordered: Bool = false) -> MusicImportSong {
        MusicImportSong(title: title, artists: artists, duration: duration, unordered: unordered)
    }

    @Test func exactMatch() {
        let wanted = track("晴天", ["周杰伦"], 269, id: "a")
        let match = MusicPlaylistMatching.judge(song("晴天", ["周杰伦"], 270),
                                                candidates: [track("晴天 (Live)", ["周杰伦"], 300), wanted, track("晴天", ["翻唱歌手"], 270)])
        #expect(match.state == .matched)
        #expect(match.track?.id == wanted.id)
        #expect(match.candidates.count == 2)
    }

    @Test func liveVersionWanted() {
        let live = track("晴天 (Live)", ["周杰伦"], 300, id: "live")
        let match = MusicPlaylistMatching.judge(song("晴天 (Live)", ["周杰伦"], 301), candidates: [track("晴天", ["周杰伦"], 269), live])
        #expect(match.track?.id == live.id)
        #expect(match.state == .matched)
    }

    @Test func onlyAnotherVersionIsUnsure() {
        // A remix wanted, only the original found: the title matches but the version doesn't.
        let match = MusicPlaylistMatching.judge(song("Levitating (Remix)", ["Dua Lipa"], 292), candidates: [track("Levitating", ["Dua Lipa"], 203)])
        #expect(match.state == .unsure)
    }

    @Test func featuringAndRemaster() {
        let found = track("Under Pressure", ["Queen", "David Bowie"], 248, id: "q")
        let match = MusicPlaylistMatching.judge(song("Under Pressure (feat. David Bowie) - Remastered 2011", ["Queen"], 248), candidates: [found])
        #expect(match.state == .matched)
        let cleaned = MusicPlaylistMatching.cleaned(title: "Lose Control (feat. Someone)", artists: ["Teddy Swims"])
        #expect(cleaned.title == "Lose Control")
        #expect(cleaned.artists == ["Teddy Swims", "Someone"])
        #expect(MusicPlaylistMatching.query(for: song("传说A Legend (feat.成龙/金喜善)", ["x"])).hasPrefix("传说A Legend"))
    }

    @Test func traditionalAndSimplified() {
        let found = track("后来", ["刘若英"], 341, platform: .netease)
        let match = MusicPlaylistMatching.judge(song("後來", ["劉若英"], 341), candidates: [found])
        #expect(match.state == .matched)
        #expect(MusicPlaylistMatching.fold("後來") == MusicPlaylistMatching.fold("后来"))
    }

    @Test func pinyinArtist() {
        let found = track("晴天", ["周杰伦"], 269)
        let match = MusicPlaylistMatching.judge(song("晴天", ["Zhou Jielun"], 269), candidates: [found])
        #expect(match.state == .matched)
    }

    @Test func lengthFarOffIsUnsure() {
        let match = MusicPlaylistMatching.judge(song("Yellow", ["Coldplay"], 269), candidates: [track("Yellow", ["Coldplay"], 420)])
        #expect(match.state == .unsure)
    }

    @Test func unorderedLineReadBothWays() {
        // "周杰伦 - 晴天" typed artist first.
        let found = track("晴天", ["周杰伦"], 269)
        let match = MusicPlaylistMatching.judge(song("周杰伦", ["晴天"], unordered: true), candidates: [found])
        #expect(match.state == .matched)
    }

    @Test func nothingAlike() {
        let match = MusicPlaylistMatching.judge(song("Some Unknown Song", ["Nobody"]), candidates: [track("Other", ["Someone"], 200)])
        #expect(match.state == .notFound)
        #expect(match.track == nil)
    }

    @Test func catalogSongsNeedNoSearch() async {
        let known = track("晴天", ["周杰伦"], 269, platform: .netease)
        let matcher = MusicPlaylistMatcher(catalogs: [], interval: .zero)
        let match = await matcher.match(MusicImportSong(known))
        #expect(match.state == .matched)
        #expect(match.track == known)
    }

    @Test func savedSize() throws {
        // Playlists live in the profile's settings: a 1,000-song import must stay well under a megabyte.
        let tracks = (0..<1000).map { index in
            MusicTrack(platform: .qq, songID: "00\(index)AbCdEfGhIj", title: "一首很长的歌名 Song Title \(index)", artists: ["歌手 Artist", "Another"],
                       album: "专辑 Album Name", duration: 245, artwork: URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000003RMaRI1iFoYd.jpg"))
        }
        let bytes = try JSONEncoder().encode(tracks).count
        #expect(bytes < 600_000, "\(bytes) bytes for 1,000 songs")
    }
}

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

}

// MARK: - Text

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

    @Test func onlyAnotherVersionIsUnsure() {
        // A remix wanted, only the original found: the title matches but the version doesn't.
        let match = MusicPlaylistMatching.judge(song("Levitating (Remix)", ["Dua Lipa"], 292), candidates: [track("Levitating", ["Dua Lipa"], 203)])
        #expect(match.state == .unsure)
    }

}

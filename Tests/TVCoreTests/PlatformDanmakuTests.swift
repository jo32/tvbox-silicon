import Foundation
import Testing
@testable import TVCore

private func varietyContext(_ episode: String, video: String = "后会友期") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/config")!, sourceKey: "drive", sourceName: "Drive", videoID: "v",
                           videoName: video, episodeID: episode, episodeName: episode, episodeFlag: "line")
}
private func zlib(_ text: String) -> Data { Data([0x78, 0x9c]) + (try! (Data(text.utf8) as NSData).compressed(using: .zlib) as Data) }

/// Answers by address, and counts what was asked.
private actor PlatformTransport {
    let answer: @Sendable (URL) throws -> Data
    var asked: [String] = []
    init(_ answer: @escaping @Sendable (URL) throws -> Data) { self.answer = answer }
    func send(_ request: URLRequest) throws -> Data {
        asked.append(request.url!.absoluteString)
        return try answer(request.url!)
    }
}

@Test func iqiyiPageAddressesGiveTheVideosNumber() {
    #expect(PlatformDanmaku.iqiyiID("pmh8cpkrtg") == "2616364184540600")
    #expect(PlatformDanmaku.iqiyiID("1toll2q7vzw") == "6692168857659600")
    #expect(PlatformDanmaku.iqiyiID("not a code") == nil)
}

@Test func iqiyisFeedIsReadToItsEndWithASecondsCommentsSpreadOverIt() async throws {
    let transport = PlatformTransport { url in
        guard url.path == "/bullet/06/00/2616364184540600_300_1.z" || url.path == "/bullet/06/00/2616364184540600_300_2.z" else { throw TVError.http(404) }
        let start = url.path.hasSuffix("_1.z") ? 4 : 304
        return zlib("""
        <?xml version="1.0" encoding="UTF-8"?><danmu><data><entry><int>4</int><list>
        <bulletInfo><contentId>1</contentId><content>一</content><showTime>\(start)</showTime><color>ff3e3e</color><position>0</position></bulletInfo>
        <bulletInfo><contentId>2</contentId><content>二 &amp; 三</content><showTime>\(start)</showTime><color>FFFFFF</color><position>100</position></bulletInfo>
        </list></entry></data></danmu>
        """)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://www.iqiyi.com/v_pmh8cpkrtg.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.time) == [4, 4.5, 304, 304.5])
    #expect(comments[0].color == 0xff3e3e && comments[0].mode == .scroll)
    #expect(comments[1].text == "二 & 三" && comments[1].mode == .top)
    #expect(await transport.asked.count == 4)
}

@Test func tencentsFeedKeepsEveryStretchThatAnswers() async throws {
    let transport = PlatformTransport { url in
        if url.path == "/barrage/base/r4103xuuvrs" {
            return Data(#"{"segment_index":{"30000":{"segment_name":"t/v1/30000/60000"},"0":{"segment_name":"t/v1/0/30000"},"60000":{"segment_name":"t/v1/60000/90000"},"9":{"segment_name":"../../evil?x"}}}"#.utf8)
        }
        if url.path.hasSuffix("/30000/60000") { throw URLError(.timedOut) }
        let time = url.path.hasSuffix("/0/30000") ? "1500" : "60000"
        return Data((#"{"barrage_list":[{"time_offset":""# + time + #"","content":"普通","content_style":""},{"time_offset":""# + time + #"","content":"彩色","content_style":"{\"color\":\"ffffff\",\"gradient_colors\":[\"FF1964\",\"FF1964\"],\"position\":2}"}]}"#).utf8)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://v.qq.com/x/cover/mzc002/r4103xuuvrs.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.time) == [1.5, 1.5, 60, 60])
    #expect(comments.contains { $0.text == "彩色" && $0.mode == .top && $0.color == 0xFF1964 })
    #expect(await transport.asked.allSatisfy { !$0.contains("evil") })
    // Out of reach altogether is a failure, for the comment servers to be asked.
    await #expect(throws: URLError.self) {
        try await PlatformDanmaku.stretches(upTo: 40) { _ in throw URLError(.timedOut) }
    }
}

@Test func mangosFeedIsFoundThroughItsControlFile() async throws {
    let transport = PlatformTransport { url in
        if url.host() == "galaxy.bz.mgtv.com" { return Data(#"{"data":{"cdn_list":"bullet.example,other.example","cdn_version":"bullet/tx/1"}}"#.utf8) }
        guard url.absoluteString == "https://bullet.example/bullet/tx/1/0.json" else { throw TVError.http(404) }
        return Data(#"{"data":{"items":[{"content":"来了","time":691},{"content":"顶","time":900,"v2_position":1,"v2_color":{"color_left":{"r":255,"g":0,"b":16}}}]}}"#.utf8)
    }
    let comments = try #require(try await PlatformDanmaku.comments(page: URL(string: "https://www.mgtv.com/b/914227/24920075.html")!, http: .init { try await transport.send($0) }))
    #expect(comments.map(\.text) == ["来了", "顶"])
    #expect(comments[1].mode == .top && comments[1].color == 0xff0010)
    #expect(try await PlatformDanmaku.comments(page: URL(string: "https://v.youku.com/v_show/id_X.html")!, http: .init { _ in Data() }) == nil)
}

/// #9937: iQIYI numbers a variety show's clips and cuts in one row, so 第11期（下） took the 11th of them.
@Test func varietyShowsAreMatchedByTheNumberInTheTitle() throws {
    func video(_ number: Int, _ title: String) -> [String: Any] {
        ["number": "\(number)", "title": title, "pageUrl": "https://www.mgtv.com/b/914227/\(1000 + number).html?cxid=x"]
    }
    let root: [String: Any] = ["data": ["templates": [["albumInfo": ["title": "后会友期", "qipuId": "1", "channel": "综艺,6", "videos": [
        video(1, "网络大电影：花海抉择提前看"), video(3, "第11期下：心结能全解吗？"), video(4, "第11期上：易立竞来了"), video(9, "第10期下：我和根子的农场"),
        video(11, "真心话：厉娜｜这段旅程的我")]]]]]]
    let file = "[5.1GB]2026.12.24_第11期（下）_4K.mp4【H【后!＠会!-友!＆其月】(1)】"
    let asked = DanmakuQuery(varietyContext(file)).context(varietyContext(file))
    let mapping = try #require(OfficialDanmakuCatalog.parseIQiyi(root, context: asked))
    #expect(mapping.track(for: asked)?.page?.absoluteString == "https://www.mgtv.com/b/914227/1003.html")
    // No part named, or a part or cut that isn't listed: none rather than another's comments.
    #expect(mapping.track(for: varietyContext("第11期")) == nil)
    #expect(mapping.track(for: varietyContext("第10期上")) == nil)
    #expect(mapping.track(for: varietyContext("第10期加更")) == nil)
    #expect(mapping.track(for: varietyContext("第10期"))?.title == "第10期下：我和根子的农场")
    // Mango's own list names the extra cuts' episodes.
    let listed = OfficialDanmakuCatalog.mangoTracks(["list": [
        ["video_id": "24922689", "src_clip_id": "914227", "t1": "44", "t2": "加更版：青稚摆摊式送礼大公开", "t3": "后会友期 加更版第10期：张萌称见到了马天宇的真心"],
        ["video_id": "24897228", "src_clip_id": "914227", "t1": "36", "t2": "第10期下：我和根子的农场", "t3": "后会友期 第10期（下）：许飞替厉娜完成愿望"]]])
    let mango = DanmakuMapping(provider: "iqiyi", title: "后会友期", year: nil, tracks: listed)
    #expect(mango.track(for: varietyContext("第10期加更"))?.page?.lastPathComponent == "24922689.html")
    #expect(mango.track(for: varietyContext("第10期(下)"))?.page?.lastPathComponent == "24897228.html")
}

@Test func tencentVarietyEpisodesHaveTheirNumberInTheTitle() {
    let titles = ["先导片：喜人全素颜红毯亮相！", "第1期上：初舞台排位赛！", "第1期下：新老喜人大混战！", "第1期加更：喜人聚会！"]
    let root: [String: Any] = ["data": ["module_list_datas": [["module_datas": [["item_data_lists": ["item_datas":
        titles.enumerated().map { ["item_params": ["vid": "v\($0)", "union_title": $1, "is_trailer": "0"]] }]]]]]]]
    let mapping = DanmakuMapping(provider: "tencent", title: "喜人奇妙夜 第3季", year: "2026", tracks: OfficialDanmakuCatalog.tencentTracks(root, cid: "cover"))
    #expect(mapping.tracks.count == 3)
    for (name, vid) in [("第1期下", "v2"), ("第1期(上)", "v1"), ("第1期加更", "v3")] {
        #expect(mapping.track(for: varietyContext(name, video: "喜人奇妙夜 第3季"))?.page?.lastPathComponent == vid + ".html")
    }
}

private let iqiyiShow: @Sendable (URL) throws -> Data? = { url in
    guard url.host() == "mesh.if.iqiyi.com" else { return nil }
    return try JSONSerialization.data(withJSONObject: ["data": ["templates": [
        ["albumInfo": ["title": "风吹半夏·核心剧情速看", "qipuId": "5", "channel": "原创,27", "videos": [["number": "1", "title": "1", "pageUrl": "https://www.iqiyi.com/v_clip.html"]]]],
        ["albumInfo": ["title": "风吹半夏 历史深度解读", "qipuId": "6", "channel": "知识,12", "videos": [["number": "1", "title": "1", "pageUrl": "https://www.iqiyi.com/v_read.html"]]]],
        ["albumInfo": ["title": "风吹半夏", "qipuId": "7", "channel": "电视剧,2", "year": ["value": "2022"], "videos": (1...3).map {
            ["number": "\($0)", "title": "风吹半夏第\($0)集", "pageUrl": "https://v.qq.com/x/cover/thin/thin\($0).html"] }]],
        ["albumInfo": ["title": "别的热门剧", "qipuId": "8", "channel": "电视剧,2", "videos": [["number": "1", "title": "1", "pageUrl": "https://www.iqiyi.com/v_abc.html"]]]]]]])
}
private let tencentShow: @Sendable (URL) throws -> Data? = { url in
    if url.path.contains("MbSearch") {
        return Data(#"{"data":{"normalList":{"itemList":[{"doc":{"id":"full"},"videoInfo":{"title":"<em>风吹半夏</em>","year":2022}},{"doc":{"id":"clip"},"videoInfo":{"title":"风吹半夏：精彩片段","year":0}}]}}}"#.utf8)
    }
    if url.path.contains("GetPageData") {
        return try JSONSerialization.data(withJSONObject: ["data": ["module_list_datas": [["module_datas": [["item_data_lists": ["item_datas":
            (1...3).map { ["item_params": ["vid": "full\($0)", "union_title": "风吹半夏 第\($0)集", "episode": "\($0)", "is_trailer": "0"]] }]]]]]]])
    }
    guard url.host() == "dm.video.qq.com" else { return nil }
    if url.path.contains("/base/") { return Data(#"{"segment_index":{"0":{"segment_name":"t/v1/0/30000"}}}"#.utf8) }
    let count = url.path.contains("/thin") ? 3 : 40
    return try JSONSerialization.data(withJSONObject: ["barrage_list": (0..<count).map { ["time_offset": "\($0 * 100)", "content": "弹幕\($0)", "content_style": ""] }])
}

@Test func theFullerOfTwoCatalogsWinsAndAPlatformPickIsFollowed() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = PlatformTransport { url in
        if let data = try iqiyiShow(url) ?? tencentShow(url) { return data }
        throw TVError.http(404)
    }
    let http = DanmakuHTTP { try await transport.send($0) }
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: http, titleMatchingMode: .smart,
                                   dandanCredentials: DandanplayCredentials(appId: "a", appSecret: "b"))
    let first = varietyContext("第1集", video: "风吹半夏")
    let result = try await resolver.resolve(first)
    #expect(result.comments.count == 40)
    #expect(result.source == DanmakuProvider.tencent.title)
    // No server is asked for what the platform itself answers.
    #expect(await transport.asked.allSatisfy { !$0.contains("dmku") && !$0.contains("danmu.zxz") && !$0.contains("dandanplay") })

    // Found by hand, with only the works of that name; the pick holds for the next episode, automatic matching off.
    let catalog = OfficialDanmakuCatalog(http: http, titleMatchingMode: .smart)
    let works = try await catalog.search(typed: "风吹半夏")
    // The copy of Tencent Video's show that iQIYI lists isn't shown twice, nor a channel of clips.
    #expect(works.map(\.anime.title) == ["风吹半夏", "风吹半夏 历史深度解读"])
    #expect(works.allSatisfy { OfficialDanmakuCatalog.isPlatformWork($0.anime) })
    let tencent = try #require(works.first { $0.anime.source == "tencent" })
    let episodes = try await catalog.episodes(of: tencent.anime)
    #expect(episodes.map(\.episodeNumber) == [1, 2, 3])
    #expect(DanmakuMapping.playing(tencent.anime, episodes: episodes, for: varietyContext("第2集", video: "风吹半夏")) == episodes[1])
    #expect(DanmakuMapping.playing(tencent.anime, episodes: episodes, for: varietyContext("第9集", video: "风吹半夏")) == nil)
    resolver.remember(.picked(tencent.anime, episodes: episodes, for: first), for: first, ticket: resolver.invalidateEpisodes(for: first), picked: true)
    let next = try await resolver.resolve(varietyContext("第2集", video: "风吹半夏"), savedOnly: true)
    #expect(next.comments.count == 40)
    #expect(await transport.asked.last?.contains("/full2/") == true)
}

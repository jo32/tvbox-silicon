import Foundation
import Testing
@testable import TVCore

private let automaticCredentials = DandanplayCredentials(appId: "test-app", appSecret: "test-secret")

private func automaticContext(episode: String = "第1集") -> PlaybackHistoryContext {
    var context = PlaybackHistoryContext(origin: URL(string: "https://example.com/config")!, sourceKey: "movies", sourceName: "Movies", videoID: "series", videoName: "测试剧",
        episodeID: episode, episodeName: episode, episodeFlag: "line")
    context.year = "2025"
    return context
}
private actor DanmakuTestTransport {
    var counts: [String: Int] = [:]
    var mode: String
    init(_ mode: String) { self.mode = mode }
    func setMode(_ mode: String) { self.mode = mode }
    func send(_ request: URLRequest) async throws -> Data {
        let host = request.url!.host()!, path = request.url!.path
        counts[host + path, default: 0] += 1
        if host == "mesh.if.iqiyi.com" {
            // "dated": the search finds the work only without the year its source put after the title (#11355).
            if mode == "dated", URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "key" })?.value != "测试剧" {
                return Data(#"{"data":{"templates":[]}}"#.utf8)
            }
            let root: [String: Any] = ["data": ["templates": [["albumInfo": ["title": "测试剧", "qipuId": "123", "year": ["value": "2025"], "videos": [
                ["number":"探班日", "title":"花絮", "pageUrl":"https://www.iqiyi.com/v_trailer.html"],
                ["number":"1", "title":"测试剧第1集", "pageUrl":"https://www.iqiyi.com/v_episode1.html"],
                ["number":"2", "title":"测试剧第2集", "pageUrl":"https://www.iqiyi.com/v_episode2.html"]
            ]]]]]]
            return try JSONSerialization.data(withJSONObject: root)
        }
        if host == "pbaccess.video.qq.com" { return Data(#"{"ret":0,"data":{"areaBoxList":[]}}"#.utf8) }
        if host == "backup.test" {
            if mode == "down" { throw URLError(.timedOut) }
            if mode != "backup", mode != "hang" { throw TVError.http(404) }
            return Data(##"{"code":200,"count":2,"danmuku":[[1,5,"#4994c4","有2条弹幕正在赶来，请遵守弹幕礼仪，祝您观影愉快~","1"],[3,1,"#ffffff","备用解析","1721178153"],[8,5,"#f00","顶部","1721178153"]]}"##.utf8)
        }
        if host == "dmku.test" {
            if mode == "hang" { try await Task.sleep(for: .seconds(20)) }
            if ["dandan", "limit", "limit-http", "down"].contains(mode) { throw TVError.http(503) }
            if mode == "backup" || mode == "none" { return Data(#"{"code":23,"danmuku":[]}"#.utf8) }
            return Data(##"{"code":23,"danmuku":[[1.5,"right","#fff","32px","真实协议测试"],[4,"top","#f00","32px","顶部"]]}"##.utf8)
        }
        if host == "api.dandanplay.net" || host.hasPrefix("limit") {
            if mode == "limit" { return Data(#"{"success":false,"errorCode":429,"errorMessage":"已达到接口调用配额上限"}"#.utf8) }
            if mode == "limit-http" { throw TVError.http(429) }
            if mode == "slow" { try await Task.sleep(for: .seconds(10)) }
            if mode != "dandan" { return Data(#"{"success":true,"animes":[]}"#.utf8) }
            if path.contains("search/anime") { return Data(#"{"animes":[{"animeId":123,"animeTitle":"测试剧"}]}"#.utf8) }
            if path.contains("bangumi") { return Data(#"{"bangumi":{"episodes":[{"episodeId":123001,"episodeTitle":"第1集"},{"episodeId":123002,"episodeTitle":"第2集"}]}}"#.utf8) }
            return Data(#"{"comments":[{"p":"2,1,16777215,user","m":"备用弹幕"}]}"#.utf8)
        }
        throw TVError.http(404)
    }
    func count(_ key: String) -> Int { counts[key] ?? 0 }
    func count(host: String) -> Int { counts.filter { $0.key.hasPrefix(host + "/") || $0.key == host }.values.reduce(0, +) }
    func total() -> Int { counts.values.reduce(0, +) }
}

@Test func multiSourceDanmakuUsesOfficialMetadataCachesPerSeriesAndReusesAddressesForNextEpisode() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("dmku")
    let http = DanmakuHTTP { try await transport.send($0) }
    let cache = MediaCache(root: root)
    let resolver = DanmakuResolver(cache: cache, http: http, dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
    let result = try await resolver.resolve(automaticContext())
    #expect(result.source == "dmku · iqiyi")
    #expect(result.comments.count == 2)
    #expect(result.comments.first?.color == 0xffffff)
    #expect(!result.cached)
    let requests = await transport.total()
    let cached = try await resolver.resolve(automaticContext())
    #expect(cached.cached)
    #expect(await transport.total() == requests)
    let next = try await resolver.resolve(automaticContext(episode: "第2集"))
    #expect(next.comments.count == 2)
    #expect(await transport.count("mesh.if.iqiyi.com/portal/lw/search/homePageV3") == 1)
    #expect(cache.summary().danmaku == 2)
    #expect(cache.summary().lookups == 1)
    cache.remove(scope: automaticContext().id)
    #expect(cache.summary().danmaku == 0)
    #expect(cache.summary().lookups == 1)
}

@Test func aDirectPageKeepsItsCommentsWhenTheEpisodeNameLooksLikeAResolution() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("dmku")
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: DanmakuHTTP { try await transport.send($0) },
        dmkuServer: URL(string: "https://dmku.test")!)
    var context = automaticContext(episode: "1080")
    context.officialPage = URL(string: "https://v.youku.com/v_show/id_abc.html")
    let result = try await resolver.resolve(context)
    #expect(result.page == context.officialPage)
    #expect(result.comments.count == 2)
    #expect(await transport.count(host: "pbaccess.video.qq.com") == 0)
    #expect(resolver.cachedResult(automaticContext(episode: "第1080集"))?.comments.count == 2)
}

@Test func dandanplayIsAskedOnlyWhenTheOtherProvidersFindNothing() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // The others have comments: Dandanplay, whose requests are few, is never asked, even when it would be slow.
    for mode in ["dmku", "slow"] {
        let transport = DanmakuTestTransport(mode)
        let resolver = DanmakuResolver(cache: MediaCache(root: root.appending(path: mode)), http: DanmakuHTTP { try await transport.send($0) },
            dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
        let start = Date()
        let result = try await resolver.resolve(automaticContext())
        #expect(result.source == "dmku · iqiyi")
        #expect(Date().timeIntervalSince(start) < 7)
        #expect(await transport.count(host: "api.dandanplay.net") == 0)
    }
    // They have none: Dandanplay is asked. The next episode of a title it matched asks it first, with one request.
    let transport = DanmakuTestTransport("dandan")
    let resolver = DanmakuResolver(cache: MediaCache(root: root.appending(path: "dandan")), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
    let first = try await resolver.resolve(automaticContext())
    #expect(first.source == "Dandanplay")
    #expect(await transport.count("mesh.if.iqiyi.com/portal/lw/search/homePageV3") == 1)
    #expect(await transport.count("api.dandanplay.net/api/v2/search/anime") == 1)
    let dmku = await transport.count(host: "dmku.test")
    let next = try await resolver.resolve(automaticContext(episode: "第2集"))
    #expect(next.source == "Dandanplay")
    #expect(await transport.count("api.dandanplay.net/api/v2/search/anime") == 1)
    #expect(await transport.count("api.dandanplay.net/api/v2/comment/123002") == 1)
    #expect(await transport.count(host: "dmku.test") == dmku)
}

@Test func dandanplaysLimitIsNamedAndAutomaticMatchingStopsAskingForAWhile() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // Its limit comes as HTTP 200 with errorCode 429, or as HTTP 429.
    for mode in ["limit", "limit-http"] {
        let transport = DanmakuTestTransport(mode)
        let http = DanmakuHTTP { try await transport.send($0) }
        let server = "https://\(mode).test"
        let resolver = DanmakuResolver(cache: MediaCache(root: root.appending(path: mode)), http: http,
            dandanServer: server, dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
        for episode in ["第1集", "第2集"] {
            let result = try await resolver.resolve(automaticContext(episode: episode))
            #expect(result.comments.isEmpty)
        }
        #expect(await transport.count(host: "\(mode).test") == 1)
        // Searching by hand still asks, and says why it got nothing.
        await #expect(throws: DandanplayLimitReached.self) {
            _ = try await CatalogDanmakuClient(address: server, transport: http, credentials: nil).search("测试剧")
        }
    }
}

@Test func aSlowServerDoesNotHoldUpTheNextOne() async throws {
    let slowThenFast: @Sendable (Int) async throws -> String = { index in
        if index == 0 { try await Task.sleep(for: .seconds(20)) }
        return index == 1 ? "" : "found \(index)"
    }
    // The next is asked after the wait, and the one after it as soon as that has nothing.
    let answers = try await DanmakuHedge.ask(3, every: .milliseconds(30), slowThenFast, accepts: { !$0.isEmpty })
    #expect(answers == ["", "found 2"])
    // One that may not be asked early waits for the ones before it to finish.
    let order = try await DanmakuHedge.ask(2, every: .milliseconds(10), early: { _ in false }, { index in
        if index == 0 { try await Task.sleep(for: .milliseconds(200)) }
        return "answer \(index)"
    }, accepts: { _ in true })
    #expect(order == ["answer 0"])
    let none = try await DanmakuHedge.ask(3, every: .seconds(5), { _ in "" }, accepts: { !$0.isEmpty })
    #expect(none == ["", "", ""])
    await #expect(throws: CancellationError.self) {
        try await DanmakuHedge.ask(2, every: .seconds(5), { _ -> String in throw CancellationError() }, accepts: { _ in true })
    }
}

@Test func officialMatchingRejectsRemakesWrongSeasonsTrailersAndCredentialURLs() throws {
    let context = automaticContext()
    let anime: [String: Any] = ["title":"测试剧", "qipuId":"1", "year":["value":"2024"], "videos":[]]
    #expect(OfficialDanmakuCatalog.parseIQiyi(["data":["templates":[["albumInfo":anime]]]], context: context) == nil)
    let mapping = DanmakuMapping(provider: "iqiyi", title: "测试剧第二季", year: "2025", tracks: [DanmakuTrack(number: 1, title: "第1集")])
    #expect(mapping.track(for: context) == nil)
    #expect(DanmakuMapping(provider: "iqiyi", title: "测试剧", year: "2025", tracks: [DanmakuTrack(number:1,title:"1"),DanmakuTrack(number:1,title:"preview")]).track(for: context) == nil)
    #expect(OfficialVideoPage.validated("https://user:secret@www.iqiyi.com/v_a.html") == nil)
    #expect(OfficialVideoPage.validated("https://www.iqiyi.com.evil.test/v_a.html") == nil)
    #expect(OfficialVideoPage.validated("https://cdn.example.com/video.m3u8?token=secret") == nil)
    #expect(OfficialVideoPage.validated("http://www.iqiyi.com/v_a.html?token=tracking")?.absoluteString == "https://www.iqiyi.com/v_a.html")
    // Ordinary Bilibili video pages carry the same danmaku as bangumi episode pages (#2574).
    #expect(OfficialVideoPage.validated("https://www.bilibili.com/video/BV1xx411c7mD")?.absoluteString == "https://www.bilibili.com/video/BV1xx411c7mD")
    #expect(OfficialVideoPage.validated("https://www.bilibili.com/video/BV1xx411c7mD/?spm_id_from=333.788")?.absoluteString == "https://www.bilibili.com/video/BV1xx411c7mD/")
    #expect(OfficialVideoPage.validated("https://www.bilibili.com/video/av123456") == nil)
    #expect(CatalogDanmakuMatcher.normalized("葬送的芙莉蓮") == CatalogDanmakuMatcher.normalized("葬送的芙莉莲"))
}

@Test func aCommentServerThatIsDownIsSkippedForAWhileAndTheViewerIsToldServicesAreUnavailable() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // dmku answers 503 and the backup times out. Dandanplay doesn't list the title, which is not why nothing came.
    let transport = DanmakuTestTransport("down")
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, backupServer: URL(string: "https://backup.test/")!, dandanCredentials: automaticCredentials)
    let first = try await resolver.resolve(automaticContext())
    #expect(first.comments.isEmpty)
    #expect(first.state == "unavailable")
    #expect(await transport.count(host: "dmku.test") == 1)
    #expect(await transport.count(host: "backup.test") == 1)
    // The next episode asks both servers again at once: the pause covers only the page that failed (#3473).
    // It doesn't search iQIYI again: the page list was kept.
    let next = try await resolver.resolve(automaticContext(episode: "第2集"))
    #expect(next.state == "unavailable")
    #expect(await transport.count(host: "dmku.test") == 2)
    #expect(await transport.count(host: "backup.test") == 2)
    #expect(await transport.count("mesh.if.iqiyi.com/portal/lw/search/homePageV3") == 1)
    // The same episode asked again skips them: they just failed for its page.
    resolver.forget(automaticContext(episode: "第2集"))
    let again = try await resolver.resolve(automaticContext(episode: "第2集"))
    #expect(again.state == "unavailable")
    #expect(await transport.count(host: "dmku.test") == 2)
    #expect(await transport.count(host: "backup.test") == 2)
    // A retry asks them again, and they are back.
    resolver.forgetUnreachableServers()
    await transport.setMode("dmku")
    resolver.forget(automaticContext(episode: "第2集"))
    let recovered = try await resolver.resolve(automaticContext(episode: "第2集"))
    #expect(recovered.state == "loaded")
    #expect(await transport.count(host: "dmku.test") == 3)
}

@Test func officialDanmakuSearchAsksAgainWithoutTheYearAfterTheTitle() async throws {
    // #11355: the source names the work "新聊斋2026", the catalogs list it without the year and their own search
    // finds nothing for the title as written, so automatic matching failed while picking by hand — whose search
    // field starts without the year — worked.
    let transport = DanmakuTestTransport("dated")
    let catalog = OfficialDanmakuCatalog(http: DanmakuHTTP { try await transport.send($0) })
    var context = automaticContext()
    context = PlaybackHistoryContext(origin: context.origin, sourceKey: context.sourceKey, sourceName: context.sourceName,
        videoID: context.videoID, videoName: "测试剧2025", poster: context.poster, episodeID: context.episodeID,
        episodeName: context.episodeName, episodeFlag: context.episodeFlag)
    context.year = "2025"
    let mapping = try await catalog.iqiyi(context)
    #expect(mapping?.title == "测试剧")
    #expect(mapping?.track(for: context)?.number == 1)
    #expect(await transport.count("mesh.if.iqiyi.com/portal/lw/search/homePageV3") == 2)
}

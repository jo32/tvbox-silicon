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

@Test func aTitleDandanplayDoesNotListIsSearchedThereOnceNotForEveryEpisode() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("none")
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
    for episode in ["第1集", "第2集", "第3集"] {
        let result = try await resolver.resolve(automaticContext(episode: episode))
        #expect(result.comments.isEmpty)
        #expect(result.state == "unmatched")
    }
    #expect(await transport.count(host: "api.dandanplay.net") == 1)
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

@Test func officialPagesFallBackToTheBackupParserWhenDmkuHasNoComments() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("backup")
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, backupServer: URL(string: "https://backup.test/")!, dandanCredentials: automaticCredentials)
    let result = try await resolver.resolve(automaticContext())
    #expect(result.source == "backup.test · iqiyi")
    #expect(result.comments.map(\.text) == ["备用解析", "顶部"])
    #expect(result.comments.last?.mode == .top)
    #expect(result.comments.last?.color == 0xff0000)
    #expect(await transport.count(host: "dmku.test") == 1)
}

/// #8908: dmku took 20 s to fail on every page, and the backup, which answers in a second, waited for it.
@Test func theBackupParserDoesNotWaitForAHangingDmku() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("hang")
    var resolver = DanmakuResolver(cache: MediaCache(root: root), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, backupServer: URL(string: "https://backup.test/")!, dandanCredentials: automaticCredentials)
    resolver.pageServerWait = .milliseconds(50)
    let began = ContinuousClock.now
    let result = try await resolver.resolve(automaticContext())
    #expect(result.source == "backup.test · iqiyi")
    #expect(ContinuousClock.now - began < .seconds(10))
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

@Test func dmkuParserRejectsErrorsAndTencentSkipsTrailersAndFindsExplicitNumbers() throws {
    #expect(throws: (any Error).self) { try CatalogDanmakuParser.parse(Data(#"{"code":0,"danmuku":[]}"#.utf8)) }
    let root: [String: Any] = ["data":["module_list_datas":[["module_datas":[["item_data_lists":["item_datas":[
        ["item_params":["vid":"real1","union_title":"第1集","is_trailer":"0"]],
        ["item_params":["vid":"trailer","union_title":"第1集","is_trailer":"1"]],
        ["item_params":["vid":"bonus","union_title":"花絮","is_trailer":"0"]]
    ]]]]]]]]
    let tracks = OfficialDanmakuCatalog.tencentTracks(root, cid: "cover1")
    #expect(tracks.count == 1)
    #expect(tracks.first?.page?.absoluteString == "https://v.qq.com/x/cover/cover1/real1.html")
}

@Test func serviceFailuresAreBrieflyCachedAndDeletionDuringLookupCannotRepopulateContent() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root)
    let http = DanmakuHTTP { _ in try await Task.sleep(for: .milliseconds(100)); throw TVError.http(503) }
    let resolver = DanmakuResolver(cache: cache, http: http, dandanServer: "https://offline.test", officialLookup: false)
    let initial = try await resolver.resolve(automaticContext())
    #expect(initial.state == "unavailable")
    #expect(initial.comments.isEmpty)
    let cached = try await resolver.resolve(automaticContext())
    #expect(cached.cached)
    cache.clear()
    let pending = Task { try await resolver.resolve(automaticContext()) }
    try await Task.sleep(for: .milliseconds(30))
    cache.remove(scope: automaticContext().id)
    _ = try await pending.value
    #expect(cache.summary().danmaku == 0)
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

@Test func onlyServerFailuresPauseACommentServer() {
    #expect(DanmakuResolver.serverFailed(TVError.http(522)))
    #expect(DanmakuResolver.serverFailed(URLError(.timedOut)))
    #expect(!DanmakuResolver.serverFailed(URLError(.cancelled)))
    #expect(!DanmakuResolver.serverFailed(TVError.http(404)))
    #expect(!DanmakuResolver.serverFailed(TVError.invalidConfiguration))
}

@Test func theOfficialServerStillMatchesForAPlatformItCannotAskAndKeepsAHandPick() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // Bilibili preferred with the official server: nothing can be asked for it, so it matches as Automatic instead
    // of caching "no match" for every episode.
    let transport = DanmakuTestTransport("dandan")
    let bilibili = DanmakuResolver(cache: MediaCache(root: root.appending(path: "bilibili")), http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, preferredSource: .bilibili,
        dandanCredentials: automaticCredentials)
    #expect(try await bilibili.resolve(automaticContext()).source == "Dandanplay")
    // Tencent preferred, and a Dandanplay show picked by hand: the next episode uses it rather than searching again.
    let cache = MediaCache(root: root.appending(path: "tencent"))
    let tencent = DanmakuResolver(cache: cache, http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, preferredSource: .tencent,
        dandanCredentials: automaticCredentials)
    let context = automaticContext()
    tencent.remember(DanmakuMapping(provider: "dandan", title: context.videoName, year: context.year, tracks: [
        DanmakuTrack(number: 1, title: "第1集", id: "123001"), DanmakuTrack(number: 2, title: "第2集", id: "123002")
    ]), for: context, ticket: cache.ticket())
    let searches = await transport.count("api.dandanplay.net/api/v2/search/anime")
    #expect(try await tencent.resolve(automaticContext(episode: "第2集")).source == "Dandanplay")
    #expect(await transport.count("api.dandanplay.net/api/v2/search/anime") == searches)
}

/// #953: a source that tags the edition ("小城良方（臻彩）") still finds the show on iQIYI, while a season or other
/// note in brackets stays part of the title.
@Test func officialMatchingLooksPastEditionNotesInTheTitle() throws {
    #expect(CatalogDanmakuMatcher.withoutReleaseNotes("小城良方（臻彩）") == "小城良方")
    #expect(CatalogDanmakuMatcher.withoutReleaseNotes("三体【4K 国语】(HDR)") == "三体")
    #expect(CatalogDanmakuMatcher.withoutReleaseNotes("琅琊榜 [1080P 中字]") == "琅琊榜")
    for kept in ["奔跑吧（第二季）", "测试剧(2023)", "（臻彩）", "名侦探柯南（剧场版）", "测试剧"] {
        #expect(CatalogDanmakuMatcher.withoutReleaseNotes(kept) == kept)
    }
    #expect(CatalogDanmakuMatcher.titleMetadata("测试剧(2023)（蓝光）").title == "测试剧")
    #expect(CatalogDanmakuMatcher.titleMetadata("测试剧(2023)（蓝光）").year == "2023")

    var context = automaticContext()
    context = PlaybackHistoryContext(origin: context.origin, sourceKey: context.sourceKey, sourceName: context.sourceName, videoID: context.videoID,
        videoName: "测试剧（臻彩）", episodeID: "第1集", episodeName: "第1集", episodeFlag: "line")
    let album: [String: Any] = ["title": "测试剧", "qipuId": "1", "year": ["value": "2025"],
        "videos": [["number": "1", "title": "第1集", "pageUrl": "https://www.iqiyi.com/v_a.html"]]]
    let mapping = try #require(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": album]]]], context: context))
    #expect(mapping.track(for: context)?.page?.absoluteString == "https://www.iqiyi.com/v_a.html")
}

@Test func automaticMatchingOffFollowsAShowPickedByHandOnTheOfficialServer() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let transport = DanmakuTestTransport("dandan"), cache = MediaCache(root: root)
    let resolver = DanmakuResolver(cache: cache, http: DanmakuHTTP { try await transport.send($0) },
        dandanServer: "https://api.dandanplay.net", dmkuServer: URL(string: "https://dmku.test")!, dandanCredentials: automaticCredentials)
    let context = automaticContext()
    resolver.remember(DanmakuMapping(provider: "dandan", title: context.videoName, year: context.year, tracks: [
        DanmakuTrack(number: 1, title: "第1集", id: "123001"), DanmakuTrack(number: 2, title: "第2集", id: "123002")
    ]), for: context, ticket: cache.ticket(), picked: true)
    #expect(resolver.hasPick(for: automaticContext(episode: "第2集")))
    #expect(try await resolver.resolve(automaticContext(episode: "第2集"), savedOnly: true).source == "Dandanplay")
    #expect(await transport.count("api.dandanplay.net/api/v2/search/anime") == 0)
    #expect(await transport.count("dmku.test") == 0)
}

/// #3839, #3841: danmu.zxz.ee marks scrolling comments mode 0 now (it was 1); read as an unknown mode, every comment
/// was dropped and only its count banner was left, which isn't a comment either.
@Test func backupServerScrollingCommentsInModeZeroAreKept() throws {
    let data = Data(##"{"code":200,"count":3,"danmuku":[[1,5,"#4994c4","有3条弹幕正在赶来，请遵守弹幕礼仪，祝您观影愉快~","1"],[1003,0,"#ff0000","滚动","1764751380"],[1009,0,"#9900ff","也是滚动","1764751380"],[1012,5,"#ffffff","顶部","1764751380"]]}"##.utf8)
    let comments = try CatalogDanmakuParser.parse(data)
    #expect(comments.map(\.text) == ["滚动", "也是滚动", "顶部"])
    #expect(comments.map(\.mode) == [.scroll, .scroll, .top])
    #expect(comments[0].color == 0xff0000)
}

private actor DanmakuRequestLog {
    var requests: [URLRequest] = []
    func add(_ request: URLRequest) { requests.append(request) }
}

/// #3839, #3841: Tencent Video's search answers `{"ret":20607}` to a POST without the page's Origin, so no Tencent
/// show was found for automatic danmaku.
@Test func tencentSearchSendsThePageOrigin() async throws {
    let log = DanmakuRequestLog()
    let catalog = OfficialDanmakuCatalog(http: DanmakuHTTP { request in
        await log.add(request)
        return Data(#"{"ret":0,"data":{"areaBoxList":[]}}"#.utf8)
    })
    #expect(try await catalog.tencent(automaticContext()) == nil)
    let search = try #require(await log.requests.first)
    #expect(search.httpMethod == "POST")
    #expect(search.value(forHTTPHeaderField: "Origin") == "https://v.qq.com")
    #expect(search.value(forHTTPHeaderField: "Referer") == "https://v.qq.com/")
}

/// #3839, #3841: iQIYI lists short clips titled exactly like the show ("狂飙", 片花); they have no episodes and no longer
/// make the show ambiguous. Two series with episodes (a remake) still are.
@Test func iqiyiShortClipWithTheShowsTitleDoesNotHideTheShow() throws {
    let context = automaticContext(episode: "第2集")
    let series: [String: Any] = ["title": "测试剧", "qipuId": "1", "channel": "电视剧,2", "year": ["value": "2025"], "videos": [
        ["number": "1", "title": "第1集", "pageUrl": "https://www.iqiyi.com/v_a.html"],
        ["number": "2", "title": "第2集", "pageUrl": "https://www.iqiyi.com/v_b.html"]]]
    let clip: [String: Any] = ["title": "测试剧", "qipuId": "2", "channel": "片花,10", "superscript": "2025",
        "pageUrl": "https://www.iqiyi.com/v_c.html?playertype=immersiveShort"]
    let root: [String: Any] = ["data": ["templates": [["albumInfo": series], ["albumInfo": clip]]]]
    let mapping = try #require(OfficialDanmakuCatalog.parseIQiyi(root, context: context))
    #expect(mapping.track(for: context)?.page?.absoluteString == "https://www.iqiyi.com/v_b.html")
    var remake = series; remake["qipuId"] = "3"
    #expect(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": series], ["albumInfo": remake]]]], context: context) == nil)
    // A show iQIYI lists from Tencent Video links each episode through its redirect page: the Tencent page is used.
    var elsewhere = series
    elsewhere["videos"] = [["number": "2", "title": "第2集",
        "pageUrl": "https://www.iqiyi.com/common/redirect.html?url=https%3A%2F%2Fv.qq.com%2Fx%2Fcover%2Fmzc002003rpvd4j%2Fz0046hupybb.html%3Fptag%3Diqiyi"]]
    let redirected = try #require(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": elsewhere]]]], context: context))
    #expect(redirected.track(for: context)?.page?.absoluteString == "https://v.qq.com/x/cover/mzc002003rpvd4j/z0046hupybb.html")
}

@Test func officialDanmakuCatalogsUseTheConservativeTitleFallback() async throws {
    let base = automaticContext()
    var context = PlaybackHistoryContext(origin: base.origin, sourceKey: base.sourceKey, sourceName: base.sourceName,
        videoID: base.videoID, videoName: "葬送的芙莉连", episodeID: "第1集", episodeName: "第1集", episodeFlag: "line")
    context.year = "2023"
    let album: [String: Any] = ["title": "葬送的芙莉莲", "qipuId": "iqiyi-1", "year": ["value": "2023"],
        "videos": [["number": "1", "title": "第1集", "pageUrl": "https://www.iqiyi.com/v_a.html"]]]
    let iqiyi = try #require(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": album]]]], context: context))
    #expect(iqiyi.title == "葬送的芙莉莲")
    var emptyDuplicate = album
    emptyDuplicate["videos"] = [] as [Any]
    let repeatedAlbum = try #require(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": emptyDuplicate], ["albumInfo": album]]]], context: context))
    #expect(repeatedAlbum.title == "葬送的芙莉莲")
    var closeAlbum = album
    closeAlbum["title"] = "葬送的芙莉链"
    closeAlbum["qipuId"] = "iqiyi-2"
    #expect(OfficialDanmakuCatalog.parseIQiyi(["data": ["templates": [["albumInfo": album], ["albumInfo": closeAlbum]]]], context: context) == nil)

    let search = Data(#"{"ret":0,"data":{"areaBoxList":[{"itemList":[{"videoInfo":{"title":"葬送的芙莉莲","year":2023},"doc":{"id":"cover1"}}]}]}}"#.utf8)
    let tencent = OfficialDanmakuCatalog(http: DanmakuHTTP { request in
        request.url?.path.contains("MultiTerminalSearch") == true ? search : Data(#"{"ret":0,"data":{}}"#.utf8)
    })
    #expect(try await tencent.tencent(context)?.title == "葬送的芙莉莲")
}

/// #9590: a source may name a work with its year ("新聊斋2026") where iQIYI and Tencent Video list it without. The
/// custom catalog, dandan and a typed search already ask again without the year; the official catalogs now do too,
/// and only then — a title with no trailing year is searched once.
@Test func officialCatalogsSearchAgainWithoutATrailingYear() async throws {
    let base = automaticContext()
    let context = PlaybackHistoryContext(origin: base.origin, sourceKey: base.sourceKey, sourceName: base.sourceName,
        videoID: base.videoID, videoName: "新聊斋2026", episodeID: "第1集", episodeName: "第1集", episodeFlag: "line")

    let iqiyiLog = DanmakuRequestLog()
    let iqiyi = OfficialDanmakuCatalog(http: DanmakuHTTP { request in
        await iqiyiLog.add(request)
        let key = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "key" }?.value ?? ""
        guard !key.contains("2026") else { return Data(#"{"data":{"templates":[]}}"#.utf8) }
        let root: [String: Any] = ["data": ["templates": [["albumInfo": ["title": "新聊斋", "qipuId": "9", "year": ["value": "2026"],
            "videos": [["number": "1", "title": "第1集", "pageUrl": "https://www.iqiyi.com/v_a.html"]]]]]]]
        return try JSONSerialization.data(withJSONObject: root)
    })
    #expect(try await iqiyi.iqiyi(context)?.title == "新聊斋")
    let iqiyiKeys = await iqiyiLog.requests.map {
        URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "key" }?.value
    }
    #expect(iqiyiKeys == ["新聊斋2026", "新聊斋"])

    let tencentLog = DanmakuRequestLog()
    let tencent = OfficialDanmakuCatalog(http: DanmakuHTTP { request in
        await tencentLog.add(request)
        guard request.url?.path.contains("MultiTerminalSearch") == true else { return Data(#"{"ret":0,"data":{}}"#.utf8) }
        let query = ((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any])?["query"] as? String ?? ""
        guard !query.contains("2026") else { return Data(#"{"ret":0,"data":{"areaBoxList":[]}}"#.utf8) }
        return Data(#"{"ret":0,"data":{"areaBoxList":[{"itemList":[{"videoInfo":{"title":"新聊斋","year":2026},"doc":{"id":"cover2026"}}]}]}}"#.utf8)
    })
    #expect(try await tencent.tencent(context)?.title == "新聊斋")
    #expect(await tencentLog.requests.filter { $0.url?.path.contains("MultiTerminalSearch") == true }.count == 2)

    let plainLog = DanmakuRequestLog()
    let plain = OfficialDanmakuCatalog(http: DanmakuHTTP { request in
        await plainLog.add(request)
        return Data(#"{"data":{"templates":[]}}"#.utf8)
    })
    #expect(try await plain.iqiyi(automaticContext()) == nil)
    #expect(await plainLog.requests.count == 1)
}

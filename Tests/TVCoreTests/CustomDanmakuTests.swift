import Foundation
import Testing
@testable import TVCore

private func customContext(_ episode: String = "第1集", year: String? = "2023") -> PlaybackHistoryContext {
    var context = PlaybackHistoryContext(origin: URL(string: "https://example.com/subscription?token=private")!,
        sourceKey: "source", sourceName: "Source", videoID: "series", videoName: "测试剧",
        episodeID: "https://example.com/video.m3u8?secret=playback", episodeName: episode, episodeFlag: "line")
    context.year = year
    context.officialPage = URL(string: "https://example.com/private-page")
    context.posterHeaders = ["Authorization": "private-header"]
    return context
}

private actor CustomDanmakuTransport {
    var requests: [URLRequest] = []
    var stale = false
    var fail = false
    var replacementMissing = false
    var commentRequests = 0
    let source: String
    init(source: String = "tencent") { self.source = source }
    func send(_ request: URLRequest) throws -> Data {
        requests.append(request)
        let url = request.url!, path = url.path
        #expect(url.host == "example.com")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Referer") == nil)
        #expect(request.value(forHTTPHeaderField: "X-AppId") == nil)
        #expect(!url.absoluteString.contains("private-header"))
        #expect(!url.absoluteString.contains("subscription"))
        #expect(!url.absoluteString.contains("m3u8"))
        if fail { throw TVError.http(503) }
        if path.hasSuffix("search/anime") {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query == [URLQueryItem(name: "keyword", value: "测试剧")])
            #expect(request.timeoutInterval >= 45)
            return Data(#"{"animes":[{"animeId":101,"bangumiId":"native_qq-A1","animeTitle":"测试剧(2023)【电视剧】from tencent","source":"tencent","type":"tvseries","typeDescription":"电视剧","startDate":"2023-01-01T00:00:00Z"},{"animeId":102,"bangumiId":"iq-A2","animeTitle":"测试剧(2023)【电视剧】from iqiyi","source":"iqiyi","startDate":"2023-01-01T00:00:00Z"},{"animeId":103,"animeTitle":"测试剧(2022)【电视剧】from tencent","source":"tencent","startDate":"2022-01-01T00:00:00Z"},{"animeId":104,"animeTitle":"测试剧 第二季(2023)【电视剧】from tencent","source":"tencent","startDate":"2023-01-01T00:00:00Z"}]}"#.utf8)
        }
        if path.hasSuffix("bangumi/101") || path.hasSuffix("bangumi/102") {
            let prefix = path.hasSuffix("101") ? "qq" : "iqiyi"
            let first = stale ? "new-1" : "old-1", second = stale ? "new-2" : "old-2"
            return try JSONSerialization.data(withJSONObject: ["bangumi": ["episodes": [
                ["episodeId": first, "episodeTitle": "【\(prefix)】 测试剧 第1集 正式播出", "episodeNumber": "1", "url": "https://example.com/platform/1"],
                ["episodeId": second, "episodeTitle": "【\(prefix)】 测试剧 第2集 正式播出", "episodeNumber": "2"],
                ["episodeId": "bonus", "episodeTitle": "【\(prefix)】 测试剧 彩蛋9", "episodeNumber": "39"],
                ["episodeId": "trailer", "episodeTitle": "【\(prefix)】 测试剧 首轮阵容官宣！概念海报发布", "episodeNumber": "3"]
            ]]])
        }
        if path.contains("/comment/") {
            commentRequests += 1
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            #expect(query.contains(.init(name: "format", value: "json")))
            if stale && path.contains("old-") || replacementMissing { throw TVError.http(404) }
            return Data(#"{"count":1,"comments":[{"p":"1.00,1,16718180,[qq]","m":"自定义弹幕","t":1}]}"#.utf8)
        }
        throw TVError.http(404)
    }
    func paths() -> [String] { requests.compactMap { $0.url?.path } }
    func count(_ suffix: String) -> Int { requests.filter { $0.url!.path.hasSuffix(suffix) }.count }
    func total() -> Int { requests.count }
}

@Test func customDanmakuClientRetainsNativeIdentifiersMetadataPrefixAndJSONFormat() async throws {
    let transport = CustomDanmakuTransport()
    let client = try CatalogDanmakuClient(address: "https://EXAMPLE.com:443/token%2Fpart%2Bsecret/api/v2/", transport: .init { try await transport.send($0) })
    #expect(client.server.absoluteString == "https://example.com/token%2Fpart%2Bsecret")
    let anime = try #require(try await client.search("测试剧", source: .tencent).first)
    #expect(anime.id == "101")
    #expect(anime.bangumiID == "native_qq-A1")
    #expect(anime.title == "测试剧(2023)【电视剧】from tencent")
    #expect(anime.source == "tencent")
    #expect(anime.year == "2023")
    #expect(anime.type == "电视剧")
    #expect(anime.typeCode == "tvseries")
    let episode = try #require(try await client.episodes(anime).first)
    #expect(episode.episodeNumber == 1)
    #expect(episode.provider == .tencent)
    #expect(episode.url?.host() == "example.com")
    let comments = try await client.comments(episode)
    #expect(comments.first?.time == 1)
    #expect(comments.first?.color == 16718180)
    let paths = await transport.paths()
    #expect(paths.allSatisfy { $0.hasPrefix("/token/part+secret/api/v2/") })
}

@Test func customDanmakuMetadataMatchesExactWorkYearAndSeasonWithoutLosingPlatforms() {
    let rows = [
        CatalogDanmakuAnime(id: "1", title: "测试剧(2023)【电视剧】from tencent"),
        CatalogDanmakuAnime(id: "2", title: "测试剧(2023)【国产剧】from iqiyi"),
        CatalogDanmakuAnime(id: "3", title: "测试剧(2022)【电视剧】from tencent"),
        CatalogDanmakuAnime(id: "4", title: "测试剧 第四季(2023)【动漫】from tencent")
    ]
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧", year: "2023", source: .tencent, in: rows)?.id == "1")
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧", year: "2023", source: .iqiyi, in: rows)?.id == "2")
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧", source: .tencent, in: rows) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧 第二季", year: "2023", in: rows) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧", year: "2024", in: rows) == nil)
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧(2022)", year: "2023", in: rows) == nil)
    let duplicate = rows + [CatalogDanmakuAnime(id: "5", title: rows[0].title)]
    #expect(CatalogDanmakuMatcher.anime(title: "测试剧", year: "2023", source: .tencent, in: duplicate) == nil)
}

@Test func customDanmakuResolutionIsExclusiveAndUsesSelectedPlatformAndYear() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for provider in [DanmakuProvider.tencent, .iqiyi] {
        let transport = CustomDanmakuTransport()
        let resolver = DanmakuResolver(cache: MediaCache(root: root.appending(path: provider.rawValue)), http: .init { try await transport.send($0) },
            dandanServer: "https://example.com/token", preferredSource: provider)
        let result = try await resolver.resolve(customContext(), first: { _ in
            Issue.record("The source callback must not run with a custom service")
            return nil
        })
        #expect(result.state == "loaded")
        #expect(result.source == provider.title)
        #expect(result.comments.count == 1)
        #expect(await transport.count("bangumi/\(provider == .tencent ? 101 : 102)") == 1)
        #expect(await transport.total() == 3)
        let next = try await resolver.resolve(customContext("第2集"))
        #expect(next.state == "loaded")
        #expect(await transport.count("search/anime") == 1)
        #expect(await transport.total() == 4)
        #expect(try await resolver.resolve(customContext("第39集")).state == "unmatched")
    }
}

@Test func customDanmakuManualMappingRetainsTheChosenPlatformAndRefreshesItsCatalog() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let cache = MediaCache(root: root), transport = CustomDanmakuTransport()
    let resolver = DanmakuResolver(cache: cache, http: .init { try await transport.send($0) }, dandanServer: "https://example.com/manual")
    resolver.remember(DanmakuMapping(provider: "iqiyi", title: "测试剧", year: "2023", tracks: [
        DanmakuTrack(number: 1, title: "第1集", id: "previous", source: "iqiyi")
    ], animeID: "102", source: "iqiyi"), for: customContext(), ticket: cache.ticket())
    resolver.remember(DanmakuMapping(provider: "tencent", title: "测试剧", year: "2023", tracks: [
        DanmakuTrack(number: 1, title: "第1集", id: "expired", source: "tencent"),
        DanmakuTrack(number: 1, title: "第1集", id: "other-platform", source: "bilibili")
    ], animeID: "101", source: "tencent"), for: customContext(), ticket: cache.ticket())
    let result = try await resolver.resolve(customContext())
    // The manually chosen platform must be retained over automatic iQIYI.
    #expect(result.source == DanmakuProvider.tencent.title)
    #expect(await transport.count("search/anime") == 0)
    #expect(await transport.count("comment/expired") == 1)
}

@Test func customDanmakuRejectsServiceRefusalsAndKeepsHTTP404Identity() async throws {
    for payload in [#"{"success":false,"animes":[]}"#, #"{"success":false,"comments":[]}"#] {
        let client = try CatalogDanmakuClient(address: "https://example.com", transport: .init { _ in Data(payload.utf8) })
        await #expect(throws: (any Error).self) { try await client.search("测试剧") }
        await #expect(throws: (any Error).self) { try await client.comments(.init(id: "1", title: "1")) }
    }
    let client = try CatalogDanmakuClient(address: "https://example.com", transport: .init { _ in throw TVError.http(404) })
    do {
        _ = try await client.comments(.init(id: "1", title: "1"))
        Issue.record("Expected HTTP 404")
    } catch TVError.http(404) {} catch { Issue.record("HTTP 404 was lost: \(error)") }
}

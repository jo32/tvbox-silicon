import Foundation
import Testing
@testable import TVCore

private func flowContext(_ episode: String = "第17集", video: String = "长安二十四计") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/subscription")!, sourceKey: "drive", sourceName: "Drive",
                           videoID: "folder", videoName: video, episodeID: "file", episodeName: episode, episodeFlag: "line")
}

/// A Dandanplay-compatible server whose title search finds nothing and whose file-name match finds `matched`.
private actor MatchServer {
    var log: [String] = []
    var bodies: [[String: String]] = []
    let matched: String
    init(matched: String = "第17集") { self.matched = matched }
    func send(_ request: URLRequest) throws -> Data {
        let path = request.url!.path
        log.append((request.httpMethod ?? "GET") + " " + path)
        if path.hasSuffix("search/anime") { return Data(#"{"animes":[]}"#.utf8) }
        if path.hasSuffix("/match") {
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            bodies.append(body.mapValues { "\($0)" })
            return try JSONSerialization.data(withJSONObject: ["success": true, "isMatched": true, "matches": [
                ["episodeId": 917, "animeId": 9, "animeTitle": "长安二十四计", "episodeTitle": matched]]])
        }
        if path.contains("/comment/") { return Data(#"{"count":1,"comments":[{"p":"1.00,1,16777215,[qq]","m":"文件名匹配","t":1}]}"#.utf8) }
        throw TVError.http(404)
    }
    func requests() -> [String] { log }
    func sent() -> [[String: String]] { bodies }
}

@Test func danmakuMatchesADriveFileByItsNameWhenTheTitleFindsNothing() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-file-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = MatchServer()
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: .init { try await server.send($0) }, dandanServer: "https://example.com")
    let lookup = DanmakuResolver.Lookup(fileName: "The.Vendetta.of.An.2025.S01E17.2160p.mp4")
    let found = try await resolver.resolve(flowContext(), lookup: lookup)
    #expect(found.state == "loaded")
    #expect(found.comments.first?.text == "文件名匹配")
    #expect(await server.requests() == ["GET /api/v2/search/anime", "POST /api/v2/match", "GET /api/v2/comment/917"])
    let body = await server.sent().first ?? [:]
    // The name alone: no hash of the video is read or sent.
    #expect(body["fileName"] == "The.Vendetta.of.An.2025.S01E17.2160p.mp4")
    #expect(body["matchMode"] == "fileNameOnly")
    #expect(body["fileSize"] == "0")
}

@Test func danmakuRefusesAFileMatchForAnotherEpisode() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-file-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = MatchServer(matched: "第18集")
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: .init { try await server.send($0) }, dandanServer: "https://example.com")
    let found = try await resolver.resolve(flowContext(), lookup: .init(fileName: "长安二十四计.S01E17.mp4"))
    #expect(found.state == "unmatched" && found.comments.isEmpty)
    #expect(await server.requests() == ["GET /api/v2/search/anime", "POST /api/v2/match"])
}

@Test func danmakuMatchesOnlyTheFileNameUnderAFolderThatNamesNoWork() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-file-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = MatchServer()
    let resolver = DanmakuResolver(cache: MediaCache(root: root), http: .init { try await server.send($0) }, dandanServer: "https://example.com")
    let found = try await resolver.resolve(flowContext(video: "Season 1"), lookup: .init(fileName: "长安二十四计.S01E17.mp4", searchesTitle: false))
    #expect(found.state == "loaded")
    #expect(await server.requests() == ["POST /api/v2/match", "GET /api/v2/comment/917"])
}

@Test func danmakuAsksTheSourcesOwnCommentsBeforeAServerAddedByHand() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-first-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = MatchServer()
    let cache = MediaCache(root: root)
    let custom = DanmakuResolver(cache: cache, http: .init { try await server.send($0) }, dandanServer: "https://example.com")
    let chain = DanmakuChain([custom, DanmakuResolver(cache: cache, http: .init { try await server.send($0) })])
    let own: @Sendable (PlaybackHistoryContext) async -> AutomaticDanmakuResult? = { context in
        AutomaticDanmakuResult(comments: [CatalogDanmakuComment(time: 1, mode: 1, color: 0xffffff, text: "源自带")!],
                               track: context.episodeName, source: "Source", state: "loaded")
    }
    let found = try await chain.resolve(flowContext(), first: own)
    #expect(found.comments.first?.text == "源自带")
    #expect(await server.requests().isEmpty)
    // Kept: the next look at this episode asks no one.
    #expect(try await chain.resolve(flowContext(), first: { _ in nil }).comments.first?.text == "源自带")

    // A show picked by hand on a server is followed instead of the source's own comments.
    let picked = flowContext("第3集")
    custom.remember(DanmakuMapping(provider: "tencent", title: "长安二十四计", year: nil,
        tracks: [DanmakuTrack(number: 3, title: "第3集", id: "903", source: "tencent")], animeID: "9", source: "tencent"),
        for: picked, ticket: cache.ticket(), picked: true)
    let followed = try await chain.resolve(picked, first: own)
    #expect(followed.comments.first?.text == "文件名匹配")
    #expect(await server.requests() == ["GET /api/v2/comment/903"])
}

@Test func danmakuPickFollowsAReleaseGroupsNextFile() async throws {
    // #9654: the next file's number stood alone in brackets, wasn't read, and the show picked by hand wasn't followed.
    let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-follow-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let server = MatchServer()
    let cache = MediaCache(root: root)
    let resolver = DanmakuResolver(cache: cache, http: .init { try await server.send($0) }, dandanServer: "https://example.com")
    func asked(_ number: Int) -> PlaybackHistoryContext {
        let file = PlaybackHistoryContext(origin: URL(string: "https://example.com/drive")!, sourceKey: "s", sourceName: "S", videoID: "v", videoName: "谷雨",
            episodeID: "e\(number)", episodeName: "[Group][Rain Name S1][\(number)][1080P][BDRip][FLAC]", episodeFlag: "f")
        return DanmakuQuery(file).context(file)
    }
    resolver.remember(DanmakuMapping(provider: "tencent", title: "谷雨", year: nil,
        tracks: (17...18).map { (number: Int) in DanmakuTrack(number: number, title: "第\(number)集", id: "9\(number)", source: "tencent") }, animeID: "9", source: "tencent"),
        for: asked(17), ticket: cache.ticket(), picked: true)
    let next = try await DanmakuChain([resolver]).resolve(asked(18), savedOnly: true)
    #expect(next.state == "loaded")
    #expect(await server.requests() == ["GET /api/v2/comment/918"])
}

@Test func danmakuFileMatchesAgreeOnTheEpisodeNumber() {
    #expect(DanmakuResolver.agrees("第17集 长安", with: "第17集"))
    #expect(!DanmakuResolver.agrees("第18集", with: "第17集"))
    #expect(DanmakuResolver.agrees("长安二十四计", with: "第17集"))
    #expect(DanmakuResolver.agrees("第1话", with: "正片"))
}

@Test func danmakuFileMatchesAgreeOnTheSeason() {
    // The same work in another season is refused (#8084), however the season is written.
    #expect(!DanmakuResolver.seasonAgrees("现在就出发 第三季", with: "现在就出发 第四季"))
    #expect(!DanmakuResolver.seasonAgrees("现在就出发第3季", with: "现在就出发 第四季"))
    #expect(DanmakuResolver.seasonAgrees("现在就出发 第四季", with: "现在就出发 第四季"))
    // No explicit season on one side, or another work entirely: no contradiction to refuse on.
    #expect(DanmakuResolver.seasonAgrees("现在就出发", with: "现在就出发 第四季"))
    #expect(DanmakuResolver.seasonAgrees("现在就出发 第三季", with: "现在就出发"))
    #expect(DanmakuResolver.seasonAgrees("别的节目 第三季", with: "现在就出发 第四季"))
    #expect(DanmakuResolver.seasonAgrees("", with: "现在就出发 第四季"))
}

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

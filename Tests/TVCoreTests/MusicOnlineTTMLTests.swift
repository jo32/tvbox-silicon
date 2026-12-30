import Foundation
import Testing
@testable import TVCore

private let onlineFixture = """
<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">Silver </span><span begin="2s" end="3s">rain</span></p></div></body></tt>
"""

private func onlineJSON(_ value: [String: Any], status: Int = 200) throws -> MusicHTTPResponse {
    MusicHTTPResponse(status: status, body: try JSONSerialization.data(withJSONObject: value))
}

private func onlineAnswer(_ text: String = onlineFixture) throws -> MusicHTTPResponse {
    try onlineJSON(["status": 200, "data": ["lyrics": text]])
}

private func onlineTrack(_ id: String = "test-id", platform: MusicPlatform = .netease, album: String? = nil) -> MusicTrack {
    MusicTrack(platform: platform, songID: id, title: "Silver rain", artists: ["Test artist"], album: album)
}

private func onlineQuery(_ url: URL, _ name: String) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private actor OnlineTransport: MusicTransport {
    typealias Handler = @Sendable (URL, Int, Int) async throws -> MusicHTTPResponse
    let handler: Handler
    private(set) var urls: [URL] = []
    private(set) var requests: [URLRequest] = []
    init(_ handler: @escaping Handler) { self.handler = handler }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        urls.append(url)
        requests.append(request)
        return try await handler(url, limit, urls.count)
    }
}

private func onlineSource(_ transport: MusicTransport, mirror: String = "", cache: MusicOnlineTTMLCache = MusicOnlineTTMLCache()) -> MusicOnlineTTMLSource {
    MusicOnlineTTMLSource(settings: MusicOnlineTTMLSettings(enabled: true, mirrorTemplate: mirror), transport: transport, cache: cache)
}

@Test func onlineTTMLIsPreferredOverCatalogLyricsWhenEnabled() async throws {
    let transport = OnlineTransport { url, limit, _ in
        if url.host == "api.amll.dev", url.path == "/v1/lyrics/get" {
            #expect(onlineQuery(url, "ncmMusicId") == "test-id")
            #expect(limit <= 2 * 1_048_576 + 1)
            return try onlineAnswer()
        }
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog fallback"}}"#.utf8))
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(enabled: true), onlineCache: MusicOnlineTTMLCache())
    let lyrics = try #require(await loader.lyrics(for: onlineTrack(), playing: .netease))
    #expect(lyrics.lines.first?.words?.map(\.text) == ["Silver ", "rain"])
    #expect(lyrics.lines.first?.words?.map(\.time) == [1, 2])
    #expect(lyrics.lines.first?.words?.map(\.endTime) == [2, 3])
    #expect(lyrics.sourceName == "AMLL TTML DB")
    #expect(await transport.urls.count == 1)
}

@Test func onlineTTMLFailuresFallBackToCatalogLyrics() async throws {
    for status in [404, 429, 500] {
        let transport = OnlineTransport { url, _, _ in
            if url.host == "api.amll.dev" { return MusicHTTPResponse(status: status, body: Data()) }
            return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog fallback"}}"#.utf8))
        }
        let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(enabled: true), onlineCache: MusicOnlineTTMLCache())
        #expect(await loader.lyrics(for: onlineTrack(), playing: .netease)?.lines.first?.text == "Catalog fallback")
    }
}

@Test func onlineTTMLRejectsTruncatedAndOversizedResponses() async throws {
    for response in [
        MusicHTTPResponse(status: 200, body: try onlineAnswer().body, truncated: true),
        MusicHTTPResponse(status: 200, body: Data(repeating: 32, count: 2 * 1_048_576 + 1)),
        MusicHTTPResponse(status: 200, body: Data("not JSON".utf8)),
    ] {
        let transport = OnlineTransport { _, _, _ in response }
        #expect(await onlineSource(transport).lyrics(for: onlineTrack(), playing: .netease) == nil)
    }
}

@Test func onlineTTMLCancellationStopsAnOutstandingRequest() async {
    let started = AsyncStream<Void>.makeStream()
    let transport = OnlineTransport { _, _, _ in
        started.continuation.yield(())
        try await Task.sleep(for: .seconds(60))
        return try onlineAnswer()
    }
    let source = onlineSource(transport)
    let task = Task { await source.lyrics(for: onlineTrack(), playing: nil) }
    let watchdog = Task {
        try? await Task.sleep(for: .seconds(3))
        started.continuation.finish()
    }
    defer { watchdog.cancel() }
    var iterator = started.stream.makeAsyncIterator()
    let firstRequest = await iterator.next()
    #expect(firstRequest != nil)
    task.cancel()
    #expect(await task.value == nil)
    #expect(await transport.urls.count == 1)
    started.continuation.finish()
}

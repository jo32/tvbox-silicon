import Foundation
import Testing
@testable import TVCore

private let searchTTMLFixture = """
<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1s" end="3s"><span begin="1s" end="2s">Silver </span><span begin="2s" end="3s">rain</span></p></div></body></tt>
"""

private func ttmlSearchJSON(_ value: [String: Any], status: Int = 200) throws -> MusicHTTPResponse {
    MusicHTTPResponse(status: status, body: try JSONSerialization.data(withJSONObject: value))
}

private func ttmlSearchRecord(id: Any = Int64(7192686136682066), filename: String? = nil) -> [String: Any] {
    var record: [String: Any] = ["id": id, "musicNames": ["Silver rain", "Alternate title"],
                                "artistNames": ["First singer", "Second singer"], "albumNames": ["Glass"],
                                "ncmMusicIds": ["186016"], "qqMusicIds": ["97773"]]
    if let filename { record["filename"] = filename }
    return record
}

private actor TTMLSearchTransport: MusicTransport {
    typealias Handler = @Sendable (URLRequest, Int, Int) async throws -> MusicHTTPResponse
    let handler: Handler
    private(set) var requests: [URLRequest] = []
    init(_ handler: @escaping Handler) { self.handler = handler }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        requests.append(request)
        return try await handler(request, limit, requests.count)
    }
}

private func searchQuery(_ request: URLRequest, _ name: String) -> String? {
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == name }?.value
}

@Test func ttmlManualSearchUsesRealAPIAndPreservesNumericRecordID() async throws {
    let transport = TTMLSearchTransport { request, limit, _ in
        #expect(request.url?.host == "api.amll.dev" && request.url?.path == "/v1/lyrics/search")
        #expect(searchQuery(request, "musicName") == "Rain + Snow & Light")
        #expect(searchQuery(request, "page") == "1" && searchQuery(request, "pageSize") == "50")
        #expect(request.url?.absoluteString.contains("%2B") == true)
        #expect(request.timeoutInterval == 8 && limit == 2 * 1_048_576 + 1)
        return try ttmlSearchJSON(["status": 200, "data": ["items": [ttmlSearchRecord()]]])
    }
    // No automatic-online setting is required for a listener's explicit search.
    let service = MusicTTMLSearchService(transport: transport)
    #expect(await transport.requests.isEmpty)
    let result = try #require(try await service.search(query: "  Rain + Snow & Light\n").first)
    #expect(result.id == "7192686136682066")
    #expect(result.title == "Silver rain")
    #expect(result.artists == ["First singer", "Second singer"])
    #expect(result.album == "Glass" && result.sourceName == "AMLL TTML DB")
    #expect(await transport.requests.count == 1)
}

@Test func ttmlManualSearchDeduplicatesIDsAndSkipsUnusableTitles() async throws {
    let transport = TTMLSearchTransport { _, _, _ in
        var missingTitle = ttmlSearchRecord(id: "missing-title")
        missingTitle["musicNames"] = ["  "]
        var missingMetadata: [String: Any] = ["id": "minimal", "musicNames": ["Only a title"]]
        missingMetadata["filename"] = NSNull()
        return try ttmlSearchJSON(["status": 200, "data": ["items": [
            ttmlSearchRecord(), ttmlSearchRecord(id: "7192686136682066"), missingTitle, missingMetadata,
        ]]])
    }
    let results = try await MusicTTMLSearchService(transport: transport).search(query: "rain")
    #expect(results.map(\.id) == ["7192686136682066", "minimal"])
    #expect(results.last?.artists == [] && results.last?.album == nil)
}

@Test func ttmlManualSearchCapsAnUnboundedUpstreamPage() async throws {
    let transport = TTMLSearchTransport { _, _, _ in
        let items = (0..<70).map { ttmlSearchRecord(id: String($0)) }
        return try ttmlSearchJSON(["status": 200, "data": ["items": items]])
    }
    #expect(try await MusicTTMLSearchService(transport: transport).search(query: "rain").count == 50)
}

@Test func ttmlManualSearchSkipsBlankOrOversizedQueries() async throws {
    let transport = TTMLSearchTransport { _, _, _ in
        Issue.record("No request should be sent for this query")
        return MusicHTTPResponse(status: 500, body: Data())
    }
    let service = MusicTTMLSearchService(transport: transport)
    #expect(try await service.search(query: " \n ") == [])
    await #expect(throws: MusicProviderError.self) { try await service.search(query: String(repeating: "a", count: 513)) }
    #expect(await transport.requests.isEmpty)
}

@Test func ttmlManualSearchDistinguishesEmptyAnswersFromProviderFailures() async throws {
    for answer in [
        try ttmlSearchJSON(["status": 200, "data": ["items": []]]),
        try ttmlSearchJSON(["status": 404]),
        MusicHTTPResponse(status: 404, body: Data()),
    ] {
        let transport = TTMLSearchTransport { _, _, _ in answer }
        #expect(try await MusicTTMLSearchService(transport: transport).search(query: "rain").isEmpty)
    }
    for answer in [
        MusicHTTPResponse(status: 500, body: Data()),
        MusicHTTPResponse(status: 200, body: Data("not JSON".utf8)),
        MusicHTTPResponse(status: 200, body: Data(repeating: 32, count: 2 * 1_048_576 + 1)),
        MusicHTTPResponse(status: 200, body: try ttmlSearchJSON(["data": ["items": []]]).body, truncated: true),
        try ttmlSearchJSON(["status": 500, "data": ["items": []]]),
        try ttmlSearchJSON(["status": 200]),
    ] {
        let transport = TTMLSearchTransport { _, _, _ in answer }
        await #expect(throws: MusicProviderError.self) { try await MusicTTMLSearchService(transport: transport).search(query: "rain") }
    }
}

@Test func ttmlManualSearchKeepsRateLimitAndCancellationErrors() async throws {
    let limited = TTMLSearchTransport { _, _, _ in
        MusicHTTPResponse(status: 429, headers: ["retry-after": "60"], body: Data())
    }
    do {
        _ = try await MusicTTMLSearchService(transport: limited).search(query: "rain")
        Issue.record("Expected a rate limit error")
    } catch MusicProviderError.rateLimited(let until) { #expect(until != nil) }
    let idle = TTMLSearchTransport { _, _, _ in
        Issue.record("Cancelled search must not send a request")
        return MusicHTTPResponse(status: 500, body: Data())
    }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await MusicTTMLSearchService(transport: idle).search(query: "rain")
    }
    do { _ = try await task.value; Issue.record("Expected cancellation") }
    catch is CancellationError { }
    #expect(await idle.requests.isEmpty)
}

@Test func ttmlManualDownloadRequestsSelectedRecordAndKeepsOriginalTTML() async throws {
    let transport = TTMLSearchTransport { request, limit, _ in
        #expect(request.url?.host == "api.amll.dev" && request.url?.path == "/v1/lyrics/get")
        #expect(searchQuery(request, "id") == "record+with&symbols")
        #expect(limit == 2 * 1_048_576 + 1)
        return try ttmlSearchJSON(["status": 200, "data": ["lyrics": searchTTMLFixture]])
    }
    let candidate = MusicTTMLSearchResult(id: "record+with&symbols", title: "Silver rain", artists: [], album: nil)
    let text = try await MusicTTMLSearchService(transport: transport).download(candidate)
    #expect(text == searchTTMLFixture)
    #expect(MusicLyrics.parseTTML(text, platform: .ext)?.lines.first?.words?.map(\.time) == [1, 2])
    #expect(await transport.requests.count == 1)
}

@Test func ttmlManualDownloadFallsBackToTheExactRepositoryFile() async throws {
    for status in [404, 500] {
        let transport = TTMLSearchTransport { request, limit, index in
            if index == 1 {
                return try ttmlSearchJSON(["status": 200, "data": ["items": [ttmlSearchRecord(filename: "1730652389036-69615623-d1511ea9.ttml")]]])
            }
            if index == 2 {
                #expect(searchQuery(request, "id") == "7192686136682066" && request.timeoutInterval == 2)
                return MusicHTTPResponse(status: status, body: Data())
            }
            #expect(index == 3)
            #expect(request.url?.absoluteString == "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/raw-lyrics/1730652389036-69615623-d1511ea9.ttml")
            #expect(request.timeoutInterval == 4 && limit == 1_048_577)
            return MusicHTTPResponse(status: 200, body: Data(searchTTMLFixture.utf8))
        }
        let service = MusicTTMLSearchService(transport: transport)
        let result = try #require(try await service.search(query: "rain").first)
        #expect(try await service.download(result) == searchTTMLFixture)
        #expect(await transport.requests.count == 3)
    }
}

@Test func ttmlManualDownloadNeverTreatsAFilenameAsAnArbitraryURL() async throws {
    for filename in ["../secret.ttml", "https://untrusted.example/song.ttml", "folder/song.ttml", "%2e%2e.ttml", "bad.ttml?key=1", ".ttml"] {
        let transport = TTMLSearchTransport { request, _, index in
            #expect(request.url?.host == "api.amll.dev")
            if index == 1 {
                return try ttmlSearchJSON(["data": ["items": [ttmlSearchRecord(filename: filename)]]])
            }
            return MusicHTTPResponse(status: 500, body: Data())
        }
        let service = MusicTTMLSearchService(transport: transport)
        let candidate = try #require(try await service.search(query: "rain").first)
        await #expect(throws: MusicProviderError.self) { try await service.download(candidate) }
        #expect(await transport.requests.count == 2)
    }
}

@Test func ttmlManualDownloadRejectsInvalidOrLineOnlyLyrics() async throws {
    for text in ["<tt><body><p>Untimed</p></body></tt>", "<tt><body><p begin=\"1s\" end=\"2s\">Line only</p></body></tt>",
                 "<!DOCTYPE tt [<!ENTITY x 'word'>]><tt><body><p>&x;</p></body></tt>", "<tt><body>",
                 String(repeating: "a", count: 1_048_577)] {
        let transport = TTMLSearchTransport { _, _, _ in try ttmlSearchJSON(["status": 200, "data": ["lyrics": text]]) }
        let candidate = MusicTTMLSearchResult(id: "id", title: "title", artists: [])
        await #expect(throws: MusicProviderError.self) { try await MusicTTMLSearchService(transport: transport).download(candidate) }
    }
}

@Test func ttmlManualDownloadRejectsTruncatedAndOversizedResponses() async throws {
    for response in [
        MusicHTTPResponse(status: 200, body: try ttmlSearchJSON(["data": ["lyrics": searchTTMLFixture]]).body, truncated: true),
        MusicHTTPResponse(status: 200, body: Data(repeating: 32, count: 2 * 1_048_576 + 1)),
    ] {
        let transport = TTMLSearchTransport { _, _, _ in response }
        let candidate = MusicTTMLSearchResult(id: "id", title: "title", artists: [])
        await #expect(throws: MusicProviderError.self) { try await MusicTTMLSearchService(transport: transport).download(candidate) }
    }
}

@Test func ttmlManualCancellationStopsAnOutstandingDownload() async throws {
    let started = AsyncStream<Void>.makeStream()
    let transport = TTMLSearchTransport { _, _, _ in
        started.continuation.yield(())
        try await Task.sleep(for: .seconds(60))
        return try ttmlSearchJSON(["data": ["lyrics": searchTTMLFixture]])
    }
    let service = MusicTTMLSearchService(transport: transport)
    let task = Task { try await service.download(MusicTTMLSearchResult(id: "id", title: "title", artists: [])) }
    let watchdog = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        started.continuation.finish()
    }
    var iterator = started.stream.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    task.cancel()
    do { _ = try await task.value; Issue.record("Cancelled download must throw") }
    catch is CancellationError { }
    watchdog.cancel()
    started.continuation.finish()
    #expect(await transport.requests.count == 1)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ONLINE_TTML_SMOKE"] == "1"))
func ttmlManualLiveSearchAndDownload() async throws {
    let service = MusicTTMLSearchService()
    let results = try await service.search(query: "晴天")
    let result = try #require(results.first { $0.id == "7192686136682066" })
    #expect(result.artists.contains("周杰伦"))
    let text = try await service.download(result)
    let lyrics = try #require(MusicLyrics.parseTTML(text, platform: .ext))
    #expect(lyrics.synced && lyrics.lines.contains { !($0.words ?? []).isEmpty })
}

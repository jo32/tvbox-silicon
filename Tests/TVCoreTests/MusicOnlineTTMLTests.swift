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

private final class OnlineClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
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

@Test func onlineTTMLNetEaseUsesOriginalNumericCatalogIDWithoutAlbum() async throws {
    let song = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":186016,"name":"晴天","ar":[{"name":"周杰伦"}]}"#.utf8))
    let track = try #require(NeteaseMusicCatalog.track(song))
    #expect(track.ids[.netease] == "186016")
    #expect(track.album == nil)
    let transport = OnlineTransport { url, _, _ in
        #expect(url.host == "api.amll.dev")
        #expect(url.path == "/v1/lyrics/get")
        #expect(onlineQuery(url, "ncmMusicId") == "186016")
        #expect(onlineQuery(url, "qqMusicId") == nil)
        return try onlineAnswer()
    }
    let lyrics = try #require(await onlineSource(transport).lyrics(for: track, playing: .netease))
    #expect(lyrics.platform == .netease)
    #expect(lyrics.lines.first?.words?.map(\.text) == ["Silver ", "rain"])
    #expect(await transport.urls.count == 1)
}

@Test func onlineTTMLNetEaseIDStillWorksAfterQQIdentifiersMiss() async throws {
    var track = onlineTrack("0039MnYb0qxYhV", platform: .qq)
    track.qqSongID = "97773"
    track.ids[.netease] = "186016"
    let transport = OnlineTransport { url, _, request in
        if request == 2 {
            #expect(url.host == "raw.githubusercontent.com" && url.path.hasSuffix("/qq-lyrics/97773.ttml"))
            return MusicHTTPResponse(status: 404, body: Data())
        }
        #expect(url.host == "api.amll.dev")
        if request <= 3 {
            #expect(onlineQuery(url, "qqMusicId") == (request == 1 ? "97773" : "0039MnYb0qxYhV"))
            return MusicHTTPResponse(status: 404, body: Data())
        }
        #expect(onlineQuery(url, "ncmMusicId") == "186016")
        return try onlineAnswer()
    }
    let lyrics = try #require(await onlineSource(transport).lyrics(for: track, playing: .qq))
    #expect(lyrics.platform == .netease)
    #expect(lyrics.lines.first?.words?.count == 2)
    #expect(await transport.urls.count == 4)
}

@Test func onlineTTMLSettingsDefaultToOffAndRoundTripWithoutOtherPreferences() throws {
    let name = "OnlineTTMLSettingsTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(MusicOnlineTTMLSettings.load(defaults) == MusicOnlineTTMLSettings())
    #expect(!MusicOnlineTTMLSettings.load(defaults).enabled)
    defaults.set("keep", forKey: "unrelated")
    let settings = MusicOnlineTTMLSettings(enabled: true, mirrorTemplate: "https://lyrics.example/%p/%s.ttml")
    settings.save(defaults)
    #expect(MusicOnlineTTMLSettings.load(defaults) == settings)
    #expect(defaults.string(forKey: "unrelated") == "keep")
}

@Test func onlineTTMLAttributionDoesNotCountAsAnImportedPreference() throws {
    let name = "OnlineTTMLImportTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
    let songID = "netease:" + UUID().uuidString
    let otherSongID = "netease:" + UUID().uuidString
    let preferences = MusicLyricsPreferences(defaults: defaults, imports: MusicImportedLyricsStore(folder: folder))
    var lyrics = try #require(MusicLyrics.parseTTML(onlineFixture, platform: .netease))
    lyrics.sourceName = "AMLL TTML DB"
    #expect(!preferences.hasImportedLyrics(for: songID))
    #expect(preferences.setImportedLyrics(lyrics, for: songID))
    #expect(preferences.hasImportedLyrics(for: songID))
    #expect(!preferences.hasImportedLyrics(for: otherSongID))
    preferences.setChoice(nil, for: songID)
    #expect(!preferences.hasImportedLyrics(for: songID))
}

@Test func onlineTTMLMirrorValidationRejectsInvalidTemplates() {
    for valid in ["", "https://lyrics.example/%s.ttml", "https://lyrics.example/%p/%s.ttml"] {
        #expect(MusicOnlineTTMLSettings.isValidMirrorTemplate(valid))
    }
    for invalid in ["http://lyrics.example/%s.ttml", "file:///lyrics/%s.ttml", "https://lyrics.example/no-placeholder.ttml",
                    "https://user:password@lyrics.example/%s.ttml", "https://lyrics.example/%s.ttml#part", "not an address"] {
        #expect(!MusicOnlineTTMLSettings.isValidMirrorTemplate(invalid))
    }
}

@Test func onlineTTMLDisabledSkipsOnlineRequestsAndKeepsCatalogLyrics() async throws {
    let transport = OnlineTransport { url, _, _ in
        #expect(url.host == "music.163.com")
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog fallback"}}"#.utf8))
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(), onlineCache: MusicOnlineTTMLCache())
    #expect(await loader.onlineLyrics(for: onlineTrack(), playing: .netease) == nil)
    #expect(await transport.urls.isEmpty)
    let result = try #require(await loader.lyrics(for: onlineTrack(), playing: .netease))
    #expect(result.lines.first?.text == "Catalog fallback")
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

@Test func onlineTTMLRejectsInvalidUntimedOrLineOnlyDocuments() async throws {
    let documents = [
        "<tt><body><p>Not timed</p></body></tt>",
        "<tt><body><p begin=\"1s\" end=\"3s\">Only line timing</p></body></tt>",
        "<tt><body><p>broken",
        "<!DOCTYPE tt [<!ENTITY phrase 'Hello'>]><tt><body><p begin=\"1s\">&phrase;</p></body></tt>",
        String(repeating: "x", count: 1_048_577),
    ]
    for document in documents {
        let transport = OnlineTransport { _, _, _ in try onlineAnswer(document) }
        #expect(await onlineSource(transport).lyrics(for: onlineTrack(), playing: .netease) == nil)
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

@Test func onlineTTMLMirrorSubstitutesPlatformAndEscapesSongIDs() async throws {
    let songID = "name/with?reserved&characters+#"
    let transport = OnlineTransport { url, limit, _ in
        #expect(url.host == "lyrics.example")
        #expect(url.query == nil && url.fragment == nil)
        #expect(url.absoluteString.contains("/ncm-lyrics/"))
        #expect(!url.absoluteString.contains("name/with"))
        #expect(limit <= 1_048_577)
        return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
    }
    let result = await onlineSource(transport, mirror: "https://lyrics.example/%p/%s.ttml").lyrics(for: onlineTrack(songID), playing: .netease)
    #expect(result?.lines.first?.words?.count == 2)
    #expect(await transport.urls.count == 1)
}

@Test func onlineTTMLQQMirrorUsesItsOwnFolderAndDoesNotContactOfficialService() async {
    let transport = OnlineTransport { url, _, _ in
        #expect(url.host == "lyrics.example")
        #expect(url.path == "/qq-lyrics/qq-mid.ttml")
        return MusicHTTPResponse(status: 404, body: Data())
    }
    let result = await onlineSource(transport, mirror: "https://lyrics.example/%p/%s.ttml")
        .lyrics(for: onlineTrack("qq-mid", platform: .qq, album: "Glass"), playing: .qq)
    #expect(result == nil)
    #expect(await transport.urls.count == 1)
}

@Test func onlineTTMLInvalidMirrorNeverFallsThroughToOfficialService() async {
    let transport = OnlineTransport { _, _, _ in
        Issue.record("An invalid explicit mirror must not make a request")
        return MusicHTTPResponse(status: 404, body: Data())
    }
    #expect(await onlineSource(transport, mirror: "http://lyrics.example/%s.ttml").lyrics(for: onlineTrack(), playing: .netease) == nil)
    #expect(await transport.urls.isEmpty)
}

private func onlineSearchItem(id: Int64 = 7192686136682066, title: String = "Silver rain", artists: [String] = ["Test artist"], album: String = "Glass") -> [String: Any] {
    ["id": id, "musicNames": [title], "artistNames": artists, "albumNames": [album], "ncmMusicIds": [186016], "qqMusicIds": ["97773"]]
}

@Test func onlineTTMLQQPrefersKnownNumericIDAndKeepsMirrorMIDCompatibility() async throws {
    for mirror in ["", "https://lyrics.example/%p/%s.ttml"] {
        let transport = OnlineTransport { url, _, request in
            if mirror.isEmpty {
                #expect(url.host == "api.amll.dev" && url.path == "/v1/lyrics/get")
                #expect(onlineQuery(url, "qqMusicId") == "97773")
            } else {
                #expect(url.host == "lyrics.example")
                #expect(url.path == (request == 1 ? "/qq-lyrics/qq-mid.ttml" : "/qq-lyrics/97773.ttml"))
            }
            if mirror.isEmpty { return try onlineAnswer() }
            if request == 1 { return MusicHTTPResponse(status: 404, body: Data()) }
            return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
        }
        var track = onlineTrack("qq-mid", platform: .qq)
        track.qqSongID = "97773"
        let result = await onlineSource(transport, mirror: mirror).lyrics(for: track, playing: .qq)
        #expect(result?.lines.first?.words?.count == 2)
        #expect(await transport.urls.count == (mirror.isEmpty ? 1 : 2))
    }
}

@Test func onlineTTMLQQDoesNotRequestAnIdenticalNumericIDTwice() async {
    let transport = OnlineTransport { url, _, request in
        if request == 1 {
            #expect(url.host == "api.amll.dev" && onlineQuery(url, "qqMusicId") == "97773")
        } else {
            #expect(url.host == "raw.githubusercontent.com" && url.path.hasSuffix("/qq-lyrics/97773.ttml"))
        }
        return MusicHTTPResponse(status: 404, body: Data())
    }
    var track = onlineTrack("97773", platform: .qq)
    track.qqSongID = "97773"
    #expect(await onlineSource(transport).lyrics(for: track, playing: .qq) == nil)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLQQKeepsMIDFallbackWhenKnownNumericIDMisses() async throws {
    let transport = OnlineTransport { url, _, request in
        #expect(url.host != "u.y.qq.com")
        if request <= 2 { return MusicHTTPResponse(status: 404, body: Data()) }
        #expect(url.host == "api.amll.dev" && onlineQuery(url, "qqMusicId") == "qq-mid")
        return try onlineAnswer()
    }
    var track = onlineTrack("qq-mid", platform: .qq)
    track.qqSongID = "97773"
    #expect(await onlineSource(transport).lyrics(for: track, playing: .qq) != nil)
    #expect(await transport.urls.count == 3)
}

private func onlineQQDetails(mid: String = "qq-mid", id: Int = 97773, code: Int = 0, songCode: Int = 0) throws -> MusicHTTPResponse {
    try onlineJSON(["code": code, "songinfo": ["code": songCode, "data": ["track_info": ["mid": mid, "id": id]]]])
}

@Test func onlineTTMLOldQQSongWithoutAlbumResolvesExactMID() async throws {
    let transport = OnlineTransport { url, limit, request in
        if url.host == "u.y.qq.com" {
            #expect(request == 1 && url.path == "/cgi-bin/musicu.fcg" && limit <= 2 * 1_048_576 + 1)
            let encoded = try #require(onlineQuery(url, "data"))
            let json = try JSONDecoder().decode(JSONValue.self, from: Data(encoded.utf8))
            #expect(json[path: "songinfo", "module"]?.string == "music.pf_song_detail_svr")
            #expect(json[path: "songinfo", "method"]?.string == "get_song_detail_yqq")
            #expect(json[path: "songinfo", "param", "song_mid"]?.string == "qq-mid")
            return try onlineQQDetails()
        }
        #expect(url.host == "api.amll.dev" && url.path == "/v1/lyrics/get")
        #expect(request == 2 && onlineQuery(url, "qqMusicId") == "97773")
        return try onlineAnswer()
    }
    let result = await onlineSource(transport).lyrics(for: onlineTrack("qq-mid", platform: .qq), playing: .qq)
    #expect(result?.lines.first?.words?.count == 2)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLQQResolverRejectsUnrelatedOrUnusableDetailsAndDoesNotCacheFailures() async throws {
    let good = try onlineQQDetails()
    for response in [
        try onlineQQDetails(mid: "different-mid"), try onlineQQDetails(id: 0), try onlineQQDetails(id: -1),
        try onlineQQDetails(code: 1), try onlineQQDetails(songCode: 1),
        MusicHTTPResponse(status: 500, body: good.body),
        MusicHTTPResponse(status: 200, body: good.body, truncated: true),
        MusicHTTPResponse(status: 200, body: Data(repeating: 32, count: 2 * 1_048_576 + 1)),
        MusicHTTPResponse(status: 200, body: Data("not JSON".utf8)),
    ] {
        let transport = OnlineTransport { url, _, _ in
            if url.host == "u.y.qq.com" { return response }
            #expect(url.host == "api.amll.dev" && onlineQuery(url, "qqMusicId") == "qq-mid")
            return MusicHTTPResponse(status: 404, body: Data())
        }
        let source = onlineSource(transport), track = onlineTrack("qq-mid", platform: .qq)
        #expect(await source.lyrics(for: track, playing: .qq) == nil)
        #expect(await source.lyrics(for: track, playing: .qq) == nil)
        #expect(await transport.urls.count == 4)
    }
}

@Test func onlineTTMLCancellationStopsQQMIDResolution() async {
    let started = AsyncStream<Void>.makeStream()
    let transport = OnlineTransport { url, _, _ in
        if url.host == "u.y.qq.com" {
            started.continuation.yield(())
            try await Task.sleep(for: .seconds(60))
            return try onlineQQDetails()
        }
        #expect(url.host == "api.amll.dev" && onlineQuery(url, "qqMusicId") == "qq-mid")
        return MusicHTTPResponse(status: 404, body: Data())
    }
    let source = onlineSource(transport), track = onlineTrack("qq-mid", platform: .qq)
    let task = Task { await source.lyrics(for: track, playing: .qq) }
    let watchdog = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        started.continuation.finish()
    }
    var iterator = started.stream.makeAsyncIterator()
    let firstRequest = await iterator.next()
    #expect(firstRequest != nil)
    task.cancel()
    #expect(await task.value == nil)
    #expect(await transport.urls.count == 1)
    watchdog.cancel()
    started.continuation.finish()
}

@Test func onlineTTMLQQAddedNumericIDBypassesAnEarlierCachedMiss() async throws {
    let transport = OnlineTransport { url, _, request in
        if url.host == "u.y.qq.com" { return try onlineQQDetails() }
        if url.host == "raw.githubusercontent.com" { return MusicHTTPResponse(status: 404, body: Data()) }
        #expect(url.host == "api.amll.dev")
        if request > 4, onlineQuery(url, "qqMusicId") == "97773" { return try onlineAnswer() }
        return MusicHTTPResponse(status: 404, body: Data())
    }
    var track = onlineTrack("qq-mid", platform: .qq)
    let source = onlineSource(transport)
    #expect(await source.lyrics(for: track, playing: .qq) == nil)
    #expect(await source.lyrics(for: track, playing: .qq) == nil)
    #expect(await transport.urls.count == 4)
    track.qqSongID = "97773"
    #expect(await source.lyrics(for: track, playing: .qq) != nil)
    #expect(await transport.urls.count == 5)
}

@Test func onlineTTMLQQMidFallsBackToOneExactMetadataMatch() async throws {
    let transport = OnlineTransport { url, _, _ in
        if url.host == "u.y.qq.com" { return MusicHTTPResponse(status: 404, body: Data()) }
        if onlineQuery(url, "qqMusicId") != nil {
            #expect(onlineQuery(url, "qqMusicId") == "qq-mid")
            return MusicHTTPResponse(status: 404, body: Data())
        }
        if url.path == "/v1/lyrics/search" {
            #expect(onlineQuery(url, "musicName") == "Silver rain")
            #expect(onlineQuery(url, "pageSize") == "50")
            return try onlineJSON(["status": 200, "data": ["items": [onlineSearchItem()]]])
        }
        #expect(onlineQuery(url, "id") == "7192686136682066")
        return try onlineAnswer()
    }
    let result = await onlineSource(transport).lyrics(for: onlineTrack("qq-mid", platform: .qq, album: "Glass"), playing: .qq)
    #expect(result?.lines.first?.words?.count == 2)
    #expect(await transport.urls.count == 4)
}

@Test func onlineTTMLMetadataMatchingRejectsOtherRecordingsAndAmbiguity() async throws {
    // Each response is plausible by title alone, but none identifies this exact recording.
    for variant in 0..<5 {
        let transport = OnlineTransport { url, _, _ in
            #expect(url.path == "/v1/lyrics/search")
            let items: [[String: Any]]
            switch variant {
            case 0: items = [onlineSearchItem(title: "Silver rain (Live)")]
            case 1: items = [onlineSearchItem(artists: ["Someone else"])]
            case 2: items = [onlineSearchItem(album: "Other album")]
            case 3: items = [onlineSearchItem(), onlineSearchItem(id: 7192686136682067)]
            default: items = [onlineSearchItem(title: "Silver rain (Remix)")]
            }
            return try onlineJSON(["status": 200, "data": ["items": items]])
        }
        let track = onlineTrack("local", platform: .ext, album: "Glass")
        #expect(await onlineSource(transport).lyrics(for: track, playing: .ext) == nil)
        #expect(await transport.urls.count == 1)
    }
}

@Test func onlineTTMLMetadataSearchRequiresAlbumAndEveryKnownArtist() async throws {
    let transport = OnlineTransport { _, _, _ in
        try onlineJSON(["status": 200, "data": ["items": [onlineSearchItem()]]])
    }
    #expect(await onlineSource(transport).lyrics(for: onlineTrack("local", platform: .ext), playing: nil) == nil)
    #expect(await transport.urls.isEmpty)
    var duet = onlineTrack("local", platform: .ext, album: "Glass")
    duet.artists.append("Second singer")
    #expect(await onlineSource(transport).lyrics(for: duet, playing: nil) == nil)
    #expect(await transport.urls.count == 1)
}

@Test func onlineTTMLMetadataRejectsAnIncompleteSearchPage() async throws {
    for variant in 0..<3 {
        let transport = OnlineTransport { url, _, _ in
            #expect(url.path == "/v1/lyrics/search")
            var data: [String: Any] = ["items": [onlineSearchItem()]]
            switch variant {
            case 0: data["pagination"] = ["hasMore": true]
            case 1: data["pagination"] = ["total": 2]
            default:
                data["items"] = [onlineSearchItem()] + (1..<50).map {
                    onlineSearchItem(id: Int64($0), title: "Different song \($0)")
                }
            }
            return try onlineJSON(["status": 200, "data": data])
        }
        let track = onlineTrack("local", platform: .ext, album: "Glass")
        #expect(await onlineSource(transport).lyrics(for: track, playing: nil) == nil)
        #expect(await transport.urls.count == 1)
    }
}

@Test func onlineTTMLMetadataAcceptsACompleteFullPageWithOneMatch() async throws {
    let transport = OnlineTransport { url, _, _ in
        if url.path == "/v1/lyrics/search" {
            let items = [onlineSearchItem()] + (1..<50).map {
                onlineSearchItem(id: Int64($0), title: "Different song \($0)")
            }
            return try onlineJSON(["status": 200, "data": ["items": items, "pagination": ["hasMore": false, "total": 50]]])
        }
        #expect(onlineQuery(url, "id") == "7192686136682066")
        return try onlineAnswer()
    }
    let track = onlineTrack("local", platform: .ext, album: "Glass")
    #expect(await onlineSource(transport).lyrics(for: track, playing: nil)?.lines.first?.words?.count == 2)
    #expect(await transport.urls.count == 2)
}

private actor OnlineCallbackProbe {
    private(set) var baselineTexts: [String] = []
    private(set) var onlineFinished = false
    private(set) var catalogCancelled = false
    func baseline(_ lyrics: MusicLyrics) { baselineTexts.append(lyrics.lines.first?.text ?? "") }
    func finishOnline() { onlineFinished = true }
    func cancelCatalog() { catalogCancelled = true }
}

@Test func onlineTTMLCatalogCallbackArrivesWhileOnlineLyricsArePending() async throws {
    for onlineStatus in [200, 404] {
        let onlineStarted = AsyncStream<Void>.makeStream()
        let releaseOnline = AsyncStream<Void>.makeStream()
        let probe = OnlineCallbackProbe()
        let transport = OnlineTransport { url, _, _ in
            if url.host == "api.amll.dev" {
                onlineStarted.continuation.yield(())
                var release = releaseOnline.stream.makeAsyncIterator()
                _ = await release.next()
                await probe.finishOnline()
                if onlineStatus == 200 { return try onlineAnswer() }
                return MusicHTTPResponse(status: onlineStatus, body: Data())
            }
            // The catalog may finish only once the independent online request is pending.
            var started = onlineStarted.stream.makeAsyncIterator()
            _ = await started.next()
            return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog baseline"}}"#.utf8))
        }
        let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(enabled: true), onlineCache: MusicOnlineTTMLCache())
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            Issue.record("The catalog callback did not release the pending online request")
            onlineStarted.continuation.finish()
            releaseOnline.continuation.finish()
        }
        let result = await loader.lyrics(for: onlineTrack(), playing: .netease, onCatalogLyrics: { lyrics in
            #expect(await probe.onlineFinished == false)
            await probe.baseline(lyrics)
            releaseOnline.continuation.yield(())
        })
        watchdog.cancel()
        onlineStarted.continuation.finish()
        releaseOnline.continuation.finish()
        #expect(await probe.baselineTexts == ["Catalog baseline"])
        #expect(result?.lines.first?.text == (onlineStatus == 200 ? "Silver rain" : "Catalog baseline"))
        #expect(await transport.urls.count == 2)
    }
}

@Test func onlineTTMLWinningOnlineResultCancelsCatalogWithoutALateCallback() async throws {
    let catalogStarted = AsyncStream<Void>.makeStream()
    let probe = OnlineCallbackProbe()
    let transport = OnlineTransport { url, _, _ in
        if url.host == "api.amll.dev" {
            var started = catalogStarted.stream.makeAsyncIterator()
            _ = await started.next()
            return try onlineAnswer()
        }
        catalogStarted.continuation.yield(())
        do {
            try await Task.sleep(for: .seconds(60))
        } catch {
            await probe.cancelCatalog()
            throw error
        }
        return MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Too late"}}"#.utf8))
    }
    let loader = MusicLyricsLoader(transport: transport, onlineSettings: MusicOnlineTTMLSettings(enabled: true), onlineCache: MusicOnlineTTMLCache())
    let task = Task {
        await loader.lyrics(for: onlineTrack(), playing: .netease, onCatalogLyrics: { lyrics in await probe.baseline(lyrics) })
    }
    let watchdog = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        Issue.record("The winning online result did not cancel the pending catalog request")
        task.cancel()
        catalogStarted.continuation.finish()
    }
    let result = await task.value
    watchdog.cancel()
    catalogStarted.continuation.finish()
    #expect(result?.lines.first?.words?.count == 2)
    #expect(await probe.catalogCancelled)
    #expect(await probe.baselineTexts.isEmpty)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLSuccessfulCacheExpiresAfterSevenDays() async throws {
    let clock = OnlineClock(), transport = OnlineTransport { _, _, _ in try onlineAnswer() }
    let cache = MusicOnlineTTMLCache(now: { clock.now })
    let source = onlineSource(transport, cache: cache)
    #expect(await source.lyrics(for: onlineTrack(), playing: .netease) != nil)
    clock.advance(7 * 86_400 - 1)
    #expect(await source.lyrics(for: onlineTrack(), playing: .netease) != nil)
    #expect(await transport.urls.count == 1)
    clock.advance(2)
    #expect(await source.lyrics(for: onlineTrack(), playing: .netease) != nil)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLMissingCacheExpiresAfterAnHour() async {
    let clock = OnlineClock(), transport = OnlineTransport { _, _, _ in MusicHTTPResponse(status: 404, body: Data()) }
    let source = onlineSource(transport, cache: MusicOnlineTTMLCache(now: { clock.now }))
    #expect(await source.lyrics(for: onlineTrack(), playing: nil) == nil)
    clock.advance(3_599)
    #expect(await source.lyrics(for: onlineTrack(), playing: nil) == nil)
    #expect(await transport.urls.count == 1)
    clock.advance(2)
    #expect(await source.lyrics(for: onlineTrack(), playing: nil) == nil)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLCacheSeparatesMirrorsFromOfficialResults() async throws {
    let transport = OnlineTransport { url, _, _ in
        if url.host == "api.amll.dev" { return try onlineAnswer() }
        return MusicHTTPResponse(status: 404, body: Data())
    }
    let cache = MusicOnlineTTMLCache()
    #expect(await onlineSource(transport, cache: cache).lyrics(for: onlineTrack(), playing: nil) != nil)
    #expect(await onlineSource(transport, mirror: "https://lyrics.example/%s.ttml", cache: cache).lyrics(for: onlineTrack(), playing: nil) == nil)
    #expect(await transport.urls.count == 2)
}

@Test func onlineTTMLStaleSuccessSurvivesTransientFailureButNotAConfirmedMiss() async throws {
    for status in [500, 404] {
        let clock = OnlineClock()
        let transport = OnlineTransport { _, _, request in
            if request == 1 { return try onlineAnswer() }
            return MusicHTTPResponse(status: status, body: Data())
        }
        let source = onlineSource(transport, cache: MusicOnlineTTMLCache(now: { clock.now }))
        #expect(await source.lyrics(for: onlineTrack(), playing: nil) != nil)
        clock.advance(7 * 86_400 + 1)
        let result = await source.lyrics(for: onlineTrack(), playing: nil)
        #expect((result != nil) == (status == 500))
        #expect(await transport.urls.count == 2)
    }
}

@Test func onlineTTMLCacheEvictsOldEntriesInsteadOfGrowingForever() async throws {
    let transport = OnlineTransport { _, _, _ in try onlineAnswer() }
    let source = onlineSource(transport)
    for index in 0..<129 {
        #expect(await source.lyrics(for: onlineTrack(String(index)), playing: nil) != nil)
    }
    #expect(await source.lyrics(for: onlineTrack("0"), playing: nil) != nil)
    #expect(await transport.urls.count == 130)
}

@Test func onlineTTMLCacheAlsoBoundsLargeLyricPayloads() async throws {
    let text = String(repeating: "x", count: 500_000)
    let document = "<tt><body><p begin=\"1s\" end=\"3s\"><span begin=\"1s\" end=\"3s\">\(text)</span></p></body></tt>"
    let transport = OnlineTransport { _, _, _ in try onlineAnswer(document) }
    let source = onlineSource(transport)
    // Parsed lyrics keep the full line and its word text, so nine entries exceed the 8 MiB byte budget.
    for index in 0..<9 {
        #expect(await source.lyrics(for: onlineTrack(String(index)), playing: nil) != nil)
    }
    #expect(await source.lyrics(for: onlineTrack("0"), playing: nil) != nil)
    #expect(await transport.urls.count == 10)
}

@Test func onlineTTMLCancellationDoesNotReturnCachedLyrics() async throws {
    let transport = OnlineTransport { _, _, _ in try onlineAnswer() }
    let source = onlineSource(transport)
    #expect(await source.lyrics(for: onlineTrack(), playing: nil) != nil)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await source.lyrics(for: onlineTrack(), playing: nil)
    }
    #expect(await task.value == nil)
    #expect(await transport.urls.count == 1)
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

@Test func onlineTTMLRepositoryRecoversFromMissingOrUnavailableAPI() async throws {
    for platform in [MusicPlatform.netease, .qq] {
        for status in [404, 429, 500] {
            let id = platform == .netease ? "186016" : "97773"
            let directory = platform == .netease ? "ncm-lyrics" : "qq-lyrics"
            let transport = OnlineTransport { url, limit, request in
                if request == 1 {
                    #expect(url.host == "api.amll.dev")
                    #expect(onlineQuery(url, platform == .netease ? "ncmMusicId" : "qqMusicId") == id)
                    #expect(limit == 2 * 1_048_576 + 1)
                    return MusicHTTPResponse(status: status, body: Data())
                }
                #expect(request == 2 && limit == 1_048_577)
                #expect(url.absoluteString == "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/\(directory)/\(id).ttml")
                return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
            }
            let result = try #require(await onlineSource(transport).lyrics(for: onlineTrack(id, platform: platform), playing: platform))
            #expect(result.platform == platform && result.sourceName == "AMLL TTML DB")
            #expect(result.lines.first?.words?.map(\.time) == [1, 2])
            #expect(await transport.urls.count == 2)
        }
    }
}

@Test func onlineTTMLRepositoryNeverReceivesMIDsOrMalformedCatalogIDs() async {
    for id in ["qq-mid", "0", "-1", "../186016", "186016?key=1", "１２３", "123%2F456", "999999999999999999999999999999"] {
        let transport = OnlineTransport { url, _, _ in
            #expect(url.host == "api.amll.dev" && onlineQuery(url, "ncmMusicId") == id)
            return MusicHTTPResponse(status: 404, body: Data())
        }
        #expect(await onlineSource(transport).lyrics(for: onlineTrack(id), playing: .netease) == nil)
        #expect(await transport.urls.count == 1)
    }
}

@Test func onlineTTMLRepositoryRejectsTruncatedOversizedOrUnusableDocuments() async {
    for response in [
        MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8), truncated: true),
        MusicHTTPResponse(status: 200, body: Data(repeating: 32, count: 1_048_577)),
        MusicHTTPResponse(status: 200, body: Data([0xff, 0xfe])),
        MusicHTTPResponse(status: 200, body: Data("<tt><body>".utf8)),
        MusicHTTPResponse(status: 200, body: Data("<tt><body><p begin=\"1s\" end=\"2s\">Line only</p></body></tt>".utf8)),
        MusicHTTPResponse(status: 200, body: Data("<!DOCTYPE tt [<!ENTITY x 'word'>]><tt><body><p>&x;</p></body></tt>".utf8)),
    ] {
        let transport = OnlineTransport { url, _, _ in
            if url.host == "api.amll.dev" { return MusicHTTPResponse(status: 404, body: Data()) }
            #expect(url.host == "raw.githubusercontent.com")
            return response
        }
        #expect(await onlineSource(transport).lyrics(for: onlineTrack("186016"), playing: .netease) == nil)
        #expect(await transport.urls.count == 2)
    }
}

@Test func onlineTTMLRepositoryGetsTimeAfterAnAPITimeout() async throws {
    let transport = OnlineTransport { url, _, _ in
        if url.host == "api.amll.dev" { try await Task.sleep(for: .seconds(60)) }
        #expect(url.host == "raw.githubusercontent.com")
        return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
    }
    let result = await onlineSource(transport).lyrics(for: onlineTrack("186016"), playing: .netease)
    #expect(result?.lines.first?.words?.count == 2)
    let requests = await transport.requests
    #expect(requests.count == 2 && requests.map(\.timeoutInterval) == [2, 3])
}

@Test func onlineTTMLOldQQMIDResolvesBeforeTheAPIConsumesRepositoryTime() async throws {
    let transport = OnlineTransport { url, _, request in
        if url.host == "u.y.qq.com" {
            #expect(request == 1)
            return try onlineQQDetails()
        }
        if url.host == "api.amll.dev" {
            #expect(request == 2 && onlineQuery(url, "qqMusicId") == "97773")
            try await Task.sleep(for: .seconds(60))
        }
        #expect(request == 3 && url.host == "raw.githubusercontent.com")
        #expect(url.path.hasSuffix("/qq-lyrics/97773.ttml"))
        return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
    }
    #expect(await onlineSource(transport).lyrics(for: onlineTrack("qq-mid", platform: .qq), playing: .qq)?.lines.first?.words?.count == 2)
    #expect(await transport.requests.map(\.timeoutInterval) == [2, 2, 3])
}

@Test func onlineTTMLRepositoryCacheMissRequiresBothUpstreamsAndExpiresAfterAnHour() async {
    let clock = OnlineClock()
    let transport = OnlineTransport { _, _, _ in MusicHTTPResponse(status: 404, body: Data()) }
    let source = onlineSource(transport, cache: MusicOnlineTTMLCache(now: { clock.now }))
    #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) == nil)
    clock.advance(3_599)
    #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) == nil)
    #expect(await transport.urls.count == 2)
    clock.advance(2)
    #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) == nil)
    #expect(await transport.urls.count == 4)
}

@Test func onlineTTMLRepositoryKeepsStaleSuccessIfEitherUpstreamIsUnavailable() async throws {
    for apiStatus in [404, 500] {
        for repositoryResponse in [MusicHTTPResponse(status: 404, body: Data()),
                                   MusicHTTPResponse(status: 500, body: Data()),
                                   MusicHTTPResponse(status: 200, body: Data("<tt><body>".utf8))] {
            let clock = OnlineClock()
            let transport = OnlineTransport { url, _, request in
                if request == 1 { return MusicHTTPResponse(status: 404, body: Data()) }
                if request == 2 { return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8)) }
                if url.host == "api.amll.dev" { return MusicHTTPResponse(status: apiStatus, body: Data()) }
                return repositoryResponse
            }
            let source = onlineSource(transport, cache: MusicOnlineTTMLCache(now: { clock.now }))
            #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) != nil)
            #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) != nil)
            #expect(await transport.urls.count == 2)
            clock.advance(7 * 86_400 + 1)
            let confirmedMiss = apiStatus == 404 && repositoryResponse.status == 404
            #expect((await source.lyrics(for: onlineTrack("186016"), playing: .netease) == nil) == confirmedMiss)
            #expect(await transport.urls.count == 4)
            #expect((await source.lyrics(for: onlineTrack("186016"), playing: .netease) == nil) == confirmedMiss)
            #expect(await transport.urls.count == (confirmedMiss ? 4 : 6))
        }
    }
}

@Test func onlineTTMLCancellationStopsRepositoryWithoutReturningStaleCache() async throws {
    let clock = OnlineClock(), started = AsyncStream<Void>.makeStream()
    let transport = OnlineTransport { url, _, request in
        if request == 1 { return try onlineAnswer() }
        if url.host == "api.amll.dev" { return MusicHTTPResponse(status: 404, body: Data()) }
        started.continuation.yield(())
        try await Task.sleep(for: .seconds(60))
        return MusicHTTPResponse(status: 200, body: Data(onlineFixture.utf8))
    }
    let source = onlineSource(transport, cache: MusicOnlineTTMLCache(now: { clock.now }))
    #expect(await source.lyrics(for: onlineTrack("186016"), playing: .netease) != nil)
    clock.advance(7 * 86_400 + 1)
    let task = Task { await source.lyrics(for: onlineTrack("186016"), playing: .netease) }
    let watchdog = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        started.continuation.finish()
    }
    var iterator = started.stream.makeAsyncIterator()
    #expect(await iterator.next() != nil)
    task.cancel()
    #expect(await task.value == nil)
    #expect(await transport.urls.count == 3)
    watchdog.cancel()
    started.continuation.finish()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ONLINE_TTML_SMOKE"] == "1"))
func onlineTTMLLiveServiceFindsNetEaseAndQQOnlyTracks() async throws {
    let source = MusicOnlineTTMLSource(settings: MusicOnlineTTMLSettings(enabled: true), transport: URLSessionMusicTransport(), cache: MusicOnlineTTMLCache())
    var numeric = MusicTrack(platform: .qq, songID: "0039MnYb0qxYhV", title: "晴天", artists: ["周杰伦"])
    numeric.qqSongID = "97773"
    let tracks = [
        MusicTrack(platform: .netease, songID: "186016", title: "晴天", artists: ["周杰伦"], album: "叶惠美"),
        MusicTrack(platform: .qq, songID: "0039MnYb0qxYhV", title: "晴天", artists: ["周杰伦"], album: "叶惠美"),
        MusicTrack(platform: .qq, songID: "0039MnYb0qxYhV", title: "晴天", artists: ["周杰伦"]),
        numeric,
    ]
    for track in tracks {
        let lyrics = try #require(await source.lyrics(for: track, playing: track.ids[.qq] == nil ? .netease : .qq))
        #expect(lyrics.synced)
        #expect(lyrics.lines.contains { !($0.words ?? []).isEmpty })
        #expect(lyrics.sourceName == "AMLL TTML DB")
    }
}

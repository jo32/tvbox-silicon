import CoreAudioTypes
import Foundation
import Network
import Testing
@testable import TVCore

// MARK: - Fixtures

/// Answers requests from a closure, recording the byte limits asked for.
private final class FakeTransport: MusicTransport, @unchecked Sendable {
    let handler: @Sendable (URLRequest) async throws -> MusicHTTPResponse
    private let lock = NSLock()
    private var _limits: [Int] = []
    private var _requests: [URLRequest] = []
    var limits: [Int] { lock.withLock { _limits } }
    var requests: [URLRequest] { lock.withLock { _requests } }
    init(_ handler: @escaping @Sendable (URLRequest) async throws -> MusicHTTPResponse) { self.handler = handler }
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        lock.withLock { _limits.append(limit); _requests.append(request) }
        var response = try await handler(request)
        if response.body.count > limit { response.body = response.body.prefix(limit); response.truncated = true }
        return response
    }
}

private struct FakeProvider: MusicStreamProvider {
    let id: MusicProviderID
    let platforms: Set<MusicPlatform>
    let handler: @Sendable (String) async throws -> ResolvedMusicStream
    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream { try await handler(songID) }
}

/// Records which quality each channel was asked for.
private final class QualityLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _qualities: [MusicAudioQuality] = []
    func record(_ quality: MusicAudioQuality) { lock.withLock { _qualities.append(quality) } }
    var qualities: [MusicAudioQuality] { lock.withLock { _qualities } }
}

private struct QualityProvider: MusicStreamProvider {
    let id: MusicProviderID
    let platforms: Set<MusicPlatform>
    let log: QualityLog
    let handler: @Sendable (MusicAudioQuality) async throws -> ResolvedMusicStream
    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        log.record(quality)
        return try await handler(quality)
    }
}

/// A FLAC file's first bytes: "fLaC" and a STREAMINFO block.
private func flacHeader(rate: Int = 44100, depth: Int = 16, seconds: Double) -> Data {
    var bytes: [UInt8] = Array("fLaC".utf8) + [0x80, 0x00, 0x00, 0x22]
    bytes += [0x10, 0x00, 0x10, 0x00, 0, 0, 0, 0, 0, 0]
    let samples = UInt64((seconds * Double(rate)).rounded())
    let packed = UInt64(rate) << 44 | UInt64(1) << 41 | UInt64(depth - 1) << 36 | samples
    bytes += (0..<8).reversed().map { UInt8(truncatingIfNeeded: packed >> (UInt64($0) * 8)) }
    bytes += [UInt8](repeating: 0, count: 16)
    return Data(bytes) + Data(count: 4096)
}

/// A constant-bit-rate MP3 frame header at 320 kbps, 44.1 kHz.
private func mp3Header() -> Data { Data([0xFF, 0xFB, 0xE0, 0xC4]) + Data(count: 4096) }

/// Audio served by URL: /flac/<depth>/<rate>/<seconds> or /mp3/<seconds>.
private func audioTransport() -> FakeTransport {
    FakeTransport { request in
        let parts = request.url!.pathComponents.dropFirst()
        switch parts.first {
        case "flac":
            let values = parts.dropFirst().map { Double($0)! }
            let body = flacHeader(rate: Int(values[1]), depth: Int(values[0]), seconds: values[2])
            return MusicHTTPResponse(status: 206, headers: ["content-range": "bytes 0-\(body.count - 1)/31646511"], body: body)
        case "mp3":
            let seconds = Double(parts.dropFirst().first!)!
            let total = Int(seconds * 40_000)
            return MusicHTTPResponse(status: 206, headers: ["content-range": "bytes 0-4099/\(total)"], body: mp3Header())
        default:
            return MusicHTTPResponse(status: 404, body: Data())
        }
    }
}

private func stream(_ path: String, claimed: String? = nil) -> ResolvedMusicStream {
    ResolvedMusicStream(url: URL(string: "https://audio.test" + path)!, claimedQuality: claimed)
}

private func qqTrack(_ title: String, _ artists: [String], duration: Double?, id: String = "mid1", album: String? = nil) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: title, artists: artists, album: album, duration: duration)
}
private func neteaseTrack(_ title: String, _ artists: [String], duration: Double?, id: String = "1", album: String? = nil) -> MusicTrack {
    MusicTrack(platform: .netease, songID: id, title: title, artists: artists, album: album, duration: duration)
}

private func resolver(_ providers: [any MusicStreamProvider], health: MusicHealth = MusicHealth(file: nil), budget: TimeInterval = 15) -> MusicResolver {
    MusicResolver(routes: .test, providers: providers, prober: MusicProber(transport: audioTransport(), inspector: nil), health: health, budget: budget)
}

// MARK: - Identity and matching

@Test func versionTagsComeFromBracketsAndDashSuffixes() {
    #expect(MusicMatching.tags(in: "七里香 (Live)") == [.live])
    #expect(MusicMatching.tags(in: "Live Forever").isEmpty)
    #expect(MusicMatching.tags(in: "Love Story (Taylor’s Version)") == [.rerecorded])
    #expect(MusicMatching.tags(in: "七里香 (女声版)") == [.cover])
    // #7093: the original says 原唱 alone; a cover says whose song it is.
    #expect(MusicMatching.tags(in: "七里香 (原唱)").isEmpty && MusicMatching.tags(in: "七里香（原唱版）").isEmpty)
    #expect(MusicMatching.tags(in: "七里香（原唱：周杰伦）") == [.cover])
    #expect(MusicMatching.tags(inQuery: "七里香 原唱").isEmpty && MusicMatching.tags(inQuery: "七里香 翻唱") == [.cover])
    #expect(MusicMatching.tags(in: "江南 - DJ版") == [.remix])
    #expect(MusicMatching.tags(in: "晴天（伴奏）") == [.instrumental])
    #expect(MusicMatching.tags(in: "Adjustment (Remastered 2015)").isEmpty)
    #expect(MusicMatching.baseTitle("七里香 (Live)") == MusicMatching.baseTitle("七里香"))
    #expect(MusicMatching.normalize("Ｌｏｖｅ Ｓｔｏｒｙ") == "lovestory")
    #expect(MusicMatching.tags(inQuery: "七里香 live") == [.live])
    #expect(MusicMatching.tags(inQuery: "olive").isEmpty)
}

@Test func catalogsMergeOnlyTheSameRecording() {
    let qq = qqTrack("江南", ["林俊杰"], duration: 267, album: "第二天堂")
    let same = neteaseTrack("江南", ["林俊杰"], duration: 267.946, id: "108914", album: "第二天堂")
    let live = neteaseTrack("江南 (Live)", ["林俊杰"], duration: 268.04, id: "108779")
    let otherArtist = neteaseTrack("江南", ["某人"], duration: 267, id: "5")
    let longer = neteaseTrack("江南", ["林俊杰"], duration: 290, id: "6")
    let merged = MusicMatching.merge([[qq], [same, live, otherArtist, longer]])
    #expect(merged.count == 4)
    #expect(merged[0].ids == [.qq: "mid1", .netease: "108914"])
    #expect(merged[0].evidence.contains { $0.hasPrefix("duration") })
    // Without a duration on one side, only the same album joins them.
    let noDuration = neteaseTrack("江南", ["林俊杰"], duration: nil, id: "7", album: "第二天堂")
    let noAlbum = neteaseTrack("江南", ["林俊杰"], duration: nil, id: "8", album: "精选")
    #expect(MusicMatching.sameRecording(qq, noDuration)?.contains("album") == true)
    #expect(MusicMatching.sameRecording(qq, noAlbum) == nil)
    // Taylor's Version never joins the original.
    #expect(MusicMatching.sameRecording(qqTrack("Love Story", ["Taylor Swift"], duration: 235),
                                        neteaseTrack("Love Story (Taylor's Version)", ["Taylor Swift"], duration: 236)) == nil)
    // The same ID twice is one entry.
    #expect(MusicMatching.merge([[qq], [qq]]).count == 1)
}

@Test func rankingPrefersTheOriginalAndOnlyClearQueriesPlayDirectly() {
    let original = qqTrack("七里香", ["周杰伦"], duration: 299, id: "a")
    let cover = qqTrack("七里香 (女声版)", ["吉拉朵"], duration: 261, id: "b")
    let live = qqTrack("七里香 (Live)", ["周杰伦"], duration: 302, id: "c")
    let otherSong = qqTrack("七里香", ["马嘉祺"], duration: 280, id: "d")
    let tracks = [live, cover, otherSong, original]

    let named = MusicMatching.rank(tracks, query: "七里香 周杰伦")
    #expect(named.first?.id == original.id)
    #expect(MusicMatching.directHit(named, query: "七里香 周杰伦")?.id == original.id)

    // Two artists have a song of that title: the viewer chooses.
    let titleOnly = MusicMatching.rank(tracks, query: "七里香")
    #expect(titleOnly.first.map { $0.tags.isEmpty } == true)
    #expect(MusicMatching.directHit(titleOnly, query: "七里香") == nil)

    let wantsLive = MusicMatching.rank(tracks, query: "七里香 周杰伦 live")
    #expect(wantsLive.first?.id == live.id)
    #expect(MusicMatching.directHit(wantsLive, query: "七里香 周杰伦 live")?.id == live.id)

    // A unique title plays directly; the same recording on a compilation is no rival.
    let compilation = qqTrack("倒强", ["五月天"], duration: 271, id: "y", album: "精选")
    let unique = MusicMatching.rank([qqTrack("倒强", ["五月天"], duration: 270, id: "x"), compilation], query: "倒强")
    #expect(MusicMatching.directHit(unique, query: "倒强")?.id == "qq:x")
    // Seen 2026-10-13 with QQ down: NetEase's "七里香周杰伦" by 魏国栋 is not what "七里香 周杰伦" means.
    let lookalike = [neteaseTrack("七里香周杰伦", ["魏国栋"], duration: 113, id: "w"), neteaseTrack("七里香", ["Xai小爱"], duration: 317, id: "x")]
    #expect(MusicMatching.directHit(MusicMatching.rank(lookalike, query: "七里香 周杰伦"), query: "七里香 周杰伦") == nil)
    // A partial title never plays directly.
    #expect(MusicMatching.directHit(MusicMatching.rank([original], query: "七里"), query: "七里") == nil)
}

@Test func unnamedVersionsAndCompilationsDoNotBlockTheOriginal() {
    // Seen in NetEase results (2026-10-13): unnamed "…版" edits and language versions.
    #expect(MusicMatching.tags(in: "稻香(治愈版)") == [.alternate])
    #expect(MusicMatching.tags(in: "十年 (国语版)") == [.alternate])
    #expect(MusicMatching.tags(in: "江南(粤语版)") == [.alternate])
    #expect(MusicMatching.tags(in: "晴天 (DJ阿lo版)") == [.remix])
    #expect(MusicMatching.tags(in: "十年 (OT: 明年今日)").isEmpty)
    // The original on its album and three compilations, and one unmarked remix album cut.
    let entries = [("第二天堂", 267.9), ("他是…JJ林俊杰", 267.0), ("SOT电remix专辑", 125.0), ("精选", 268.0), ("海蝶", 268.2)]
        .enumerated().map { neteaseTrack("江南", ["林俊杰"], duration: $0.element.1, id: String($0.offset), album: $0.element.0) }
    let ranked = MusicMatching.rank(entries, query: "江南 林俊杰")
    #expect(MusicMatching.directHit(ranked, query: "江南 林俊杰")?.album == "第二天堂")
    // One original against one other cut of the same length class: too close to call.
    let split = [neteaseTrack("江南", ["林俊杰"], duration: 268, id: "a"), neteaseTrack("江南", ["林俊杰"], duration: 125, id: "b")]
    #expect(MusicMatching.directHit(split, query: "江南 林俊杰") == nil)
}

// MARK: - Catalog and provider answers

@Test func catalogAnswersParse() throws {
    let qq = try JSONDecoder().decode(JSONValue.self, from: Data("""
    {"code":0,"req":{"code":0,"data":{"body":{"item_song":[
      {"id":4834066,"mid":"004Z8Ihr0JIu5s","name":"七里香","title":"七里香","singer":[{"name":"周杰伦","mid":"0025NhlN2yWrP4"}],
       "album":{"mid":"003DFRzD192KKD","name":"七里香"},"interval":299,"time_public":"2004-08-03","genre":1,"language":0},
      {"mid":"002ZKnKQ34rbZu","name":"七里香","title":"七里香 (Live)","singer":[{"name":"周杰伦"}],"album":{"mid":"","name":"无与伦比"},"interval":302,
       "time_public":"","genre":66,"language":7},
      {"name":"no mid"}]}}}}
    """.utf8))
    let tracks = try QQMusicCatalog.parse(qq)
    #expect(tracks.count == 2)
    #expect(tracks[0].id == "qq:004Z8Ihr0JIu5s" && tracks[0].duration == 299 && tracks[0].artists == ["周杰伦"])
    #expect(tracks[0].artwork?.absoluteString == "https://y.gtimg.cn/music/photo_new/T002R300x300M000003DFRzD192KKD.jpg")
    #expect(tracks[1].tags == [.live] && tracks[1].artwork == nil)
    #expect(tracks[0].qqSongID == "4834066" && tracks[1].qqSongID == nil)
    #expect(try JSONDecoder().decode(MusicTrack.self, from: JSONEncoder().encode(tracks[0])) == tracks[0])
    // Missing the new field is the format of existing favorites and playback history.
    let old = MusicTrack(platform: .qq, songID: "old-mid", title: "Old song", artists: ["Artist"])
    let saved = try JSONEncoder().encode(old)
    let oldJSON = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
    #expect(oldJSON["qqSongID"] == nil)
    #expect(try JSONDecoder().decode(MusicTrack.self, from: saved).qqSongID == nil)
    let neteaseCopy = MusicTrack(platform: .netease, songID: "copy", title: "七里香", artists: ["周杰伦"], duration: 299)
    let merged = MusicMatching.merge([[neteaseCopy], [tracks[0]]])
    #expect(merged.count == 1 && merged[0].qqSongID == "4834066" && merged[0].ids[.qq] == "004Z8Ihr0JIu5s")
    // Year, genre and language for the search filters (#649); codes QQ doesn't name are left out.
    #expect(tracks[0].year == 2004 && tracks[0].genre == .pop && tracks[0].language == .mandarin)
    #expect(tracks[1].year == nil && tracks[1].genre == nil && tracks[1].language == nil)
    #expect(throws: MusicProviderError.self) { try QQMusicCatalog.parse(try JSONDecoder().decode(JSONValue.self, from: Data(#"{"code":0,"req":{"code":2001}}"#.utf8))) }

    let gd = try JSONDecoder().decode(JSONValue.self, from: Data(#"[{"id":"108914","name":"江南","artist":["林俊杰"],"album":"第二天堂"},{"id":108779,"name":"江南 (Live)","artist":["林俊杰"],"album":""}]"#.utf8))
    let netease = try NeteaseMusicCatalog.parse(gd)
    #expect(netease.map(\.id) == ["netease:108914", "netease:108779"])
    #expect(netease[0].duration == nil && netease[1].album == nil)
    let details = NeteaseMusicCatalog.parseDetails(try JSONDecoder().decode(JSONValue.self, from: Data(
        #"{"code":200,"songs":[{"id":108914,"duration":267946,"album":{"picUrl":"https://p1.music.126.net/a.jpg"}}]}"#.utf8)))
    #expect(details["108914"]?.duration == 267.946)
    #expect(details["108914"]?.artwork?.absoluteString == "https://p1.music.126.net/a.jpg?param=300y300")
}

@Test func aChannelScriptsAnswerBecomesAStreamOrANamedFailure() throws {
    func json(_ text: String) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) }
    let ok = try CloudMusicProvider.stream(json(#"{"url":"http://ws.stream.example.com/F000.flac?vkey=x","claimed":"931kbps","upstream":"a:b","header":{"Referer":"https://r.example/"}}"#))
    #expect(ok.url.host() == "ws.stream.example.com" && ok.claimedQuality == "931kbps" && ok.upstream == "a:b" && ok.headers == ["Referer": "https://r.example/"])
    #expect(throws: MusicProviderError.upstreamRisk) { try CloudMusicProvider.stream(json(#"{"error":"upstreamRisk"}"#)) }
    #expect(throws: MusicProviderError.noResource) { try CloudMusicProvider.stream(json(#"{"error":"noResource"}"#)) }
    #expect(throws: MusicProviderError.rateLimited(until: nil)) { try CloudMusicProvider.stream(json(#"{"error":"rateLimited"}"#)) }
    #expect(throws: MusicProviderError.authRequired) { try CloudMusicProvider.stream(json(#"{"error":"authRequired"}"#)) }
    #expect(throws: MusicProviderError.timeout) { try CloudMusicProvider.stream(json(#"{"error":"timeout"}"#)) }
    #expect(throws: MusicProviderError.invalidResponse("code 500")) { try CloudMusicProvider.stream(json(#"{"error":"invalidResponse","detail":"code 500"}"#)) }
    #expect(throws: MusicProviderError.invalidResponse("somethingNew")) { try CloudMusicProvider.stream(json(#"{"error":"somethingNew"}"#)) }
    // No address, or one that is not a web address, is no audio.
    #expect(throws: MusicProviderError.noResource) { try CloudMusicProvider.stream(json(#"{"url":""}"#)) }
    #expect(throws: MusicProviderError.noResource) { try CloudMusicProvider.stream(json(#"{"url":"file:///etc/hosts"}"#)) }
}

@Test func theSubscriptionNamesTheChannelsAndTheirOrder() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"api":"/v1/js/music.0123456789abcdef.js","primaries":2,
     "channels":[{"id":"one","name":"One","names":{"en":"One"},"details":{"en":"QQ Music"},"platforms":["qq"]},
                 {"id":"two","name":"Two","platforms":["kuwo","netease","ext","nowhere"],"budget":30,"credit":{"en":"Source: Two"},"key":{"en":"Two key"}},
                 {"id":"none","platforms":[]},{"name":"no id","platforms":["qq"]}],
     "order":[["kuwo","two"],["qq","one"],["netease","two"],["qq","two"],["migu","ghost"],["qq"]],
     "notes":[{"en":"A note."},{}]}
    """#.utf8))
    let listing = try #require(CloudMusic.Listing(json: json))
    #expect(listing.channels.map(\.id.rawValue) == ["one", "two"])
    let two = try #require(listing.channel(MusicProviderID(rawValue: "two")))
    #expect(two.platforms == [.kuwo, .netease] && two.budget == 30 && two.fallbackName == "Two")
    // A route is kept only for a listed channel and a catalog it plays.
    #expect(listing.routes.order.map { $0.platform.rawValue + ":" + $0.provider.rawValue } == ["kuwo:two", "qq:one", "netease:two"])
    #expect(listing.routes.isPrimary(MusicCandidate(platform: .qq, songID: "1", provider: MusicProviderID(rawValue: "one"))))
    #expect(!listing.routes.isPrimary(MusicCandidate(platform: .netease, songID: "1", provider: two.id)))
    #expect(CloudMusic.Listing(json: .object(["api": .string("/x.js"), "channels": .array([])])) == nil)
    #expect(CloudMusic.Listing(json: nil) == nil)

    // A channel is told apart from the listener's own scripts, and saved choices keep their plain names.
    let saved = try JSONEncoder().encode([MusicProviderID.lx, two.id])
    #expect(String(decoding: saved, as: UTF8.self) == #"["lx","two"]"#)
    #expect(try JSONDecoder().decode([MusicProviderID].self, from: saved) == [.lx, two.id])
}

// #5698: the same channel listed twice showed as two rows whose switches moved together.
@Test func aChannelListedTwiceIsOneChannel() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"api":"/x.js",
     "channels":[{"id":"hyw","name":"HYW","platforms":["qq"]},
                 {"id":"hyw","name":"HYW","platforms":["netease"],"budget":30},
                 {"id":"two","name":"Two","platforms":["kuwo"]}],
     "order":[["qq","hyw"],["netease","hyw"],["kuwo","two"]]}
    """#.utf8))
    let listing = try #require(CloudMusic.Listing(json: json))
    #expect(listing.channels.map(\.id.rawValue) == ["hyw", "two"])
    let hyw = try #require(listing.channel(MusicProviderID(rawValue: "hyw")))
    // Both entries' catalogs survive, so a route through either is kept.
    #expect(hyw.platforms == [.qq, .netease] && hyw.budget == 30)
    #expect(listing.routes.order.map { $0.platform.rawValue + ":" + $0.provider.rawValue } == ["qq:hyw", "netease:hyw", "kuwo:two"])
}

@Test func gdRequestsEncodeTheQueryAndShareOneBudget() async throws {
    let health = MusicHealth(file: nil)
    let transport = FakeTransport { request in
        if request.url!.host() == "music.163.com" { return MusicHTTPResponse(status: 200, body: Data(#"{"songs":[]}"#.utf8)) }
        return MusicHTTPResponse(status: 200, body: Data(#"[{"id":"1","name":"A+B","artist":["C"]}]"#.utf8))
    }
    let catalog = NeteaseMusicCatalog(transport: transport, health: health)
    // NetEase's own search answers without a result list here, so GD's is asked.
    _ = try await catalog.search("A+B 林俊杰", page: 1)
    let gd = try #require(transport.requests.first { $0.url!.host() == "music-api.gdstudio.xyz" })
    let query = gd.url!.query(percentEncoded: true) ?? ""
    #expect(query.contains("name=A%2BB%20%E6%9E%97"))
    #expect(gd.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Mozilla/5.0") == true)
    #expect(await health.remaining("gdstudio") == 49)
}

@Test func neteaseSongsComeFromNeteaseItselfWithoutGDsBudget() async throws {
    let health = MusicHealth(file: nil)
    let transport = FakeTransport { request in
        guard request.url!.path == "/api/cloudsearch/pc" else { return MusicHTTPResponse(status: 503, body: Data()) }
        return MusicHTTPResponse(status: 200, body: Data(#"""
        {"code":200,"result":{"songCount":1,"songs":[{"id":186016,"name":"晴天","ar":[{"name":"周杰伦"}],
         "al":{"name":"叶惠美","picUrl":"http://p1.music.126.net/a.jpg"},"dt":269000}]}}
        """#.utf8))
    }
    let tracks = try await NeteaseMusicCatalog(transport: transport, health: health).search("晴天", page: 2)
    #expect(tracks.map(\.title) == ["晴天"] && tracks.first?.artists == ["周杰伦"] && tracks.first?.album == "叶惠美")
    #expect(tracks.first?.duration == 269 && tracks.first?.artwork?.absoluteString == "https://p1.music.126.net/a.jpg?param=300y300")
    #expect(transport.requests.count == 1)
    let query = transport.requests[0].url!.query(percentEncoded: true) ?? ""
    #expect(query.contains("type=1") && query.contains("offset=20"))
    #expect(await health.remaining("gdstudio") == 50)

    // An answer with no songs is an answer: GD isn't asked.
    let none = FakeTransport { _ in MusicHTTPResponse(status: 200, body: Data(#"{"code":200,"result":{"songCount":0}}"#.utf8)) }
    #expect(try await NeteaseMusicCatalog(transport: none, health: health).search("zzzz", page: 1).isEmpty)
    #expect(none.requests.count == 1)

    // NetEase refusing (code -460) falls back to GD.
    let refused = FakeTransport { request in
        if request.url!.host() == "music.163.com" { return MusicHTTPResponse(status: 200, body: Data(#"{"code":-460}"#.utf8)) }
        return MusicHTTPResponse(status: 200, body: Data(#"[{"id":"7","name":"X","artist":["Y"]}]"#.utf8))
    }
    #expect(try await NeteaseMusicCatalog(transport: refused, health: health).search("X", page: 1).map(\.title) == ["X"])
    #expect(refused.requests.contains { $0.url!.host() == "music-api.gdstudio.xyz" })
}

// MARK: - Probing

@Test func probeReadsTheRealFormatWithinTheByteLimit() async throws {
    // The server ignores Range and starts sending 20 MB: the probe stops at 256 KiB.
    let transport = FakeTransport { _ in
        MusicHTTPResponse(status: 200, headers: ["content-length": "20000000", "content-type": "audio/x-ogg"],
                          body: flacHeader(rate: 48000, depth: 24, seconds: 223.33) + Data(count: 1_000_000))
    }
    let prober = MusicProber(transport: transport, inspector: nil)
    let result = try await prober.probe(stream("/a.mp3"), expected: 223.33)
    #expect(transport.limits.allSatisfy { $0 <= 256 * 1024 })
    #expect(transport.requests[0].value(forHTTPHeaderField: "Range") == "bytes=0-262143")
    #expect(result.format == MusicAudioFormat(codec: .flac, sampleRate: 48000, bitDepth: 24))
    #expect(result.format.label == "FLAC · 24-bit / 48 kHz")
    #expect(abs((result.duration ?? 0) - 223.33) < 0.01)
    #expect(result.byteLength == 20_000_000 && result.completeness == .complete && result.evidence == [.header])

    let mp3 = try await MusicProber(transport: audioTransport(), inspector: nil).probe(stream("/mp3/200"), expected: 200)
    #expect(mp3.format.codec == .mp3 && mp3.format.bitrate == 320 && !mp3.format.isLossless)
    #expect(abs((mp3.duration ?? 0) - 200) < 0.5)
    #expect(mp3.format.label == "MP3 · 44.1 kHz · 320 kbps")

    await #expect(throws: MusicProviderError.unsupportedFormat("unrecognized audio header")) {
        try await MusicProber(transport: FakeTransport { _ in MusicHTTPResponse(status: 200, body: Data("<html>".utf8)) }, inspector: nil)
            .probe(stream("/x"), expected: nil)
    }
    await #expect(throws: MusicProviderError.noResource) {
        try await MusicProber(transport: audioTransport(), inspector: nil).probe(stream("/gone"), expected: nil)
    }
}

@Test func completenessNeedsBothLengths() {
    #expect(MusicProber.completeness(duration: 60, expected: 223.45) == .preview)
    #expect(MusicProber.completeness(duration: 30, expected: 223.45) == .preview)
    #expect(MusicProber.completeness(duration: 219, expected: 223.45) == .complete)
    // A short song is not a preview, and an unknown length is never called complete.
    #expect(MusicProber.completeness(duration: 48, expected: 48.5) == .complete)
    #expect(MusicProber.completeness(duration: 60, expected: nil) == .unknown)
    #expect(MusicProber.completeness(duration: nil, expected: 200) == .unknown)
}

// MARK: - Selection

@Test func firstCompleteLosslessStreamWins() async throws {
    let track = qqTrack("晴天", ["周杰伦"], duration: 269.75, id: "0039MnYb0qxYhV")
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/flac/24/44100/269.75") }
    let hyw = FakeProvider(id: .hyw, platforms: [.qq]) { _ in Issue.record("fallback asked"); return stream("/flac/16/44100/269.75") }
    let selection = try await resolver([vkeys, hyw]).select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .vkeys && !selection.degraded)
    #expect(selection.probe.format.label == "FLAC · 24-bit / 44.1 kHz")
    #expect(selection.untried.map(\.provider) == [.hyw])
}

@Test func previewsAndFalseQualityLabelsAreRejected() async throws {
    let track = qqTrack("稻香", ["周杰伦"], duration: 223.45, id: "003aAYrm3GE0Ac")
    // A 60-second sample reported as a success.
    let preview = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/flac/16/44100/60", claimed: "flac") }
    // "flac" claimed, MP3 served.
    let mislabelled = FakeProvider(id: .hyw, platforms: [.qq]) { _ in stream("/mp3/223.45", claimed: "flac") }
    let selection = try await resolver([preview, mislabelled]).select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .hyw)
    #expect(selection.degraded && selection.probe.format.codec == .mp3)
    #expect(selection.attempts.contains { if case .failed(.preview(let s)) = $0.outcome { abs(s - 60) < 0.01 } else { false } })

    await #expect(throws: MusicProviderError.notLossless) {
        try await resolver([preview, mislabelled]).select(track, preference: .losslessOnly)
    }
    await #expect(throws: MusicProviderError.preview(60)) {
        try await resolver([preview]).select(track, preference: .losslessPreferred)
    }
}

/// Several sources behind one channel, as the LX Music sources are: the first that isn't skipped gives its address.
private struct SourcesProvider: MusicStreamAlternatives {
    let id = MusicProviderID.lx
    let platforms: Set<MusicPlatform> = [.qq]
    /// Each source's name (its `upstream`) and the path of the address it gives.
    let sources: [(name: String, path: String)]
    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        try await resolve(songID, platform: platform, track: nil, quality: quality, skipping: [])
    }
    func resolve(_ songID: String, platform: MusicPlatform, track: MusicTrack?, quality: MusicAudioQuality,
                 skipping: Set<String>) async throws -> ResolvedMusicStream {
        guard let source = sources.first(where: { !skipping.contains($0.name) }) else { throw MusicProviderError.noResource }
        return ResolvedMusicStream(url: URL(string: "https://audio.test" + source.path)!, upstream: source.name)
    }
}

@Test func lxSourcesAreAskedInTurnUntilOnePlays() async throws {
    // Jay Chou's songs are only on QQ Music, so only the LX sources can find them. The first source's server is
    // down, the second gives a 30-second preview, the third the song.
    let track = qqTrack("晴天", ["周杰伦"], duration: 269.4, id: "0039MnYb0qxYhV")
    let lx = SourcesProvider(sources: [("lx:down", "/gone"), ("lx:trial", "/mp3/30"), ("lx:full", "/mp3/269.4")])
    let selection = try await resolver([lx]).select(track, preference: .high)
    #expect(selection.candidate.provider == .lx && selection.stream.upstream == "lx:full")

    // None plays: the reason is the last address turned down, not that no source answered.
    let none = SourcesProvider(sources: [("lx:down", "/gone"), ("lx:trial", "/mp3/30")])
    await #expect(throws: MusicProviderError.preview(30)) {
        try await resolver([none]).select(track, preference: .high)
    }
}

@Test func lossyPreferencesAskChannelsForLossyAudioAndNeverCallItDegraded() async throws {
    let track = qqTrack("晴天", ["周杰伦"], duration: 269.75, id: "q")
    let log = QualityLog()
    let flac = QualityProvider(id: .vkeys, platforms: [.qq], log: log) { _ in stream("/flac/16/44100/269.75") }
    let mp3 = QualityProvider(id: .hyw, platforms: [.qq], log: log) { _ in stream("/mp3/269.75") }
    // A lossless answer is not the wanted kind: the fallback gets its turn, and its MP3 wins.
    let high = try await resolver([flac, mp3]).select(track, preference: .high)
    #expect(high.candidate.provider == .hyw && high.probe.format.codec == .mp3 && !high.degraded)
    #expect(log.qualities == [.high, .high])

    // A channel that only has lossless still plays it rather than failing.
    let standard = try await resolver([flac]).select(track, preference: .standard)
    #expect(standard.candidate.provider == .vkeys && standard.probe.format.isLossless && !standard.degraded)
    #expect(log.qualities.last == .standard)
}

@Test func channelsAskForTheChosenTier() {
    #expect(MusicQualityPreference.high.requested == .high && MusicQualityPreference.standard.requested == .standard)
    #expect(MusicQualityPreference.losslessPreferred.wantsLossless && !MusicQualityPreference.high.wantsLossless)
}

@Test func lossyFirstKeepsLookingForLossless() async throws {
    var track = qqTrack("十年", ["陈奕迅"], duration: 205.4, id: "q")
    track.ids[.netease] = "66842"
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/mp3/205.4") }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in
        try await Task.sleep(for: .milliseconds(100))
        return stream("/flac/16/44100/205.42")
    }
    let selection = try await resolver([vkeys, gd]).select(track, preference: .losslessPreferred)
    #expect(selection.preference == .losslessPreferred)
    #expect(selection.candidate.provider == .gdstudio && !selection.degraded)
    // A different, longer version is refused rather than played in its place.
    let live = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream("/flac/16/44100/260") }
    let fallback = try await resolver([vkeys, live]).select(track, preference: .losslessPreferred)
    #expect(fallback.candidate.provider == .vkeys && fallback.degraded)
    #expect(fallback.attempts.contains { $0.outcome == .failed(.differentRecording(260)) })
}

@Test func blockedPrimaryFallsBackAndCoolsDown() async throws {
    let health = MusicHealth(file: nil)
    let track = qqTrack("七里香", ["周杰伦"], duration: 299.2, id: "004Z8Ihr0JIu5s")
    let blocked = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.upstreamRisk }
    let hyw = FakeProvider(id: .hyw, platforms: [.qq]) { _ in stream("/flac/16/44100/299.2") }
    let first = try await resolver([blocked, hyw], health: health).select(track, preference: .losslessPreferred)
    #expect(first.candidate.provider == .hyw)
    #expect(await health.failing(MusicHealth.key("vkeys", .qq, .resolve)))
    // While VKeys cools down, HYW is asked first and VKeys not at all.
    let second = try await resolver([blocked, hyw], health: health).select(track, preference: .losslessPreferred)
    #expect(second.attempts.map(\.candidate.provider) == [.hyw])

    // Both fail: the clearest reason is reported.
    let down = FakeProvider(id: .hyw, platforms: [.qq]) { _ in throw MusicProviderError.invalidResponse("HYW code 500") }
    await #expect(throws: MusicProviderError.upstreamRisk) {
        try await resolver([blocked, down]).select(track, preference: .losslessPreferred)
    }
}

@Test func aFailedQQSongIsLookedUpOnNetEase() async throws {
    let track = qqTrack("倒强", ["五月天"], duration: 271.2, id: "qqmid")
    let blocked = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.upstreamRisk }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { id in
        #expect(id == "386175")
        return stream("/flac/16/44100/271.3")
    }
    let netease = FakeCatalog(platform: .netease) { query in
        #expect(query == "倒强 五月天")
        // A live cut first: never joined. Then the same recording.
        return [neteaseTrack("倒强 (Live)", ["五月天"], duration: 300, id: "9"), neteaseTrack("倒强", ["五月天"], duration: 271.0, id: "386175")]
    }
    let resolver = MusicResolver(routes: .test, providers: [blocked, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]))
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .gdstudio && selection.track.ids[.netease] == "386175")
    #expect(selection.attempts.map(\.candidate.provider) == [.vkeys, .gdstudio])
    // No same recording on NetEase: the original failure stands.
    let nothing = MusicResolver(routes: .test, providers: [blocked, gd], prober: MusicProber(transport: audioTransport(), inspector: nil), health: MusicHealth(file: nil),
                                companions: MusicCompanionFinder(catalogs: [FakeCatalog(platform: .netease) { _ in [neteaseTrack("倒强", ["别人"], duration: 271, id: "1")] }]))
    await #expect(throws: MusicProviderError.upstreamRisk) { try await nothing.select(track, preference: .losslessPreferred) }
}

@Test func aSongWhoseOwnCatalogHasNoChannelIsLookedUpInTheOthers() async throws {
    // #5297: with the QQ Music channels turned off, a QQ Music song failed at once ("no resource") although the
    // NetEase channel that had been playing it through the lookup was still on.
    let track = qqTrack("倒强", ["五月天"], duration: 271.2, id: "qqmid")
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { id in
        #expect(id == "386175")
        return stream("/flac/16/44100/271.3")
    }
    let netease = FakeCatalog(platform: .netease) { _ in [neteaseTrack("倒强", ["五月天"], duration: 271.0, id: "386175")] }
    let resolver = MusicResolver(routes: .test, providers: [gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]))
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .gdstudio && selection.track.ids[.netease] == "386175")
    // No same recording there: still "no resource", as before.
    let nothing = MusicResolver(routes: .test, providers: [gd], prober: MusicProber(transport: audioTransport(), inspector: nil), health: MusicHealth(file: nil),
                                companions: MusicCompanionFinder(catalogs: [FakeCatalog(platform: .netease) { _ in [neteaseTrack("倒强", ["别人"], duration: 271, id: "1")] }]))
    await #expect(throws: MusicProviderError.noResource) { try await nothing.select(track, preference: .losslessPreferred) }
}

@Test func anExtensionSongItsSourceCannotPlayIsFoundByName() async throws {
    // #9543: many extensions list only a title and an artist, so nothing matched and the song was skipped.
    let track = MusicTrack(platform: .ext, songID: "four:1", title: "倒强", artists: ["五月天"])
    #expect(track.matchesOnlyByName && !qqTrack("倒强", ["五月天"], duration: nil).matchesOnlyByName)
    let searches = SearchCount()
    let netease = FakeCatalog(platform: .netease) { _ in
        searches.add()
        return [neteaseTrack("倒强 (Live)", ["五月天"], duration: 300, id: "9"), neteaseTrack("倒强", ["别人"], duration: 271, id: "8"),
                neteaseTrack("倒强", ["五月天"], duration: 271, id: "386175")]
    }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { id in
        #expect(id == "386175")
        return stream("/flac/16/44100/271")
    }
    func resolver(_ own: FakeProvider, _ catalog: FakeCatalog) -> MusicResolver {
        MusicResolver(routes: .test, providers: [own, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                      health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [catalog]), lookupDelay: 0)
    }
    // Its own source plays it: nothing is searched for, however early the lookup starts.
    let working = FakeProvider(id: .extension, platforms: [.ext]) { _ in
        try await Task.sleep(for: .milliseconds(300))
        return stream("/flac/16/44100/200")
    }
    let own = try await resolver(working, netease).select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(own.candidate.platform == .ext && searches.count == 0)

    let broken = FakeProvider(id: .extension, platforms: [.ext]) { _ in throw MusicProviderError.noResource }
    let found = try await resolver(broken, netease).select(track, preference: .losslessPreferred)
    #expect(found.candidate.provider == .gdstudio && found.track.id == track.id && found.track.duration == 271)
    #expect(found.attempts.map(\.candidate.provider) == [.extension, .gdstudio] && searches.count == 1)
    // Only another version, or another singer's: its own failure stands. A cover or lyrics are never guessed.
    let others = FakeCatalog(platform: .netease) { _ in [neteaseTrack("倒强 (Live)", ["五月天"], duration: 300, id: "9")] }
    await #expect(throws: MusicProviderError.noResource) { try await resolver(broken, others).select(track, preference: .losslessPreferred) }
    #expect(await MusicCompanionFinder(catalogs: [netease]).find(track) == nil)
    #expect(searches.count == 1)
}

@Test func aSongNoChannelCanPlayIsLookedForInTheMusicExtensions() async throws {
    // #9543: the other music extensions were never searched, so the song was skipped although one of them had it.
    let searches = SearchCount()
    let copies = FakeCatalog(platform: .ext) { query in
        searches.add()
        #expect(query == "倒强 五月天")
        func copy(_ title: String, _ artist: String, _ id: String, duration: Double? = nil) -> MusicTrack {
            MusicTrack(platform: .ext, songID: id, title: title, artists: [artist], duration: duration)
        }
        return [copy("倒强", "五月天", "four:1"), copy("倒强 (Live)", "五月天", "five:live"), copy("倒强", "别人", "five:other"),
                copy("倒强", "五月天", "five:long", duration: 500), copy("倒强", "五月天", "five:broken"), copy("倒强", "五月天", "five:1")]
    }
    let asked = SearchCount()
    let extensions = FakeProvider(id: .extension, platforms: [.ext]) { id in
        asked.add()
        #expect(["four:1", "five:broken", "five:1"].contains(id))
        guard id == "five:1" else { throw MusicProviderError.noResource }
        return stream("/flac/16/44100/271")
    }
    func resolver(_ providers: [any MusicStreamProvider], _ catalog: FakeCatalog?) -> MusicResolver {
        var resolver = MusicResolver(routes: .test, providers: providers, prober: MusicProber(transport: audioTransport(), inspector: nil),
                                     health: MusicHealth(file: nil))
        resolver.extensions = catalog
        return resolver
    }
    // An extension's own song, whose stream is gone.
    let track = MusicTrack(platform: .ext, songID: "four:1", title: "倒强", artists: ["五月天"], duration: 271)
    let found = try await resolver([extensions], copies).select(track, preference: .losslessPreferred)
    #expect(found.candidate.songID == "five:1" && found.track.id == track.id && searches.count == 1)
    #expect(found.attempts.count == 2 && asked.count == 3)
    // A catalog's song with no channel for it at all.
    let listed = try await resolver([extensions], copies).select(qqTrack("倒强", ["五月天"], duration: 271, id: "qqmid"), preference: .losslessPreferred)
    #expect(listed.candidate.platform == .ext && listed.track.ids == [.qq: "qqmid"])
    // Nothing there: the first failure stands.
    let none = FakeCatalog(platform: .ext) { _ in [] }
    await #expect(throws: MusicProviderError.noResource) { try await resolver([extensions], none).select(track, preference: .losslessPreferred) }
}

@Test func anExtensionSongFindsItsLyricsThroughACatalog() async throws {
    // #1058: a music extension's song lists only its .ext id, so no lyrics catalog was ever asked.
    let track = MusicTrack(platform: .ext, songID: "listenify:42", title: "无悔当下", artists: ["梦涵"], duration: 233)
    struct Lyrics: MusicLyricsSource {
        let platform = MusicPlatform.netease
        func lyrics(songID: String) async throws -> MusicLyrics? {
            songID == "2646486144" ? MusicLyrics.parse("[00:01.00]无悔当下", platform: .netease) : nil
        }
    }
    let netease = FakeCatalog(platform: .netease) { query in
        #expect(query == "无悔当下 梦涵")
        return [neteaseTrack("无悔当下", ["别人"], duration: 233, id: "1"), neteaseTrack("无悔当下", ["梦涵"], duration: 233.4, id: "2646486144")]
    }
    let loader = MusicLyricsLoader(sources: [Lyrics()], companions: MusicCompanionFinder(catalogs: [netease]))
    #expect(await loader.lyrics(for: track, playing: .ext)?.lines.first?.text == "无悔当下")
    // A track a lyrics catalog already lists is not searched for.
    let listed = MusicLyricsLoader(sources: [Lyrics()], companions: MusicCompanionFinder(catalogs: [FakeCatalog(platform: .netease) { _ in
        Issue.record("searched a listed track"); return []
    }]))
    #expect(await listed.lyrics(for: neteaseTrack("无悔当下", ["梦涵"], duration: 233, id: "2646486144"), playing: .netease) != nil)
}

@Test func spiderLyricsUsePlaybackDurationWithoutRelaxingRecordingMatching() async {
    struct Lyrics: MusicLyricsSource {
        let platform = MusicPlatform.netease
        func lyrics(songID: String) async throws -> MusicLyrics? {
            MusicLyrics.parse("[00:01.00]\(songID)", platform: .netease)
        }
    }
    let catalog = FakeCatalog(platform: .netease) { _ in
        [neteaseTrack("两难 (Live)", ["加木"], duration: 169, id: "live"),
         neteaseTrack("两 难", ["加木"], duration: 170, id: "studio")]
    }
    let loader = MusicLyricsLoader(sources: [Lyrics()], companions: MusicCompanionFinder(catalogs: [catalog]))
    let song = MusicTrack(platform: .spider, songID: "test", title: "两难", artists: ["加木"])
    let timed = song.forCatalogMatch(playbackDuration: 169)
    #expect(await loader.catalogLyrics(for: song, playing: .spider) == nil)
    #expect(neteaseTrack("两难", ["加木"], duration: nil).forCatalogMatch(playbackDuration: 169).duration == nil)
    #expect(await loader.catalogLyrics(for: timed, playing: .spider)?.lines.first?.text == "studio")
    #expect(await loader.catalogLyrics(for: song.forCatalogMatch(playbackDuration: 199), playing: .spider) == nil)
    #expect(song.duration == nil)
    #expect(timed.forCatalogMatch(playbackDuration: 199).duration == 169)
    for invalid in [0.0, -1, .nan, .infinity] {
        #expect(song.forCatalogMatch(playbackDuration: invalid).duration == nil)
    }
}

@Test func spiderSongNamesAndRemarksGiveTitleArtistAndLength() {
    // #8429: a spider song named "title - artist" whose remarks hold only the length read its artist as
    // "3:45", which no catalog could match, so it never got lyrics. The name splits, the remark is the length.
    #expect(MusicSpiderItems.artists("3:45") == [] && MusicSpiderItems.duration("3:45") == 225)
    let named = MusicSpiderItems.split("晴天 - 周杰伦", credited: MusicSpiderItems.artists("3:45"))
    #expect(named.title == "晴天" && named.artists == ["周杰伦"])
    // Reversed, when the credited artist says so; a quality remark is not an artist either.
    #expect(MusicSpiderItems.artists("无损") == [])
    let reversed = MusicSpiderItems.split("周杰伦 - 晴天", credited: ["周杰伦"])
    #expect(reversed.title == "晴天" && reversed.artists == ["周杰伦"])
    // A version suffix stays in the title, and the credited artist stands.
    let live = MusicSpiderItems.split("晴天 - Live", credited: MusicSpiderItems.artists("周杰伦 · 网易云"))
    #expect(live.title == "晴天 - Live" && live.artists == ["周杰伦"])
    // A playlist episode whose title itself holds a dash still names its artist.
    let episode = MusicSpiderItems.split("Love - Story - Taylor Swift", credited: [])
    #expect(episode.title == "Love - Story" && episode.artists == ["Taylor Swift"])
    let remaster = MusicSpiderItems.split("Song - Remastered 2011", credited: ["X"])
    #expect(remaster.title == "Song - Remastered 2011" && remaster.artists == ["X"])
    let dj = MusicSpiderItems.split("歌名 - DJ阿卓", credited: [])
    #expect(dj.title == "歌名" && dj.artists == ["DJ阿卓"])
    #expect(MusicSpiderItems.split("歌名 - DJ版", credited: []).title == "歌名 - DJ版")
    #expect(MusicSpiderItems.artists("911") == ["911"])
    #expect(MusicSpiderItems.artists("FLAC") == [] && MusicSpiderItems.duration("1:02:03") == 3723)
}

@Test func spiderCoverNeedsTheMatchingRecordingLength() async {
    let art = URL(string: "https://example.org/cover.jpg")!
    let catalog = FakeCatalog(platform: .netease) { _ in
        [MusicTrack(platform: .netease, songID: "1", title: "Night", artists: ["A"], duration: 180, artwork: art)]
    }
    let finder = MusicCompanionFinder(catalogs: [catalog])
    let song = MusicTrack(platform: .spider, songID: "2", title: "Night", artists: ["A"])
    #expect(await finder.find(song) == nil)
    #expect(await finder.find(song.forCatalogMatch(playbackDuration: 181))?.artwork == art)
    #expect(await finder.find(song.forCatalogMatch(playbackDuration: 215)) == nil)
}

@Test func extensionLyricsUsePlaybackDurationWithoutRelaxingRecordingMatching() async {
    // #8358, #8048: a Python/musicdl extension song often lists no length or album, so the catalog
    // match that finds its lyrics waited on a manual pick. The stream length identifies it, as for a
    // spider song, and the recording match itself is not relaxed.
    struct Lyrics: MusicLyricsSource {
        let platform = MusicPlatform.netease
        func lyrics(songID: String) async throws -> MusicLyrics? {
            MusicLyrics.parse("[00:01.00]\(songID)", platform: .netease)
        }
    }
    let catalog = FakeCatalog(platform: .netease) { _ in
        [neteaseTrack("两难 (Live)", ["加木"], duration: 169, id: "live"),
         neteaseTrack("两 难", ["加木"], duration: 170, id: "studio")]
    }
    let loader = MusicLyricsLoader(sources: [Lyrics()], companions: MusicCompanionFinder(catalogs: [catalog]))
    let song = MusicTrack(platform: .ext, songID: "py:1", title: "两难", artists: ["加木"])
    #expect(song.needsCatalogMatch)
    #expect(await loader.catalogLyrics(for: song, playing: .ext) == nil)
    #expect(await loader.catalogLyrics(for: song.forCatalogMatch(playbackDuration: 169), playing: .ext)?.lines.first?.text == "studio")
    #expect(await loader.catalogLyrics(for: song.forCatalogMatch(playbackDuration: 199), playing: .ext) == nil)
    #expect(song.duration == nil)
    for invalid in [0.0, -1, .nan, .infinity] {
        #expect(song.forCatalogMatch(playbackDuration: invalid).duration == nil)
    }
}

@Test func extensionCoverMatchKeepsTheExtensionIDAndOnlyFillsCoverLengthAndAlbum() async throws {
    // #8358: the cover comes from the catalog match, but the catalog IDs must not be written back:
    // they would rank ahead of the extension's own channel and take over its playback.
    let art = URL(string: "https://example.org/cover.jpg")!
    let catalog = FakeCatalog(platform: .netease) { _ in
        [MusicTrack(platform: .netease, songID: "1", title: "Night", artists: ["A"], album: "Catalog Album", duration: 180, artwork: art)]
    }
    let finder = MusicCompanionFinder(catalogs: [catalog])
    let song = MusicTrack(platform: .ext, songID: "py:2", title: "Night", artists: ["A"])
    #expect(await finder.find(song) == nil)
    let bare = song.forCatalogMatch(playbackDuration: 181)
    let wider = try #require(await finder.find(bare))
    #expect(wider.ids[.netease] == "1")
    let filled = bare.widenedByCatalogMatch(wider)
    #expect(filled.id == song.id)
    #expect(filled.ids == [.ext: "py:2"])
    #expect(filled.artwork == art && filled.album == "Catalog Album" && filled.duration == 181)
    // What the extension already listed is not overwritten.
    let own = URL(string: "https://example.org/own.jpg")!
    let listed = MusicTrack(platform: .ext, songID: "py:3", title: "Night", artists: ["A"], album: "Own Album", duration: 179, artwork: own)
    let kept = listed.widenedByCatalogMatch(wider)
    #expect(kept.artwork == own && kept.album == "Own Album" && kept.duration == 179 && kept.ids == [.ext: "py:3"])
    // A spider song still takes the fuller copy, catalogs and all.
    let spider = MusicTrack(platform: .spider, songID: "2", title: "Night", artists: ["A"])
    #expect(spider.widenedByCatalogMatch(wider).ids[.netease] == "1")
    #expect(!neteaseTrack("Night", ["A"], duration: 180).needsCatalogMatch)
}

/// A script can still be waiting on its own callback when the resolver times it out (#7953).
@Test func musicTimeoutDoesNotWaitForAnUncooperativeSource() async {
    let reply = Task { try await Task.sleep(for: .seconds(4)) }
    defer { reply.cancel() }
    let start = ContinuousClock.now
    await #expect(throws: MusicProviderError.timeout) {
        try await MusicHTTP.withTimeout(0.1) { try await reply.value }
    }
    #expect(ContinuousClock.now - start < .seconds(3))
}

@Test func theBudgetBoundsSlowChannels() async throws {
    let track = qqTrack("夜曲", ["周杰伦"], duration: 226.83, id: "001zMQr71F1Qo8")
    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(30))
        return stream("/flac/16/44100/226.83")
    }
    let start = Date()
    await #expect(throws: MusicProviderError.timeout) {
        try await resolver([slow], budget: 1).select(track, preference: .losslessPreferred)
    }
    // Far short of the channel's 30 seconds: 3 allowed was too close with the whole suite running.
    #expect(Date().timeIntervalSince(start) < 10)
}

/// #2531: slow companion catalogs run in parallel and stay inside the resolver's budget so a failing
/// song does not outrun iOS's background grace before skipping to the next song.
@Test func companionSearchRespectsTheSelectionBudget() async throws {
    let track = qqTrack("晴天", ["周杰伦"], duration: 269.4, id: "qq1")
    let missing = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.noResource }
    let slowCatalogs: [any MusicCatalogSource] = [MusicPlatform.netease, .migu, .kuwo].map { platform in
        FakeCatalog(platform: platform) { _ in
            try await Task.sleep(for: .seconds(10))
            return []
        }
    }
    let resolver = MusicResolver(routes: .test, providers: [missing], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: slowCatalogs), budget: 2.5)
    let start = Date()
    await #expect(throws: MusicProviderError.noResource) {
        _ = try await resolver.select(track, preference: .losslessPreferred)
    }
    // Inside the budget, short of the 6 seconds a lookup took before (#2531); 3.5 was too close with the whole suite running.
    #expect(Date().timeIntervalSince(start) < 5.5)
}

/// #2505: a QQ Music album's song lists only its QQ id. Its own channels timing out used the whole budget, so the
/// same recording on NetEase was never looked for and every song of the album was skipped in turn.
@Test func anAlbumSongWhoseChannelsTimeOutPlaysFromAnotherCatalog() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    // QQ's channel times out only once the lookup has asked NetEase and had a moment to come back: a fixed second
    // was too short for a lookup that waits half a second first, with the whole suite running.
    let searched = TestSignal()
    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        await searched.wait()
        try await Task.sleep(for: .seconds(1))
        throw MusicProviderError.timeout
    }
    // A fallback for QQ that never answers: before, it ran next and spent what was left of the budget.
    let stuck = FakeProvider(id: .hyw, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(30))
        return stream("/flac/16/44100/257")
    }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { id in
        #expect(id == "5257")
        return stream("/flac/16/44100/257.2")
    }
    let netease = FakeCatalog(platform: .netease) { _ in
        searched.fire()
        return [neteaseTrack("寻找", ["范玮琪"], duration: 257.1, id: "5257")]
    }
    let resolver = MusicResolver(routes: .test, providers: [slow, stuck, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]),
                                 lookupDelay: 0.5)
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .gdstudio && selection.track.ids[.netease] == "5257" && selection.track.ids[.qq] == "qqmid")
    // NetEase's first choice before QQ's fallback, as for a song found in both catalogs (owner 12-16: a slow source has
    // the next in the play order asked beside it). (A time limit here only measured how busy the Mac was.)
    #expect(selection.attempts.last?.candidate.provider == .gdstudio)
}

@Test(arguments: [true, false]) func foregroundAlternatePlaysBeforeTheSlowPreferredCatalog(alreadyMatched: Bool) async throws {
    try await checkForegroundAlternate(alreadyMatched: alreadyMatched, primaryCooling: false)
}

@Test func foregroundAlternateCanPreemptACoolingPreferredCatalogAfterMatching() async throws {
    try await checkForegroundAlternate(alreadyMatched: false, primaryCooling: true)
}

@Test(arguments: ["early", "fast", "preferred", "background", "alternateCooling"])
func onlyPendingForegroundLosslessOnlyWakesTheExistingMatcherEarly(_ scenario: String) async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let searches = SearchCount(), started = TestSignal(), health = MusicHealth(file: nil)
    let first = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        started.fire()
        // Under the eight seconds a channel has, well over the head start and the grace after it.
        if scenario != "fast" { try await Task.sleep(for: .seconds(6)) }
        return stream("/flac/16/44100/257")
    }
    let alternate = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream("/flac/16/44100/257") }
    if scenario == "alternateCooling" {
        let key = MusicHealth.key(MusicProviderID.gdstudio.rawValue, .netease, .resolve)
        await health.record(key, error: .timeout)
        await health.record(key, error: .timeout)
    }
    let matching = FakeCatalog(platform: .netease) { _ in
        await started.wait()
        searches.add()
        return [neteaseTrack("寻找", ["范玮琪"], duration: 257, id: "5257")]
    }
    // No fixed total time: the lookup's own delay is a minute, so only the early start can search in time.
    let resolver = MusicResolver(routes: .test, providers: [first, alternate], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: health, companions: MusicCompanionFinder(catalogs: [matching]), lookupDelay: 60)
    let choice = try await resolver.select(track, preference: scenario == "preferred" ? .losslessPreferred : .losslessOnly,
                                           hedgeSlowLX: scenario != "background")
    // Owner 12-16: the song about to play, whatever the quality wanted, has the next source asked once the first is slow.
    let hedged = scenario == "early" || scenario == "preferred"
    #expect(searches.count == (hedged ? 1 : 0))
    #expect(choice.candidate.provider == (hedged ? .gdstudio : .vkeys))
}

@Test(arguments: [true, false])
func foregroundAlternateSkipsAnExhaustedMatchedChannel(healthyAlreadyMatched: Bool) async throws {
    var track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    track.ids[.netease] = "5257"
    if healthyAlreadyMatched { track.ids[.migu] = "miguid" }
    let health = MusicHealth(file: nil), searches = SearchCount(), exhaustedCalls = SearchCount()
    let limit = try #require(MusicHealth.budget(MusicProviderID.gdstudio.rawValue))
    for _ in 0..<limit { try await health.admit(MusicProviderID.gdstudio.rawValue) }
    let primary = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(6))
        return stream("/flac/16/44100/257")
    }
    let exhausted = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in
        exhaustedCalls.add()
        return stream("/flac/16/44100/257")
    }
    let healthy = FakeProvider(id: .lx, platforms: [.migu]) { id in
        #expect(id == "miguid")
        return stream("/flac/16/44100/257")
    }
    let matching = FakeCatalog(platform: .migu) { _ in
        searches.add()
        return [MusicTrack(platform: .migu, songID: "miguid", title: "寻找", artists: ["范玮琪"], duration: 257)]
    }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.netease, .gdstudio), .init(.migu, .lx)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [primary, exhausted, healthy], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: health, companions: MusicCompanionFinder(catalogs: [matching]), lookupDelay: 60)
    let choice = try await resolver.select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.platform == .migu)
    #expect(exhaustedCalls.count == 0)
    #expect(searches.count == (healthyAlreadyMatched ? 0 : 1))
}

private func checkForegroundAlternate(alreadyMatched: Bool, primaryCooling: Bool) async throws {
    var track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    if alreadyMatched { track.ids[.netease] = "5257" }
    let started = TestSignal(), health = MusicHealth(file: nil)
    if primaryCooling {
        let key = MusicHealth.key(MusicProviderID.vkeys.rawValue, .qq, .resolve)
        await health.record(key, error: .timeout)
        await health.record(key, error: .timeout)
        #expect(await health.failing(key))
    }
    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        started.fire()
        try await Task.sleep(for: .seconds(30))
        return stream("/flac/16/44100/257")
    }
    let alternate = FakeProvider(id: .gdstudio, platforms: [.netease]) { id in
        #expect(id == "5257")
        return stream("/flac/16/44100/257")
    }
    let matching = FakeCatalog(platform: .netease) { _ in
        await started.wait()
        return [neteaseTrack("寻找", ["范玮琪"], duration: 257, id: "5257")]
    }
    var routes = MusicRoutes.test
    routes.primaries = 0
    let resolver = MusicResolver(routes: routes, providers: [slow, alternate], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: health, companions: MusicCompanionFinder(catalogs: [matching]), lookupDelay: 0)
    let choice = try await resolver.select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .gdstudio && choice.track.ids[.netease] == "5257")
    #expect(choice.attempts.map(\.candidate.provider) == [.gdstudio])
    #expect(choice.untried.contains { $0.provider == .vkeys && $0.songID == "qqmid" })
}

@Test(.timeLimit(.minutes(1))) func foregroundWinnerPreservesNewlyMatchedRecoveryChannels() async throws {
    var track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    track.ids[.netease] = "5257"
    let miguAnswered = TestSignal()
    let primary = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(30))
        return stream("/flac/16/44100/257")
    }
    let netease = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in
        await miguAnswered.wait()
        return stream("/flac/16/44100/257")
    }
    let migu = FakeProvider(id: .lx, platforms: [.migu]) { _ in
        Issue.record("A newly matched recovery channel was tried before the known alternate")
        return stream("/flac/16/44100/257")
    }
    let matching = FakeCatalog(platform: .migu) { _ in
        defer { miguAnswered.fire() }
        return [MusicTrack(platform: .migu, songID: "miguid", title: "寻找", artists: ["范玮琪"], duration: 257)]
    }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.netease, .gdstudio), .init(.migu, .lx)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [primary, netease, migu], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [matching]), lookupDelay: 0)
    let choice = try await resolver.select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.platform == .netease && choice.probe.format.isLossless)
    #expect(choice.attempts.map(\.candidate.platform) == [.netease])
    #expect(choice.untried.map(\.platform) == [.qq, .migu])
    #expect(choice.untried.last?.songID == "miguid")
}

@Test(arguments: ["lossy", "preview", "different", "cooling"])
func foregroundAlternateCannotDisplaceQQWithAnUnverifiedResult(scenario: String) async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(4))
        return stream("/flac/16/44100/257")
    }
    let calls = SearchCount(), health = MusicHealth(file: nil)
    let alternate = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in
        calls.add()
        return switch scenario {
        case "lossy": stream("/mp3/257")
        case "preview": stream("/flac/16/44100/30")
        default: stream("/flac/16/44100/257")
        }
    }
    if scenario == "cooling" {
        await health.record(MusicHealth.key(MusicProviderID.gdstudio.rawValue, .netease, .resolve), error: .rateLimited(until: Date().addingTimeInterval(60)))
    }
    let matching = FakeCatalog(platform: .netease) { _ in
        [neteaseTrack(scenario == "different" ? "寻找 (Live)" : "寻找", ["范玮琪"], duration: 257, id: "5257")]
    }
    let resolver = MusicResolver(routes: .test, providers: [slow, alternate], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: health, companions: MusicCompanionFinder(catalogs: [matching]), lookupDelay: 0)
    let choice = try await resolver.select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .vkeys && choice.probe.format.isLossless)
    #expect(calls.count == (scenario == "different" || scenario == "cooling" ? 0 : 1))
    // Asked beside the slow first channel (its answer kept in the attempts), or left for recovery.
    let kept = choice.untried.contains { $0.provider == .gdstudio } || choice.attempts.contains { $0.candidate.provider == .gdstudio }
    #expect(kept == (scenario != "different"))
}

/// A channel that answers before the lookup's delay is up never waits for it, and no catalog is searched: a search
/// for every song played or prepared is more than the catalogs allow (#2662). The delay is one no busy Mac outlasts:
/// at one second, the whole suite running made the channel itself take longer, and the lookup then rightly searched.
@Test func aFastChannelNeverSearchesTheOtherCatalogs() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/flac/16/44100/257") }
    let searches = SearchCount()
    let netease = FakeCatalog(platform: .netease) { _ in
        searches.add()
        return [neteaseTrack("寻找", ["范玮琪"], duration: 257.1, id: "5257")]
    }
    let resolver = MusicResolver(routes: .test, providers: [vkeys], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]), lookupDelay: 60)
    let start = Date()
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .vkeys && selection.track.ids.count == 1)
    #expect(Date().timeIntervalSince(start) < 30)
    #expect(searches.count == 0)
}

/// A lookup under way when a channel answers is cancelled with the selection, so it never outlives it. (Its delay's
/// part is above; here the lookup starts at once and the channel answers only once it is asking.)
@Test(.timeLimit(.minutes(1))) func aChannelThatAnswersCancelsTheLookupUnderWay() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let asking = TestSignal(), stopped = TestSignal()
    let netease = FakeCatalog(platform: .netease) { _ in
        asking.fire()
        do { try await Task.sleep(for: .seconds(60)) } catch { stopped.fire(); throw error }
        return []
    }
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        await asking.wait()
        return stream("/flac/16/44100/257")
    }
    let resolver = MusicResolver(routes: .test, providers: [vkeys], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]), lookupDelay: 0)
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .vkeys && selection.track.ids.count == 1)
    // Stopped by the selection, not by the search's own 6-second limit.
    let returned = ContinuousClock.now
    await stopped.wait()
    #expect(ContinuousClock.now - returned < .seconds(5))
}

/// A song's own channel answering after the lookup found it in another catalog keeps that catalog's channels untried,
/// so a stream that then gives no sound can move to them instead of the song being skipped (#4837).
@Test(.timeLimit(.minutes(1))) func aLateAnswerKeepsTheOtherCatalogsChannels() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let searched = TestSignal()
    let netease = FakeCatalog(platform: .netease) { _ in
        searched.fire()
        return [neteaseTrack("寻找", ["范玮琪"], duration: 257.1, id: "5257")]
    }
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        await searched.wait()
        try await Task.sleep(for: .seconds(1))
        return stream("/flac/16/44100/257")
    }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream("/flac/16/44100/257.2") }
    let resolver = MusicResolver(routes: .test, providers: [vkeys, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]), lookupDelay: 0)
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .vkeys)
    #expect(selection.untried.contains { $0.provider == .gdstudio && $0.platform == .netease && $0.songID == "5257" })
}

/// With no other channel left to ask, the lookup starts at once instead of waiting out its delay.
@Test func theLookupStartsAtOnceWhenNoChannelIsLeft() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.noResource }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream("/flac/16/44100/257.2") }
    let netease = FakeCatalog(platform: .netease) { _ in [neteaseTrack("寻找", ["范玮琪"], duration: 257.1, id: "5257")] }
    let resolver = MusicResolver(routes: .test, providers: [vkeys, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]), lookupDelay: 60)
    let start = Date()
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .gdstudio && selection.track.ids[.netease] == "5257")
    // Far from the delay: with the default 2.5 seconds, a busy Mac took longer than the 2 allowed.
    #expect(Date().timeIntervalSince(start) < 30)
}

/// Something one task waits for and another sets, so a test orders its fakes without the clock.
private final class TestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func fire() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            fired = true
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }
    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock { () -> Bool in
                if fired { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

private final class SearchCount: @unchecked Sendable {
    private let lock = NSLock()
    private var searches = 0
    func add() { lock.withLock { searches += 1 } }
    var count: Int { lock.withLock { searches } }
}

/// Only FLAC streams play with exact timing (#2346, #2605): AVFoundation seeks them by their share of the bytes otherwise,
/// and after a seek the song's end never comes. The others keep their quick start.
@Test func onlyFlacStreamsAskForExactTiming() {
    #expect(MusicCodec.flac.needsPreciseTiming)
    for codec in [MusicCodec.alac, .wav, .aac, .mp3, .vorbis, .opus, .unknown] { #expect(!codec.needsPreciseTiming) }
}

@Test func cancellingASelectionBlamesNoChannel() async throws {
    let health = MusicHealth(file: nil)
    let track = qqTrack("青花瓷", ["周杰伦"], duration: 239.35, id: "002qU5aY3Qu24y")
    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(5))
        return stream("/flac/16/44100/239.35")
    }
    let task = Task { try await resolver([slow], health: health).select(track, preference: .losslessPreferred) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    _ = await task.result
    #expect(!(await health.failing(MusicHealth.key("vkeys", .qq, .resolve))))
    for _ in 0..<3 { await health.record(MusicHealth.key("vkeys", .qq, .resolve), error: .cancelled) }
    #expect(!(await health.failing(MusicHealth.key("vkeys", .qq, .resolve))))
}

@Test func expiredAddressesResolveAgainOnce() async throws {
    let track = qqTrack("那天下雨了", ["周杰伦"], duration: 223.33, id: "0044SaFh0apuR2")
    let counter = Counter()
    let vkeys = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        stream("/flac/24/48000/223.33?n=\(counter.next())")
    }
    let resolver = resolver([vkeys])
    let cache = MusicStreamCache()
    let first = try await resolver.select(track, preference: .losslessPreferred, cache: cache)
    // Within one playback the address is reused...
    let again = try await resolver.select(track, preference: .losslessPreferred, cache: cache)
    #expect(again.stream.url == first.stream.url)
    // ...until it fails, when the same channel is asked again.
    let refreshed = try await resolver.refresh(first.candidate, track: track, preference: .losslessPreferred, cache: cache)
    #expect(refreshed.stream.url != first.stream.url)
    #expect(MusicRecovery.canResume(from: first.probe, to: refreshed.probe))
}

@Test func refreshRejectsLossyAudioOnlyWhenThePreferenceRequiresLossless() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let lossy = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/mp3/257") }
    let resolver = resolver([lossy])
    let candidate = try #require(resolver.candidates(for: track).first)
    await #expect(throws: MusicProviderError.notLossless) {
        try await resolver.refresh(candidate, track: track, preference: .losslessOnly, cache: MusicStreamCache())
    }
    let choice = try await resolver.refresh(candidate, track: track, preference: .losslessPreferred, cache: MusicStreamCache())
    #expect(choice.degraded && !choice.probe.format.isLossless)
}

@Test(arguments: ["complete", "unknown", "lossy", "preview"])
func losslessRecoverySwitchRequiresAVerifiedCompleteStream(profile: String) async throws {
    var track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    track.ids[.netease] = "netease-id"
    let response: (path: String, failure: MusicProviderError?) = switch profile {
    case "unknown": ("/flac/16/44100/0", .notLossless)
    case "lossy": ("/mp3/257", .notLossless)
    case "preview": ("/flac/16/44100/30", .preview(30))
    default: ("/flac/16/44100/257", nil)
    }
    let requests = Counter()
    let primary = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        guard requests.next() == 1 else { throw MusicProviderError.noResource }
        return stream("/flac/16/44100/257")
    }
    let backup = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream(response.path) }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.netease, .gdstudio)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [primary, backup], prober: .init(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil))
    let cache = MusicStreamCache()
    let playing = try await resolver.select(track, preference: .losslessOnly, cache: cache)
    var recovery = MusicRecovery()
    #expect(recovery.next(failed: playing.candidate, untried: playing.untried) == .refresh(playing.candidate))
    await #expect(throws: MusicProviderError.noResource) {
        try await resolver.refresh(playing.candidate, track: track, preference: .losslessOnly, cache: cache, requireCompleteLossless: true)
    }
    guard case .switchTo(let alternate) = recovery.next(failed: playing.candidate, untried: playing.untried) else {
        Issue.record("Expected the backup channel after the refresh failed")
        return
    }
    if let failure = response.failure {
        await #expect(throws: failure) {
            try await resolver.refresh(alternate, track: track, preference: .losslessOnly, cache: cache, requireCompleteLossless: true)
        }
    } else {
        let restored = try await resolver.refresh(alternate, track: track, preference: .losslessOnly, cache: cache, requireCompleteLossless: true)
        #expect(restored.probe.format.isLossless && restored.probe.completeness == .complete)
    }
}

@Test func losslessRecoveryCanTryAnotherSourceWithinTheSameChannel() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257)
    let lx = SourcesProvider(sources: [("lx:unknown", "/flac/16/44100/0"), ("lx:lossy", "/mp3/257"), ("lx:full", "/flac/16/44100/257")])
    let resolver = resolver([lx])
    let candidate = try #require(resolver.candidates(for: track).first)
    let recovered = try await resolver.refresh(candidate, track: track, preference: .losslessOnly, cache: MusicStreamCache(),
                                               requireCompleteLossless: true)
    #expect(recovered.stream.upstream == "lx:full")
    #expect(recovered.probe.format.isLossless && recovered.probe.completeness == .complete)
}

/// A song without a known length never has a complete probe: Lossless Only recovery still refreshes it with lossless
/// audio, and still refuses lossy audio.
@Test func losslessRecoveryOfASongWithoutALengthNeedsLosslessOnly() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: nil)
    let flac = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/flac/16/44100/257") }
    let candidate = try #require(resolver([flac]).candidates(for: track).first)
    let recovered = try await resolver([flac]).refresh(candidate, track: track, preference: .losslessOnly, cache: MusicStreamCache(),
                                                       requireCompleteLossless: true)
    #expect(recovered.probe.format.isLossless && recovered.probe.completeness == .unknown)
    let lossy = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/mp3/257") }
    await #expect(throws: MusicProviderError.notLossless) {
        try await resolver([lossy]).refresh(candidate, track: track, preference: .losslessOnly, cache: MusicStreamCache(),
                                            requireCompleteLossless: true)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Test func recoveryRefreshesThenSwitchesThenStops() {
    let a = MusicCandidate(platform: .qq, songID: "x", provider: .vkeys)
    let b = MusicCandidate(platform: .netease, songID: "1", provider: .gdstudio)
    var recovery = MusicRecovery()
    #expect(recovery.next(failed: a, untried: [b]) == .refresh(a))
    #expect(recovery.next(failed: a, untried: [b]) == .switchTo(b))
    #expect(recovery.next(failed: b, untried: []) == .giveUp)
    var single = MusicRecovery()
    #expect(single.next(failed: a, untried: []) == .refresh(a))
    #expect(single.next(failed: a, untried: []) == .giveUp)

    let short = MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 223.3, evidence: [.header])
    var other = short; other.duration = 260
    var unknown = short; unknown.duration = nil
    #expect(MusicRecovery.canResume(from: short, to: short))
    #expect(!MusicRecovery.canResume(from: short, to: other))
    #expect(!MusicRecovery.canResume(from: short, to: unknown))
    // #2531: before sound starts, a fallback channel starts cleanly from 0 even when duration is unknown.
    #expect(MusicRecovery.canContinue(at: 0, from: short, to: unknown))
    #expect(MusicRecovery.canContinue(at: 0, from: short, to: other))
    #expect(!MusicRecovery.canContinue(at: 30, from: short, to: unknown))
    #expect(!MusicRecovery.canContinue(at: 30, from: short, to: other))
    #expect(MusicRecovery.canContinue(at: 30, from: short, to: short))
}

@Test func theNextSongIsPreparedEarlyAndUsedOnlyWhileFresh() {
    #expect(MusicPreparedSelection.isDue(position: 100, duration: 240))
    #expect(MusicPreparedSelection.isDue(position: 216, duration: 240))
    #expect(MusicPreparedSelection.isDue(position: 230, duration: nil))
    #expect(!MusicPreparedSelection.isDue(position: .nan, duration: 240))

    let track = MusicTrack(platform: .qq, songID: "n", title: "晴天", artists: ["周杰伦"], duration: 269)
    let probe = MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 269, evidence: [.header])
    let now = Date()
    func prepared(expires: Date?) -> MusicPreparedSelection {
        let stream = ResolvedMusicStream(url: URL(string: "https://example.com/a.flac")!, expiresAt: expires)
        let selection = MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: .qq, songID: "n", provider: .vkeys),
                                               stream: stream, probe: probe, degraded: false, attempts: [], untried: [])
        return MusicPreparedSelection(trackID: track.id, selection: selection, cache: MusicStreamCache(), preparedAt: now)
    }
    let ready = prepared(expires: nil)
    #expect(ready.usable(for: track.id, now: now.addingTimeInterval(30)))
    #expect(!ready.usable(for: "other", now: now))
    // Paused near the end for minutes: the song is searched for again.
    #expect(!ready.usable(for: track.id, now: now.addingTimeInterval(MusicPreparedSelection.lifetime + 1)))
    // An address about to expire is not used.
    #expect(!prepared(expires: now.addingTimeInterval(40)).usable(for: track.id, now: now.addingTimeInterval(20)))
}

// MARK: - Health and budgets

@Test func gdBudgetAllowsFiftyRequestsPerFiveMinutes() async throws {
    let health = MusicHealth(file: nil), now = Date()
    for second in 0..<50 { try await health.admit("gdstudio", now: now.addingTimeInterval(Double(second))) }
    do {
        try await health.admit("gdstudio", now: now.addingTimeInterval(60))
        Issue.record("51st request admitted")
    } catch {
        #expect(error == .rateLimited(until: now.addingTimeInterval(300)))
    }
    // The window slides: the first request leaves it after five minutes.
    try await health.admit("gdstudio", now: now.addingTimeInterval(300.5))
    // Other services are not limited here.
    for _ in 0..<100 { try await health.admit("vkeys", now: now) }
}

@Test func cooldownsFollowTheKindOfFailure() async {
    let health = MusicHealth(file: nil), now = Date()
    let key = MusicHealth.key("gdstudio", .netease, .resolve)
    // A song a channel lacks, or this device being offline, never cools it down.
    for _ in 0..<5 {
        await health.record(key, error: .noResource, now: now)
        await health.record(key, error: .network("offline"), now: now)
        await health.record(key, error: .preview(60), now: now)
    }
    #expect(await health.coolingUntil(key, now: now) == nil)
    // Retry-After is honoured.
    await health.record(key, error: .rateLimited(until: now.addingTimeInterval(600)), now: now)
    #expect(await health.coolingUntil(key, now: now) == now.addingTimeInterval(600))
    #expect(await health.coolingUntil(key, now: now.addingTimeInterval(601)) == nil)
    // One timeout is noted; two in a row start a cooldown; a success clears it.
    let other = MusicHealth.key("vkeys", .qq, .resolve)
    await health.record(other, error: .timeout, now: now)
    #expect(await health.coolingUntil(other, now: now) == nil)
    await health.record(other, error: .timeout, now: now)
    #expect(await health.coolingUntil(other, now: now) != nil)
    await health.record(other, error: nil, now: now)
    #expect(await health.coolingUntil(other, now: now) == nil)
    // Search failures say nothing about playback.
    await health.record(MusicHealth.key("qq", .qq, .search), error: .upstreamRisk, now: now)
    #expect(await health.coolingUntil(MusicHealth.key("vkeys", .qq, .resolve), now: now) == nil)
    let response = MusicHTTPResponse(status: 429, headers: ["retry-after": "120"], body: Data())
    #expect(response.retryAfter(now: now) == now.addingTimeInterval(120))
}

// MARK: - Search

private struct FakeCatalog: MusicCatalogSource {
    let platform: MusicPlatform
    let handler: @Sendable (String) async throws -> [MusicTrack]
    func search(_ query: String, page: Int) async throws -> [MusicTrack] { try await handler(query) }
}

@MainActor @Test func aLateAnswerNeverReplacesNewerResults() async throws {
    let qq = FakeCatalog(platform: .qq) { query in
        // The first query's answer arrives after the second query's.
        try? await Task.sleep(for: .milliseconds(query == "晴天" ? 400 : 10))
        return [qqTrack(query, ["周杰伦"], duration: 200, id: query)]
    }
    let netease = FakeCatalog(platform: .netease) { _ in throw MusicProviderError.rateLimited(until: nil) }
    let model = MusicSearchModel(catalogs: [qq, netease], health: MusicHealth(file: nil))
    model.search("晴天", immediately: true)
    try await Task.sleep(for: .milliseconds(50))
    model.search("稻香 周杰伦", immediately: true)
    try await Task.sleep(for: .milliseconds(500))
    try await settle(model)
    #expect(model.results.map(\.title) == ["稻香 周杰伦"])
    #expect(!model.busy)
    // One catalog failing is reported, but the search still has results.
    #expect(model.failures[.netease] != nil && !model.failed && !model.empty)
}

@MainActor @Test func searchFindsTheDirectHitAcrossCatalogs() async throws {
    let qq = FakeCatalog(platform: .qq) { _ in [qqTrack("江南", ["林俊杰"], duration: 267, id: "q", album: "第二天堂")] }
    let netease = FakeCatalog(platform: .netease) { _ in
        [neteaseTrack("江南", ["林俊杰"], duration: 267.9, id: "108914"), neteaseTrack("江南 (Live)", ["林俊杰"], duration: 268, id: "108779")]
    }
    let model = MusicSearchModel(catalogs: [qq, netease], health: MusicHealth(file: nil))
    model.search("江南 林俊杰")
    try await Task.sleep(for: .milliseconds(400))
    try await settle(model)
    #expect(model.results.count == 2)
    #expect(model.results.first?.ids == [.qq: "q", .netease: "108914"])
    #expect(model.directHit?.id == "qq:q")
    let empty = MusicSearchModel(catalogs: [FakeCatalog(platform: .qq) { _ in [] }], health: MusicHealth(file: nil))
    empty.search("zzzz", immediately: true)
    try await settle(empty)
    #expect(empty.empty && !empty.failed)
}

@Test func musicPlaysAgainAfterAnInterruptionOnlyWhenTheSystemPausedIt() {
    let start = Date(timeIntervalSince1970: 1_000)
    // Playing when the alarm rings: plays again when the system allows it and nothing else started it meanwhile.
    var playing = MusicInterruption()
    playing.began(playing: true, now: start)
    let answer1 = playing.ended(shouldResume: true, paused: true)
    #expect(answer1)
    let answer2 = playing.ended(shouldResume: true, paused: true)
    #expect(!answer2)
    // The player's own pause can arrive just before the notice.
    var late = MusicInterruption()
    late.systemPaused(now: start)
    late.began(playing: false, now: start.addingTimeInterval(0.2))
    let answer3 = late.ended(shouldResume: true, paused: true)
    #expect(answer3)
    // Paused by the viewer, stopped long before, not allowed by the system, or already playing: stays as it is.
    var viewer = MusicInterruption()
    viewer.systemPaused(now: start); viewer.viewerPaused()
    viewer.began(playing: false, now: start.addingTimeInterval(0.2))
    let answer4 = viewer.ended(shouldResume: true, paused: true)
    #expect(!answer4)
    var unplugged = MusicInterruption()
    unplugged.systemPaused(now: start)
    unplugged.began(playing: false, now: start.addingTimeInterval(600))
    let answer5 = unplugged.ended(shouldResume: true, paused: true)
    #expect(!answer5)
    var refused = MusicInterruption()
    refused.began(playing: true, now: start)
    let answer6 = refused.ended(shouldResume: false, paused: true)
    #expect(!answer6)
    var resumed = MusicInterruption()
    resumed.began(playing: true, now: start)
    let answer7 = resumed.ended(shouldResume: true, paused: false)
    #expect(!answer7)
    var pausedMeanwhile = MusicInterruption()
    pausedMeanwhile.began(playing: true, now: start)
    pausedMeanwhile.viewerPaused()
    let answer8 = pausedMeanwhile.ended(shouldResume: true, paused: true)
    #expect(!answer8)
}

/// Waits for a search to finish, up to 5 seconds: fixed sleeps were too short with the whole suite running.
@MainActor func settle(_ model: MusicSearchModel) async throws {
    try await Task.sleep(for: .milliseconds(20))
    for _ in 0..<250 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
}

/// #979: with no subscription listing music channels, a song the LX Music sources can't play says what is missing,
/// not the last source's timeout.
@Test func noListedChannelsSayWhatIsMissing() async throws {
    let slow = FakeProvider(id: .lx, platforms: [.qq]) { _ in throw MusicProviderError.timeout }
    var unlisted = resolver([slow]); unlisted.channelsListed = false
    await #expect(throws: MusicProviderError.noChannels) {
        _ = try await unlisted.select(qqTrack("晴天", ["周杰伦"], duration: 269), preference: .high)
    }
    var nothing = resolver([]); nothing.channelsListed = false
    await #expect(throws: MusicProviderError.noChannels) {
        _ = try await nothing.select(qqTrack("晴天", ["周杰伦"], duration: 269), preference: .high)
    }
    // #1206: the queue tells "LX Music sources had nothing" from "no channel at all".
    #expect(unlisted.hasChannels && !nothing.hasChannels)
    // A listed channel that times out still says so.
    await #expect(throws: MusicProviderError.timeout) {
        _ = try await resolver([slow]).select(qqTrack("晴天", ["周杰伦"], duration: 269), preference: .high)
    }
    // An LX Music source that plays is enough on its own.
    let lx = FakeProvider(id: .lx, platforms: [.qq]) { _ in stream("/mp3/269") }
    var playing = resolver([lx]); playing.channelsListed = false
    let selection = try await playing.select(qqTrack("晴天", ["周杰伦"], duration: 269), preference: .high)
    #expect(selection.candidate.provider == .lx)
}

/// #1309: LX sources out of requests made a queue skip three songs and stop on "no music channels". The limit is the
/// reason, with when it ends, even when it was the other catalog's channel that ran out.
@Test func channelsOutOfRequestsSayWhenTheyAnswerAgain() async throws {
    let until = Date().addingTimeInterval(20)
    let track = qqTrack("倒强", ["五月天"], duration: 271.2, id: "qqmid")
    let limited = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.rateLimited(until: until) }
    var direct = resolver([limited]); direct.channelsListed = false
    await #expect(throws: MusicProviderError.rateLimited(until: until)) { try await direct.select(track, preference: .high) }

    let slow = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in throw MusicProviderError.timeout }
    let gd = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in throw MusicProviderError.rateLimited(until: until) }
    let netease = FakeCatalog(platform: .netease) { _ in [neteaseTrack("倒强", ["五月天"], duration: 271.0, id: "386175")] }
    var wider = MusicResolver(routes: .test, providers: [slow, gd], prober: MusicProber(transport: audioTransport(), inspector: nil),
                              health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [netease]))
    wider.channelsListed = false
    await #expect(throws: MusicProviderError.rateLimited(until: until)) { try await wider.select(track, preference: .high) }
}

/// #1374: an LX source that keeps failing for a catalog is asked after the others until it cools down, and its first
/// answer puts it back in the listener's order.
@Test func failingLXSourcesAreAskedLast() async throws {
    let health = MusicHealth(file: nil)
    func source(_ name: String) -> LXSource { LXSource(info: LXSourceInfo(name: name), sources: ["tx": ["128k"]], origin: nil) }
    let first = source("first"), second = source("second"), third = source("third")
    let provider = try #require(LXMusicProvider(sources: [first, second, third], health: health))
    #expect(await provider.ordered(for: .qq).map(\.info.name) == ["first", "second", "third"])
    let key = LXMusicProvider.healthKey(first, .qq)
    await health.record(key, error: .timeout)
    #expect(await provider.ordered(for: .qq).map(\.info.name) == ["first", "second", "third"])
    await health.record(key, error: .timeout)
    #expect(await provider.ordered(for: .qq).map(\.info.name) == ["second", "third", "first"])
    // Only for that catalog, and shown on the source's page.
    #expect(await provider.ordered(for: .netease).map(\.info.name) == ["first", "second", "third"])
    #expect(await health.coolingUntil(prefix: LXMusicProvider.upstream(first) + "|") != nil)
    #expect(await health.coolingUntil(prefix: LXMusicProvider.upstream(second) + "|") == nil)
    await health.record(key, error: nil)
    #expect(await provider.ordered(for: .qq).map(\.info.name) == ["first", "second", "third"])
}

// MARK: - Cover sizes

@Test func extensionAndSpiderCountAsAddedChannelsNotJustLX() {
    // #979: with only LX a miss says a channel subscription is missing. But an enabled music extension or marked
    // spider is a channel the listener added too (#6643): a failure there must show its real cause, not claim that
    // no subscription lists music channels.
    let lx = EmptyMusicProvider(id: .lx, platforms: [])
    let ext = EmptyMusicProvider(id: .extension, platforms: [])
    let spider = EmptyMusicProvider(id: .spider, platforms: [])
    let listed = EmptyMusicProvider(id: .vkeys, platforms: [])

    #expect(!MusicResolver.listsChannels(besidesLX: []))
    #expect(!MusicResolver.listsChannels(besidesLX: [lx]))
    #expect(MusicResolver.listsChannels(besidesLX: [ext]))
    #expect(MusicResolver.listsChannels(besidesLX: [spider]))
    #expect(MusicResolver.listsChannels(besidesLX: [listed]))
    #expect(MusicResolver.listsChannels(besidesLX: [lx, ext]))
    #expect(MusicResolver.listsChannels(besidesLX: [lx, spider]))
    #expect(MusicResolver.listsChannels(besidesLX: [ext, spider, lx]))
}

@Test func coversAskTheCDNForTheSideTheyAreDrawnAt() throws {
    // QQ serves up to 800 (1000 answered 404 in testing, 2026-11-30).
    let qq = try #require(URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M0000024bjiL2aocxT.jpg"))
    #expect(MusicCovers.upscaled(qq, side: 1020)?.path == "/music/photo_new/T002R800x800M0000024bjiL2aocxT.jpg")
    // Only some sides between: an iPhone album header (150 pt at 3x) asks 500, not 450, which 404s and left it blank.
    #expect(MusicCovers.upscaled(qq, side: 450)?.path == "/music/photo_new/T002R500x500M0000024bjiL2aocxT.jpg")
    #expect(MusicCovers.upscaled(qq, side: 520)?.path == "/music/photo_new/T002R800x800M0000024bjiL2aocxT.jpg")
    #expect(MusicCovers.upscaled(qq, side: 500)?.path == "/music/photo_new/T002R500x500M0000024bjiL2aocxT.jpg")
    #expect(MusicCovers.upscaled(qq, side: 200) == qq)
    // NetEase answers its size query up to the source image.
    let netease = try #require(URL(string: "https://p1.music.126.net/6y-UleORITEDbvrOLV0Q8A==/5639395138885805.jpg?param=300y300"))
    #expect(MusicCovers.upscaled(netease, side: 450)?.query == "param=450y450")
    // Already big enough, from another host, or no cover at all: unchanged.
    let big = try #require(URL(string: "https://y.gtimg.cn/music/photo_new/T002R800x800M0000024bjiL2aocxT.jpg"))
    #expect(MusicCovers.upscaled(big, side: 450) == big)
    let other = try #require(URL(string: "https://example.com/cover.jpg"))
    #expect(MusicCovers.upscaled(other, side: 800) == other)
    #expect(MusicCovers.upscaled(nil, side: 800) == nil)
}

@Test func failureSummaryNamesChannelAndReason() {
    let a = MusicAttempt(candidate: MusicCandidate(platform: .qq, songID: "1", provider: MusicProviderID(rawValue: "chanA")),
                         outcome: .failed(.invalidResponse("x")), seconds: 1)
    let b = MusicAttempt(candidate: MusicCandidate(platform: .netease, songID: "2", provider: MusicProviderID(rawValue: "chanB")),
                         outcome: .failed(.authRequired), seconds: 1)
    let summary = MusicAttempt.failureSummary([a, b])
    #expect(summary?.contains("chanA") == true)
    #expect(summary?.contains("chanB") == true)
    #expect(summary?.contains(MusicProviderError.invalidResponse("x").localizedDescription) == true)
    #expect(summary?.contains(MusicProviderError.authRequired.localizedDescription) == true)
    #expect(MusicAttempt.failureSummary([]) == nil)
}

// MARK: - HLS (#6981)

/// Serves fixed text bodies by path over HTTP on 127.0.0.1, one request per connection.
private final class PlaylistOrigin: @unchecked Sendable {
    private let listener: NWListener
    private let routes: [String: String]
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/")! }

    private init(_ listener: NWListener, routes: [String: String]) { self.listener = listener; self.routes = routes }
    deinit { listener.cancel() }

    static func start(_ routes: [String: String]) async throws -> PlaylistOrigin {
        let listener = try NWListener(using: .tcp, on: .any)
        let origin = PlaylistOrigin(listener, routes: routes)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { request, _, _, _ in
                let line = String(decoding: request ?? Data(), as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map { String($0.split(separator: "?")[0]) } ?? ""
                let body = Data((routes[path] ?? "").utf8)
                let status = routes[path] == nil ? "404 Not Found" : "200 OK"
                let head = "HTTP/1.1 \(status)\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Flag: @unchecked Sendable { var done = false }
            let flag = Flag()
            listener.stateUpdateHandler = { state in
                guard !flag.done else { return }
                if case .ready = state { flag.done = true; continuation.resume() }
                if case .failed(let error) = state { flag.done = true; continuation.resume(throwing: error) }
            }
            listener.start(queue: DispatchQueue(label: "music.hls.fixture"))
        }
        return origin
    }
}

@Test func probeTakesAnHLSPlaylistByTheAudioItsVariantsName() async throws {
    // A spider's song as HLS (#6981): the video player played it, while the music player's probe found no header it
    // knew and no audio track (HLS lists none before it plays), and said the format was unsupported.
    let media = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        + (0..<5).map { "#EXTINF:6.0,\nsegment\($0).ts\n" }.joined() + "#EXT-X-ENDLIST\n"
    let master = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-STREAM-INF:BANDWIDTH=139585,CODECS=\"mp4a.40.2\"\nmedia.m3u8\n"
    let origin = try await PlaylistOrigin.start(["/master.m3u8": master, "/media.m3u8": media])
    let song = ResolvedMusicStream(url: origin.url.appending(path: "master.m3u8"))
    let result = try await MusicProber(transport: URLSessionMusicTransport()).probe(song, expected: 30)
    #expect(result.format.codec == .aac)
    #expect(result.evidence == [.decoder])
    #expect(abs((result.duration ?? 0) - 30) < 0.5)
    #expect(result.completeness == .complete)
}

@Test func probeTakesAnHLSMediaPlaylistWithoutNamingItsCodec() async throws {
    // The same song as a media playlist alone, as a music extension returns it: no variants to name the
    // codec and no tracks before it plays, so it was turned away as an unsupported format although the
    // player plays it. The playlist's own EXTINF lengths give the duration; the codec stays unknown
    // rather than guessed AAC from the .ts segment names.
    let media = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
        + (0..<5).map { "#EXTINF:6.0,\nsegment\($0).ts\n" }.joined() + "#EXT-X-ENDLIST\n"
    let origin = try await PlaylistOrigin.start(["/media.m3u8": media])
    let song = ResolvedMusicStream(url: origin.url.appending(path: "media.m3u8"))
    let result = try await MusicProber(transport: URLSessionMusicTransport()).probe(song, expected: 30)
    #expect(result.format.codec == .unknown && !result.format.isLossless)
    #expect(result.evidence.contains(.playlist))
    #expect(abs((result.duration ?? 0) - 30) < 0.5)
    #expect(result.completeness == .complete)
}

@Test func mediaPlaylistSniffingNeedsAnEndedListForItsDuration() {
    let ended = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\na.ts\n#EXTINF:4.5,\nb.ts\n#EXT-X-ENDLIST\n"
    let sniffed = MusicProber.sniff(Data(ended.utf8), totalLength: nil)
    #expect(sniffed?.format.codec == .unknown && sniffed?.evidence == [.playlist])
    #expect(abs((sniffed?.duration ?? 0) - 10.5) < 0.001)
    // Without the end of the list the EXTINF sum is a window, not the song: the length stays unknown.
    let live = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\na.ts\n"
    #expect(MusicProber.sniff(Data(live.utf8), totalLength: nil)?.duration == nil)
    // A multivariant playlist is the decoder's, whose variants name the codec; anything else is no playlist.
    let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=139585,CODECS=\"mp4a.40.2\"\nmedia.m3u8\n"
    #expect(MusicProber.sniff(Data(master.utf8), totalLength: nil) == nil)
    #expect(MusicProber.sniff(Data("<html>".utf8), totalLength: nil) == nil)
}

@Test func formatIDsNameTheirCodecs() {
    #expect(AVFoundationMusicInspector.codec(kAudioFormatMPEG4AAC_HE) == .aac)
    #expect(AVFoundationMusicInspector.codec(kAudioFormatFLAC) == .flac)
    #expect(AVFoundationMusicInspector.codec(kAudioFormatAC3) == .unknown)
}

// MARK: - Play order: top-down with a head start (owner 12-16)

/// #7946: the lower source answers before the higher source has a catalog ID. Both the match
/// and resolution must fit within the same grace period.
@Test(arguments: [true, false])
func customMusicOrderWaitsForThePreferredCatalogMatch(withinGrace: Bool) async throws {
    let track = qqTrack("Song", ["Artist"], duration: 200)
    let secondAnswered = AsyncStream<Void>.makeStream()
    let catalog = FakeCatalog(platform: .netease) { _ in
        var signal = secondAnswered.stream.makeAsyncIterator()
        _ = await signal.next()
        try await Task.sleep(for: .seconds(withinGrace ? 0.2 : MusicResolver.grace + 1.5))
        return [neteaseTrack("Song", ["Artist"], duration: 200)]
    }
    let first = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in stream("/flac/16/44100/200") }
    let second = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        secondAnswered.continuation.finish()
        return stream("/flac/24/96000/200")
    }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.netease, .gdstudio)], primaries: 0).arranged([.gdstudio, .vkeys])
    let resolver = MusicResolver(routes: routes, providers: [second, first], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil), companions: MusicCompanionFinder(catalogs: [catalog]))
    let choice = try await resolver.select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.attempts.map(\.candidate.provider) == (withinGrace ? [.vkeys, .gdstudio] : [.vkeys]))
    #expect(choice.candidate.provider == (withinGrace ? .gdstudio : .vkeys))
}

/// A source lower in the play order answering first doesn't win while a higher one, still asking, answers within the
/// grace: the play order decides, not speed.
@Test func aHigherRankedLosslessAnswerBeatsAFasterLowerRankedOne() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let first = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(2))
        return stream("/flac/16/44100/257")
    }
    let second = FakeProvider(id: .hyw, platforms: [.qq]) { _ in stream("/flac/24/96000/257") }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.qq, .hyw)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [first, second], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil))
    let choice = try await resolver.select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .vkeys)
    // The second was asked once the first had its head start.
    #expect(Set(choice.attempts.map(\.candidate.provider)) == [.vkeys, .hyw])
}

/// A source that hangs holds up the next one in the play order only for its head start.
@Test func aHungFirstSourceDoesNotBlockTheNext() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let hung = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in
        try await Task.sleep(for: .seconds(30))
        return stream("/flac/16/44100/257")
    }
    let next = FakeProvider(id: .hyw, platforms: [.qq]) { _ in stream("/flac/16/44100/257") }
    let routes = MusicRoutes(order: [.init(.qq, .vkeys), .init(.qq, .hyw)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [hung, next], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil))
    let start = Date()
    let choice = try await resolver.select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .hyw)
    // Head start and grace, not the hung source's 8 seconds (generous for a busy Mac).
    #expect(Date().timeIntervalSince(start) < 6)
    #expect(choice.untried.contains { $0.provider == .vkeys })
}

/// A source above with no version of the song is not asked and not counted as tried; the one that has it plays at once.
@Test func aSourceWithoutTheSongIsNotTriedOrWaitedFor() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let neteaseOnly = FakeProvider(id: .gdstudio, platforms: [.netease]) { _ in
        Issue.record("A source without the song was asked")
        return stream("/flac/16/44100/257")
    }
    let qq = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/flac/16/44100/257") }
    let routes = MusicRoutes(order: [.init(.netease, .gdstudio), .init(.qq, .vkeys)], primaries: 0)
    let resolver = MusicResolver(routes: routes, providers: [neteaseOnly, qq], prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil))
    let choice = try await resolver.select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .vkeys)
    #expect(choice.attempts.map(\.candidate.provider) == [.vkeys])
    #expect(!choice.untried.contains { $0.provider == .gdstudio })
}

// MARK: - Use Even If Lossy (owner 12-16)

private func lossyFirstResolver(marked: Set<MusicProviderID>) -> MusicResolver {
    let first = FakeProvider(id: .vkeys, platforms: [.qq]) { _ in stream("/mp3/257") }
    let second = FakeProvider(id: .hyw, platforms: [.qq]) { _ in
        try await Task.sleep(for: .milliseconds(300))
        return stream("/flac/16/44100/257")
    }
    var resolver = MusicResolver(routes: MusicRoutes(order: [.init(.qq, .vkeys), .init(.qq, .hyw)], primaries: 0), providers: [first, second],
                                 prober: MusicProber(transport: audioTransport(), inspector: nil), health: MusicHealth(file: nil))
    resolver.lossyFirst = marked
    return resolver
}

@Test func aMarkedLossyFirstSourceBeatsALowerLosslessOneUnderLosslessFirst() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let choice = try await lossyFirstResolver(marked: [.vkeys]).select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .vkeys && !choice.probe.format.isLossless && choice.degraded)
}

@Test func anUnmarkedLossyFirstSourceLosesToALowerLosslessOne() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let choice = try await lossyFirstResolver(marked: []).select(track, preference: .losslessPreferred, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .hyw && choice.probe.format.isLossless)
}

@Test func losslessOnlyIgnoresTheLossyMark() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let choice = try await lossyFirstResolver(marked: [.vkeys]).select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .hyw && choice.probe.format.isLossless)
}

@Test func theLossyMarkIsKeptAndSurvivesReordering() throws {
    let suite = "lossy-first-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var preferences = MusicPreferences()
    preferences.lossyFirst = [.lxSource("a"), .vkeys]
    preferences.save(defaults, keys: SecretVault(store: MemorySecretStore(), account: "t", legacyFile: nil))
    MusicSearchOrder.save([.vkeys, .lxSource("a")], defaults: defaults)
    MusicSearchOrder.save(MusicSearchOrder.moved(MusicSearchOrder.saved(defaults), from: [1], to: 0), defaults: defaults)
    let loaded = MusicPreferences.load(defaults, keys: SecretVault(store: MemorySecretStore(), account: "t", legacyFile: nil))
    #expect(loaded.lossyFirst == [.lxSource("a"), .vkeys])
    #expect(MusicSearchOrder.saved(defaults) == [.lxSource("a"), .vkeys])
}

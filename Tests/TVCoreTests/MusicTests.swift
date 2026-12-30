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

@Test func qqSearchRetriesOnceAfterCode2001() async throws {
    // QQ answers 2001 now and then even to the mobile method; one more ask gets through.
    let refused = Data(#"{"code":0,"req":{"code":2001}}"#.utf8)
    let answered = Data(#"{"code":0,"req":{"code":0,"data":{"body":{"item_song":[{"mid":"m1","title":"美丽的神话","singer":[{"name":"成龙"}],"album":{"mid":"","name":"神话"},"interval":290}]}}}}"#.utf8)
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func next() -> Int { lock.withLock { value += 1; return value } }
    }
    let calls = Calls()
    let once = FakeTransport { _ in
        MusicHTTPResponse(status: 200, body: calls.next() == 1 ? refused : answered)
    }
    let tracks = try await QQMusicCatalog(transport: once).search("美丽的神话", page: 1)
    #expect(tracks.map(\.title) == ["美丽的神话"] && calls.count == 2)
    // Refused twice is a failure, not a loop.
    let twice = FakeTransport { _ in MusicHTTPResponse(status: 200, body: refused) }
    await #expect(throws: MusicProviderError.self) { try await QQMusicCatalog(transport: twice).search("美丽的神话", page: 1) }
    #expect(twice.requests.count == 2)
    // A timeout has spent the whole budget and is not retried.
    let slow = FakeTransport { _ in throw URLError(.timedOut) }
    await #expect(throws: (any Error).self) { try await QQMusicCatalog(transport: slow).search("美丽的神话", page: 1) }
    #expect(slow.requests.count == 1)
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
/// #9543: the by-name rescue searches the other music extensions too, never the song's own.
@Test func aPlaylistSongItsExtensionCantPlayIsLookedUpInOtherExtensions() async throws {
    let own = MusicExtensionReference.encode(extensionID: "a", ext: "{}")
    let other = MusicExtensionReference.encode(extensionID: "b", ext: "{}")
    let track = MusicTrack(platform: .ext, songID: own, title: "倒强", artists: ["五月天"])
    let extensions = FakeProvider(id: .extension, platforms: [.ext]) { id in
        guard id == other else { throw MusicProviderError.noResource }
        return stream("/flac/16/44100/271")
    }
    let catalog = FakeCatalog(platform: .ext) { _ in
        [MusicTrack(platform: .ext, songID: own, title: "倒强", artists: ["五月天"]),
         MusicTrack(platform: .ext, songID: other, title: "倒强", artists: ["五月天"], duration: 271)]
    }
    let resolver = MusicResolver(routes: .test, providers: [extensions],
                                 prober: MusicProber(transport: audioTransport(), inspector: nil),
                                 health: MusicHealth(file: nil),
                                 companions: MusicCompanionFinder(catalogs: [catalog]))
    let selection = try await resolver.select(track, preference: .losslessPreferred)
    #expect(selection.candidate.provider == .extension && selection.track.ids[.ext] == other)
    // Strict when the song has a length: an extension copy of another length is not joined.
    let timed = MusicTrack(platform: .spider, songID: "s", title: "倒强", artists: ["五月天"], duration: 271)
    let wrong = MusicCompanionFinder(catalogs: [FakeCatalog(platform: .ext) { _ in
        [MusicTrack(platform: .ext, songID: other, title: "倒强", artists: ["五月天"], duration: 200)]
    }])
    #expect(await wrong.find(timed) == nil)
    let right = MusicCompanionFinder(catalogs: [FakeCatalog(platform: .ext) { _ in
        [MusicTrack(platform: .ext, songID: other, title: "倒强", artists: ["五月天"], duration: 271.5)]
    }])
    #expect(await right.find(timed)?.ids[.ext] == other)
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

/// Each LX source has a service of its own: one that used up its requests leaves the others free (#10753).
@Test func oneLXSourcesRequestsLeaveTheOthersFree() async throws {
    let health = MusicHealth(file: nil), now = Date()
    let busy = MusicProviderID.lxSource("a").rawValue, idle = MusicProviderID.lxSource("b").rawValue
    for _ in 0..<MusicHealth.lxSourceBudget { try await health.admit(busy, now: now) }
    #expect(await health.remaining(busy, now: now) == 0)
    await #expect(throws: MusicProviderError.self) { try await health.admit(busy, now: now) }
    try await health.admit(idle, now: now)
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

// MARK: - Cover sizes

// MARK: - HLS (#6981)

// MARK: - Play order: top-down with a head start (owner 12-16)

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

@Test func losslessOnlyIgnoresTheLossyMark() async throws {
    let track = qqTrack("寻找", ["范玮琪"], duration: 257, id: "qqmid")
    let choice = try await lossyFirstResolver(marked: [.vkeys]).select(track, preference: .losslessOnly, hedgeSlowLX: true)
    #expect(choice.candidate.provider == .hyw && choice.probe.format.isLossless)
}

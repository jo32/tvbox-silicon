import Foundation
import Testing
@testable import TVCore

/// Music servers as sources in the play order (#8264): catalog songs looked up on the listener's own server by title
/// and artist, and played from there when it has the same recording.
@Suite struct MusicServerSourceTests {
    private func serverSong(_ id: String, _ title: String, _ artists: [String], album: String? = nil, duration: Double? = nil) -> MusicTrack {
        MusicTrack(platform: .server, songID: "home/" + id, title: title, artists: artists, album: album, duration: duration)
    }
    private let sunny = MusicTrack(platform: .qq, songID: "003", title: "晴天", artists: ["周杰伦"], album: "叶惠美", duration: 269)
    private let riceField = MusicTrack(platform: .qq, songID: "004", title: "稻香", artists: ["周杰伦"], album: "魔杰座", duration: 223)

    // MARK: Order

    @Test func serversComeFirstInTheRecommendedOrderAndJoinASavedOrderOnTop() {
        let channels = MusicRoutes(order: [.init(.qq, .vkeys), .init(.netease, .gdstudio)], primaries: 1)
        let routes = MusicRoutes.recommended(channels: channels, lx: [], spiders: [], servers: ["home", "office"])
        let recommended = MusicSearchOrder.providers(in: routes)
        #expect(recommended == [.server("home"), .server("office"), .vkeys, .gdstudio])
        #expect(routes.order.first == .init(.server, .server("home")))
        #expect(routes.primaries == 3)
        // An order saved before servers joined it (or before these were added): they come in on top.
        #expect(MusicSearchOrder.merged([.gdstudio, .vkeys], recommended: recommended) == [.server("home"), .server("office"), .gdstudio, .vkeys])
        // A server the listener moved stays where they put it; one added later goes after it.
        #expect(MusicSearchOrder.merged([.vkeys, .server("home"), .gdstudio], recommended: recommended)
                == [.vkeys, .server("home"), .server("office"), .gdstudio])
        // A removed server leaves the order.
        #expect(MusicSearchOrder.merged([.server("gone"), .vkeys], recommended: [.vkeys]) == [.vkeys])
        #expect(MusicProviderID.server("home").serverID == "home")
        #expect(MusicProviderID.vkeys.serverID == nil)
    }

    @Test func aServerIsAskedForCatalogSongsOnceUnderTheSongsOwnID() {
        let routes = MusicRoutes.recommended(channels: MusicRoutes(order: [.init(.qq, .vkeys)], primaries: 1), lx: [], spiders: [], servers: ["home"])
        let resolver = MusicResolver(routes: routes, providers: [EmptyMusicProvider(id: .server("home"), platforms: [.server]),
                                                                 EmptyMusicProvider(id: .vkeys, platforms: [.qq])])
        let candidates = resolver.candidates(for: sunny)
        #expect(candidates.map(\.provider) == [.server("home"), .vkeys])
        #expect(candidates.first == MusicCandidate(platform: .server, songID: "qq:003", provider: .server("home")))
        // Found in another catalog as well: still the one server candidate, so the server isn't asked twice.
        var wider = sunny
        wider.ids[.netease] = "77"
        #expect(resolver.candidates(for: wider).filter { $0.provider == .server("home") } == [candidates[0]])
        // The server's own song plays from it directly; a song only a spider source lists has no catalog to go by.
        #expect(resolver.candidates(for: serverSong("s1", "晴天", ["周杰伦"])).isEmpty)
        #expect(resolver.candidates(for: MusicTrack(platform: .spider, songID: #"["vod","x","1"]"#, title: "晴天", artists: ["周杰伦"])).isEmpty)
        // A server switched off has no provider: nothing is asked of it.
        let off = MusicResolver(routes: routes, providers: [EmptyMusicProvider(id: .vkeys, platforms: [.qq])])
        #expect(off.candidates(for: sunny).map(\.provider) == [.vkeys])
    }

    // MARK: Matching

    @Test func theSameRecordingMatchesAndOtherVersionsDont() {
        // Traditional Chinese tags on the server, a second off.
        let tagged = serverSong("1", "晴天", ["周杰倫"], album: "葉惠美", duration: 270)
        #expect(MusicServerMatching.best(for: sunny, among: [tagged])?.id == tagged.id)
        // The artist tagged in pinyin.
        let pinyin = serverSong("2", "晴天", ["Zhou Jielun"], duration: 268)
        #expect(MusicServerMatching.best(for: sunny, among: [pinyin])?.id == pinyin.id)
        // A live take, a cover, another singer's song of the same name, another cut.
        let others = [serverSong("3", "晴天 (Live)", ["周杰伦"], album: "地表最强", duration: 300),
                      serverSong("4", "晴天 (翻唱)", ["周杰伦"], duration: 269),
                      serverSong("5", "晴天", ["某位歌手"], duration: 269),
                      serverSong("6", "晴天", ["周杰伦"], album: "叶惠美", duration: 320),
                      serverSong("7", "晴天 (Remix)", ["周杰伦"], duration: 269)]
        #expect(MusicServerMatching.best(for: sunny, among: others) == nil)
        // A live catalog song never plays a studio file.
        let live = MusicTrack(platform: .qq, songID: "9", title: "晴天 (Live)", artists: ["周杰伦"], duration: 300)
        #expect(MusicServerMatching.best(for: live, among: [tagged]) == nil)
        #expect(MusicServerMatching.best(for: live, among: [others[0]])?.id == others[0].id)
    }

    @Test func theSameAlbumThenTheClosestLengthIsPicked() {
        let single = serverSong("1", "晴天", ["周杰伦"], album: "晴天", duration: 268)
        let collection = serverSong("2", "晴天", ["周杰伦"], album: "精选", duration: 269)
        let album = serverSong("3", "晴天", ["周杰伦"], album: "叶惠美", duration: 272)
        #expect(MusicServerMatching.best(for: sunny, among: [single, collection, album])?.id == album.id)
        #expect(MusicServerMatching.best(for: sunny, among: [single, collection])?.id == collection.id)
        // Without a length to compare, only the same album will do.
        var untimed = sunny
        untimed.duration = nil
        #expect(MusicServerMatching.best(for: untimed, among: [single, collection]) == nil)
        #expect(MusicServerMatching.best(for: untimed, among: [single, album])?.id == album.id)
    }

    @Test func theServerIsSearchedForTitleAndArtistThenTitle() {
        #expect(MusicServerMatching.queries(for: sunny) == ["晴天 周杰伦", "晴天"])
        let featured = MusicTrack(platform: .qq, songID: "1", title: "Stay (feat. Someone) - 2019 Remaster", artists: ["Band"])
        #expect(MusicServerMatching.queries(for: featured) == ["Stay Band", "Stay"])
        #expect(MusicServerMatching.queries(for: MusicTrack(platform: .qq, songID: "2", title: "Solo", artists: [])) == ["Solo"])
    }

    // MARK: Cache

    @Test func answersAreKeptAndAServerThatDoesntAnswerIsLeftAlone() async throws {
        let matches = MusicServerMatches()
        let asked = SearchCount()
        let hit = serverSong("1", "晴天", ["周杰伦"], album: "叶惠美", duration: 269)
        let now = Date()
        let found = try await matches.song(for: sunny, server: "home", now: now) { _ in asked.add(); return [hit] }
        #expect(found?.id == hit.id)
        #expect(try await matches.song(for: sunny, server: "home", now: now.addingTimeInterval(60)) { _ in asked.add(); return [] }?.id == hit.id)
        #expect(asked.count == 1)
        // A song the server lacks: both searches, then kept for ten minutes.
        #expect(try await matches.song(for: riceField, server: "home", now: now) { _ in asked.add(); return [hit] } == nil)
        #expect(asked.count == 3)
        #expect(try await matches.song(for: riceField, server: "home", now: now.addingTimeInterval(300)) { _ in asked.add(); return [] } == nil)
        #expect(asked.count == 3)
        _ = try await matches.song(for: riceField, server: "home", now: now.addingTimeInterval(601)) { _ in asked.add(); return [] }
        #expect(asked.count == 5)
        // Another server is asked on its own.
        _ = try await matches.song(for: sunny, server: "office", now: now) { _ in asked.add(); return [] }
        #expect(asked.count == 7)

        // Out of reach: it fails, and for a minute its songs fail at once without asking it.
        await #expect(throws: MusicProviderError.self) {
            try await matches.song(for: riceField, server: "away", now: now) { _ in asked.add(); throw URLError(.timedOut) }
        }
        #expect(asked.count == 8)
        await #expect(throws: MusicProviderError.self) {
            try await matches.song(for: sunny, server: "away", now: now.addingTimeInterval(30)) { _ in asked.add(); return [hit] }
        }
        #expect(asked.count == 8)
        #expect(try await matches.song(for: sunny, server: "away", now: now.addingTimeInterval(61)) { _ in asked.add(); return [hit] }?.id == hit.id)
        #expect(asked.count == 9)
        // A server changed: everything is asked again.
        await matches.forget()
        _ = try await matches.song(for: sunny, server: "home", now: now.addingTimeInterval(120)) { _ in asked.add(); return [hit] }
        #expect(asked.count == 10)
    }

    @Test func aWrongPasswordReadsAsSignInNeeded() {
        #expect(MusicServerMatches.failure(SubsonicError(code: SubsonicError.wrongCredentials, message: "")) == .authRequired)
        #expect(MusicServerMatches.failure(MusicProviderError.timeout) == .timeout)
    }

    // MARK: Playing

    @Test func aMatchStreamsFromTheServerWithItsOwnSignInAndLength() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "music-server-source-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try #require(MusicOwnLibraries.open(folder.appending(path: "MusicLibrary.sqlite")))
        let search = #"{"subsonic-response":{"status":"ok","version":"1.16.1","searchResult3":{"song":["#
            + #"{"id":"live1","title":"晴天 (Live)","artist":"周杰倫","album":"地表最強","duration":301,"suffix":"flac"},"#
            + #"{"id":"s1","title":"晴天","artist":"周杰倫","album":"葉惠美","duration":269,"suffix":"flac"}]}}}"#
        let transport = ScriptedTransport { request in
            let path = request.url?.path ?? ""
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value } ?? ""
            if path.hasSuffix("/search3.view") {
                return Data((query.contains("晴天") ? search : #"{"subsonic-response":{"status":"ok","searchResult3":{}}}"#).utf8)
            }
            return try MusicServerTests.fixture("ping.json")
        }
        let library = MusicServerLibrary(database: database, passwords: SecretVault(store: MemorySecretStore(), account: "music-servers", legacyFile: nil),
                                         transport: transport)
        let server = try await library.save(MusicServer(name: "Home", address: "nas.local:4533", username: "admin"), password: "pw")
        let provider = MusicServerProvider(serverID: server.id, library: library, matches: MusicServerMatches())
        #expect(provider.id == .server(server.id))
        let stream = try await provider.resolve("qq:003", platform: .server, track: sunny, quality: .lossless)
        let items = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(stream.url.host() == "nas.local")
        #expect(stream.url.path == "/rest/stream.view")
        #expect(items.first { $0.name == "id" }?.value == "s1")
        #expect(items.first { $0.name == "format" }?.value == "raw")
        #expect(items.first { $0.name == "u" }?.value == "admin")
        #expect(stream.statedDuration == 269)
        // Not on the server: the next source's turn.
        await #expect(throws: MusicProviderError.noResource) {
            try await provider.resolve("qq:004", platform: .server, track: riceField, quality: .lossless)
        }
        // Its own songs are never looked up.
        await #expect(throws: MusicProviderError.noResource) {
            try await provider.resolve("x", platform: .server, track: serverSong("s1", "晴天", ["周杰伦"]), quality: .lossless)
        }
        // A server whose password is gone can't be asked.
        let stranger = MusicServerProvider(serverID: "missing", library: library, matches: MusicServerMatches())
        await #expect(throws: MusicProviderError.authRequired) {
            try await stranger.resolve("qq:003", platform: .server, track: sunny, quality: .lossless)
        }
    }

    @Test func aTranscodeWithoutALengthTakesTheServersOwn() async throws {
        // MP3 frames as a server's transcode streams them: no Xing header, no length.
        let frames = Data([0xFF, 0xFB, 0x90, 0x64] + [UInt8](repeating: 0, count: 4096))
        let prober = MusicProber(transport: ScriptedTransport { _ in frames }, inspector: nil)
        let url = try #require(URL(string: "http://nas.local/rest/stream.view?id=s1"))
        let bare = try await prober.probe(ResolvedMusicStream(url: url), expected: 269)
        #expect(bare.duration == nil)
        #expect(bare.completeness == .unknown)
        let stated = try await prober.probe(ResolvedMusicStream(url: url, statedDuration: 269), expected: 269)
        #expect(stated.format.codec == .mp3)
        #expect(stated.completeness == .complete)
    }

    @Test func theServerOnTopPlaysAndASongItLacksGoesOnToTheNextSource() async throws {
        let routes = MusicRoutes.recommended(channels: MusicRoutes(order: [.init(.qq, .vkeys)], primaries: 1), lx: [], spiders: [], servers: ["home"])
        let prober = MusicProber(transport: ScriptedTransport { _ in serverFlac(seconds: 269) }, inspector: nil)
        let channel = AddressProvider(id: .vkeys, platforms: [.qq], has: true)
        let has = MusicResolver(routes: routes, providers: [AddressProvider(id: .server("home"), platforms: [.server], has: true), channel],
                                prober: prober, health: MusicHealth(file: nil))
        let played = try await has.select(sunny, preference: .losslessPreferred)
        #expect(played.candidate.provider == .server("home"))
        #expect(played.probe.format.isLossless)
        // Lyrics and cover stay the catalog song's: the selection plays the catalog track.
        #expect(played.track.id == sunny.id)
        let lacks = MusicResolver(routes: routes, providers: [AddressProvider(id: .server("home"), platforms: [.server], has: false), channel],
                                  prober: prober, health: MusicHealth(file: nil))
        let fellThrough = try await lacks.select(sunny, preference: .losslessPreferred)
        #expect(fellThrough.candidate.provider == .vkeys)
        #expect(fellThrough.attempts.first?.candidate.provider == .server("home"))
    }
}

private final class SearchCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

/// A source that gives an address of its own, or has nothing.
private struct AddressProvider: MusicStreamProvider {
    let id: MusicProviderID
    let platforms: Set<MusicPlatform>
    let has: Bool
    func resolve(_ songID: String, platform: MusicPlatform, quality: MusicAudioQuality) async throws -> ResolvedMusicStream {
        guard has, let url = URL(string: "http://\(id.rawValue.replacingOccurrences(of: ":", with: "-")).test/\(songID)") else {
            throw MusicProviderError.noResource
        }
        return ResolvedMusicStream(url: url)
    }
}

/// A FLAC file's first bytes: "fLaC" and a STREAMINFO block.
private func serverFlac(rate: Int = 44100, depth: Int = 16, seconds: Double) -> Data {
    var bytes: [UInt8] = Array("fLaC".utf8) + [0x80, 0x00, 0x00, 0x22]
    bytes += [0x10, 0x00, 0x10, 0x00, 0, 0, 0, 0, 0, 0]
    let samples = UInt64((seconds * Double(rate)).rounded())
    let packed = UInt64(rate) << 44 | UInt64(1) << 41 | UInt64(depth - 1) << 36 | samples
    bytes += (0..<8).reversed().map { UInt8(truncatingIfNeeded: packed >> (UInt64($0) * 8)) }
    bytes += [UInt8](repeating: 0, count: 16)
    return Data(bytes) + Data(count: 4096)
}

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

    // MARK: Cache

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

}

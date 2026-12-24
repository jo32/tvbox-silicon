import CryptoKit
import Foundation
import Testing
@testable import TVCore

/// Subsonic answers recorded from a local Navidrome 0.65 with generated tone files (Fixtures/subsonic), as JSON and XML.
@Suite struct MusicServerTests {
    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: (name as NSString).deletingPathExtension, withExtension: (name as NSString).pathExtension,
                                                 subdirectory: "Fixtures/subsonic"))
        return try Data(contentsOf: url)
    }

    static func answer(_ name: String) throws -> JSONValue {
        try SubsonicClient.parse(MusicHTTPResponse(status: 200, body: try fixture(name)))
    }

    @Test func albumSongsReadFromJSON() throws {
        let album = try Self.answer("album.json")
        let tracks = (album["album"]?.subsonicOne?["song"]?.subsonicList ?? []).compactMap { SubsonicClient.track($0, server: "srv") }
        #expect(tracks.map(\.title) == ["Low Hum", "Middle A", "High Whistle"])
        let middle = try #require(tracks.dropFirst().first)
        #expect(middle.artists == ["Test Tone Ensemble"])
        #expect(middle.album == "Sine Waves")
        #expect(middle.duration == 18)
        #expect(middle.year == 2021)
        #expect(middle.ids[.server] == "srv/59BotEewBqMTCDlOlXbGHA")
        #expect(middle.id == "server:srv/59BotEewBqMTCDlOlXbGHA")
        #expect(middle.albumIDs?[.server] == "srv/2qROBcZFsw39nfNIF3vtAh")
        #expect(middle.artwork?.scheme == MusicOwnArtwork.scheme)
        #expect(middle.isOwn)
    }

    @Test func xmlReadsLikeJSON() throws {
        let json = try Self.answer("album.json"), xml = try Self.answer("album.xml")
        func songs(_ answer: JSONValue) -> [MusicTrack] {
            (answer["album"]?.subsonicOne?["song"]?.subsonicList ?? []).compactMap { SubsonicClient.track($0, server: "srv") }
        }
        #expect(songs(xml).map(\.id) == songs(json).map(\.id))
        #expect(songs(xml).map(\.duration) == songs(json).map(\.duration))
        #expect(songs(xml).map(\.artists) == songs(json).map(\.artists))
        let artistsJSON = SubsonicClient.artists(try Self.answer("artists.json"), server: "srv")
        let artistsXML = SubsonicClient.artists(try Self.answer("artists.xml"), server: "srv")
        #expect(!artistsJSON.isEmpty)
        #expect(artistsXML.map(\.name) == artistsJSON.map(\.name))
    }

    @Test func errorAnswersThrowTheirCode() throws {
        for name in ["error-auth.json", "error-auth.xml"] {
            #expect(throws: SubsonicError(code: 40, message: "Wrong username or password")) { try Self.answer(name) }
        }
        // A web page where the API should be is no server at all.
        #expect(throws: SubsonicError.self) { try SubsonicClient.parse(MusicHTTPResponse(status: 404, body: Data("<html>".utf8))) }
        do { _ = try SubsonicClient.parse(MusicHTTPResponse(status: 200, body: Data("not json".utf8))) } catch let error as SubsonicError {
            #expect(error.code == SubsonicError.notSubsonic)
        }
    }

    @Test func listsAndSearch() throws {
        let newest = try Self.answer("albumlist-newest.json")
        let albums = (newest["albumList2"]?.subsonicOne?["album"]?.subsonicList ?? []).compactMap { SubsonicClient.album($0, server: "srv") }
        #expect(Set(albums.map(\.title)).isSuperset(of: ["Sine Waves", "Lossless Tones", "Gentle Beeps"]))
        #expect(albums.contains { $0.title == "Sine Waves" && $0.trackCount == 3 && $0.year == "2021" && $0.platform == .server })
        let search = SubsonicClient.results(try Self.answer("search.json")["searchResult3"]?.subsonicOne, server: "srv")
        #expect(search.songs.map(\.title).contains("First Beep"))
        let starred = SubsonicClient.results(try Self.answer("starred.json")["starred2"]?.subsonicOne, server: "srv")
        #expect(starred.songs.map(\.title) == ["Middle A"])
        let playlists = (try Self.answer("playlists.json")["playlists"]?.subsonicOne?["playlist"]?.subsonicList ?? []).compactMap { SubsonicClient.playlist($0, server: "srv") }
        #expect(playlists.map(\.title) == ["QA Mix"])
        #expect(playlists.first?.kind == .playlist)
        let entries = (try Self.answer("playlist.json")["playlist"]?.subsonicOne?["entry"]?.subsonicList ?? []).compactMap { SubsonicClient.track($0, server: "srv") }
        #expect(entries.map(\.title) == ["Middle A"])
        let random = (try Self.answer("random.json")["randomSongs"]?.subsonicOne?["song"]?.subsonicList ?? []).compactMap { SubsonicClient.track($0, server: "srv") }
        #expect(random.count == 3)
    }

    @Test func structuredLyricsBecomeSyncedLines() throws {
        let lyrics = try #require(SubsonicClient.structuredLyrics(try Self.answer("lyrics.json")["lyricsList"]?.subsonicOne, source: "Navidrome"))
        #expect(lyrics.synced)
        #expect(lyrics.lines.map(\.text) == ["This is a test tone", "Four hundred forty hertz", "Tuning fork in a box", "Almost done now"])
        #expect(abs((lyrics.lines.first?.time ?? 0) - 0.5) < 0.01)
        #expect(lyrics.sourceName == "Navidrome")
        let plain = try #require(SubsonicClient.plainLyrics(.object(["value": .string("Line one\nLine two")]), source: "gonic"))
        #expect(!plain.synced)
        #expect(plain.lines.count == 2)
    }

    @Test func structuredLyricsSkipMalformedTimestampsWithoutRetimingOtherLines() throws {
        func sheet(offset: JSONValue, synced: Bool = true, lines: [JSONValue]) -> JSONValue {
            .object(["structuredLyrics": .array([.object([
                "synced": .bool(synced), "offset": offset, "line": .array(lines)
            ])])])
        }
        func line(_ start: JSONValue, _ text: String) -> JSONValue {
            .object(["start": start, "value": .string(text)])
        }
        let lines = [
            line(.number(200), "Fixture A"), // negative adjusted time clamps to zero as before
            line(.string("NaN"), "Invalid 1"),
            line(.string("inf"), "Invalid 2"),
            line(.number(Double(Int.max)), "Invalid 3"),
            line(.number(1e300), "Invalid 4"),
            line(.null, "Invalid 5"),
            line(.number(60_000_500), "Invalid 6"), // outside LRC's minute format
            line(.number(1725.9), "Fixture B")
        ]
        let lyrics = try #require(SubsonicClient.structuredLyrics(sheet(offset: .number(-250), lines: lines), source: "Fixture"))
        #expect(lyrics.synced && lyrics.lines.map(\.text) == ["Fixture A", "Fixture B"])
        try #require(lyrics.lines.count == 2)
        #expect(lyrics.lines[0].time == 0)
        #expect(abs(lyrics.lines[1].time - 1.47) < 0.001)

        // Positive fractions are added before truncation; a bad value cannot trap an integer conversion.
        let positive = try #require(SubsonicClient.structuredLyrics(sheet(offset: .string("0.6"), lines: [
            line(.number(1009.6), "Fixture C")
        ]), source: "Fixture"))
        let first = try #require(positive.lines.first)
        #expect(abs(first.time - 1.01) < 0.001)
        let large = Double(Int.max).nextDown
        #expect(SubsonicClient.structuredLyrics(sheet(offset: .number(large), lines: [
            line(.number(large), "Invalid sum")
        ]), source: "Fixture") == nil)
        for offset in [JSONValue.string("nan"), .string("-inf"), .number(1e300)] {
            #expect(SubsonicClient.structuredLyrics(sheet(offset: offset, lines: lines), source: "Fixture") == nil)
        }
        // Unsynced text ignores timestamps and offset; the existing plain-lyrics behavior remains.
        let plain = try #require(SubsonicClient.structuredLyrics(sheet(offset: .string("nan"), synced: false, lines: [
            line(.string("inf"), "Fixture D")
        ]), source: "Fixture"))
        #expect(!plain.synced && plain.plainText == "Fixture D")
    }

    @Test func songFormatForThePlayer() throws {
        let song = try Self.answer("song.json")["song"]?.subsonicOne
        #expect(SubsonicClient.format(song, quality: .original) == MusicAudioFormat(codec: .mp3, sampleRate: 44100, bitrate: 192))
        #expect(SubsonicClient.format(song, quality: .mp3_128) == MusicAudioFormat(codec: .mp3, bitrate: 128))
        let flac: JSONValue = .object(["suffix": .string("flac"), "samplingRate": .number(96000), "bitDepth": .number(24), "bitRate": .number(2900)])
        #expect(SubsonicClient.format(flac, quality: .original).label == "FLAC · 24-bit / 96 kHz")
    }

    @Test func tokenAndPlainAuthentication() throws {
        var client = SubsonicClient(server: MusicServer(address: "http://nas.local:4533", username: "me"), password: "sesame")
        client.salt = { "c19b2d" }
        let token = Insecure.MD5.hash(data: Data("sesamec19b2d".utf8)).map { String(format: "%02x", $0) }.joined()
        let url = client.url("ping")
        #expect(url.absoluteString.hasPrefix("http://nas.local:4533/rest/ping.view?"))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["u"] == "me" && items["t"] == token && items["s"] == "c19b2d" && items["p"] == nil && items["f"] == "json" && items["c"] == "Yingxia")
        let plain = Dictionary(uniqueKeysWithValues: (URLComponents(url: client.url("ping", plain: true), resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(plain["p"] == "enc:736573616d65" && plain["t"] == nil)
        let stream = client.streamURL("abc", quality: .original).absoluteString
        #expect(stream.contains("format=raw") && !stream.contains("f=json"))
        #expect(client.streamURL("abc", quality: .mp3_320).absoluteString.contains("maxBitRate=320"))
    }

    @Test func addressesAsTyped() {
        #expect(MusicServer.normalized(address: "192.168.1.5:4533/") == "http://192.168.1.5:4533")
        #expect(MusicServer.normalized(address: " https://music.example.com/navidrome/rest/ping.view ") == "https://music.example.com/navidrome")
        #expect(MusicServer.normalized(address: "https://music.example.com/restaurant") == "https://music.example.com/restaurant")
        #expect(MusicServer.normalized(address: "not an address") == nil)
        #expect(MusicServer(address: "http://nas.local:4533", username: "me").displayName == "nas.local")
        #expect(MusicServer(address: "x", username: "u", kind: "navidrome", version: "0.65.0 (b2debbb3)").summary == "Navidrome 0.65.0")
    }

    @Test func playsCountAtHalfTheSong() {
        #expect(!MusicServerScrobble.isDue(position: 89, duration: 180))
        #expect(MusicServerScrobble.isDue(position: 90, duration: 180))
        #expect(MusicServerScrobble.isDue(position: 240, duration: 1200))
        #expect(!MusicServerScrobble.isDue(position: 239, duration: nil))
        #expect(!MusicServerScrobble.isDue(position: 0, duration: 10))
    }

    @Test func starsAndLikesMeet() {
        // Starred elsewhere since → liked here; unstarred elsewhere → unliked here; liked here and never starred → star;
        // starred before and not in Liked Songs (another profile's, or unliked offline) → left alone, never unstarred.
        let plan = MusicServerStars.reconcile(server: ["new", "both", "unlikedHere"], liked: ["both", "likedHere", "unstarredThere"],
                                              known: ["both", "unlikedHere", "unstarredThere"])
        #expect(plan.likeHere == ["new"])
        #expect(plan.unlikeHere == ["unstarredThere"])
        #expect(plan.star == ["likedHere"])
        #expect(plan.known == ["new", "both", "unlikedHere", "likedHere"])
        #expect(MusicServerStars.reconcile(server: ["a"], liked: ["a"], known: []) == MusicServerStars.Plan(known: ["a"]))
    }

    @Test func refsKeepTheServer() {
        #expect(MusicServerRef.decode(MusicServerRef.encode(server: "S1", id: "al-9/x")).map { [$0.server, $0.id] } == ["S1", "al-9/x"])
        #expect(MusicServerRef.decode("noslash") == nil)
    }

    /// A server that refuses tokens (41), answered by the password itself; OpenSubsonic's lyrics extension found.
    @Test func connectFallsBackToThePassword() async throws {
        let transport = ScriptedTransport { request in
            let url = request.url!.absoluteString
            if url.contains("getOpenSubsonicExtensions") { return try Self.fixture("extensions.json") }
            if url.contains("&t=") { return Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":41,"message":"Token authentication not supported"}}}"#.utf8) }
            return try Self.fixture("ping.json")
        }
        let client = SubsonicClient(server: MusicServer(address: "http://nas.local:4533", username: "admin"), password: "pw", transport: transport)
        let server = try await client.connect()
        #expect(server.plainAuth)
        #expect(server.kind == "navidrome")
        #expect(server.lyricsByID)
        #expect(server.summary == "Navidrome 0.65.0")
    }

    @Test func libraryKeepsPasswordsInTheVault() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "music-servers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try #require(MusicOwnLibraries.open(folder.appending(path: "MusicLibrary.sqlite")))
        let secrets = MemorySecretStore()
        let transport = ScriptedTransport { _ in try Self.fixture("ping.json") }
        let library = MusicServerLibrary(database: database, passwords: SecretVault(store: secrets, account: "music-servers", legacyFile: nil), transport: transport)
        let saved = try await library.save(MusicServer(name: "Home", address: "nas.local:4533/", username: "admin"), password: "secret-pw")
        #expect(saved.address == "http://nas.local:4533")
        #expect(library.servers.map(\.name) == ["Home"])
        let rows = try database.read { db in try db.query("SELECT server FROM servers") { $0.data(0) } }
        let row = try #require(rows.first ?? nil)
        let stored = String(data: row, encoding: .utf8) ?? ""
        #expect(!stored.contains("secret-pw"))
        #expect(library.password(saved.id) == "secret-pw")
        // A fresh library reads the same file.
        let again = MusicServerLibrary(database: database, passwords: SecretVault(store: secrets, account: "music-servers", legacyFile: nil), transport: transport)
        #expect(again.servers.map(\.id) == [saved.id])
        again.remove(saved.id)
        #expect(again.servers.isEmpty)
        #expect(again.password(saved.id) == nil)
    }

    /// Apple TV: the list in preferences, not in the database, which is in Caches there and may be emptied.
    @Test func aListInPreferencesOutlivesTheDatabase() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "music-servers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "music-servers." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = MemorySecretStore()
        let transport = ScriptedTransport { _ in try Self.fixture("ping.json") }
        let database = try #require(MusicOwnLibraries.open(folder.appending(path: "MusicLibrary.sqlite")))
        let library = MusicServerLibrary(database: database, passwords: SecretVault(store: secrets, account: "music-servers", legacyFile: nil),
                                         listDefaults: defaults, transport: transport)
        let saved = try await library.save(MusicServer(name: "Home", address: "nas.local:4533", username: "admin"), password: "pw")
        #expect(try database.read { db in try db.query("SELECT id FROM servers") { $0.string(0) } }.isEmpty)
        #expect(!(String(data: try #require(defaults.data(forKey: MusicServerLibrary.listKey)), encoding: .utf8) ?? "").contains("\"pw\""))
        // The system emptied Caches: a new database, the same servers.
        try FileManager.default.removeItem(at: folder)
        let fresh = MusicServerLibrary(database: nil, passwords: SecretVault(store: secrets, account: "music-servers", legacyFile: nil),
                                       listDefaults: defaults, transport: transport)
        #expect(fresh.servers.map(\.id) == [saved.id])
        #expect(fresh.client(saved.id) != nil)
        fresh.remove(saved.id)
        #expect(MusicServerLibrary(database: nil, passwords: SecretVault(store: secrets, account: "music-servers", legacyFile: nil),
                                   listDefaults: defaults, transport: transport).servers.isEmpty)
    }
}

/// Answers each request with what `answer` gives, status 200.
struct ScriptedTransport: MusicTransport {
    let answer: @Sendable (URLRequest) throws -> Data
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        MusicHTTPResponse(status: 200, body: try answer(request))
    }
}

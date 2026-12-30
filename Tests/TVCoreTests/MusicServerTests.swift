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

}

/// Answers each request with what `answer` gives, status 200.
struct ScriptedTransport: MusicTransport {
    let answer: @Sendable (URLRequest) throws -> Data
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        MusicHTTPResponse(status: 200, body: try answer(request))
    }
}

import Foundation
import Testing
@testable import TVCore

private struct OnlineTTMLRegressionTransport: MusicTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> MusicHTTPResponse {
        let url = try #require(request.url)
        if url.host == "api.amll.dev", url.path == "/v1/lyrics/get" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "ncmMusicId", value: "test-id")))
            let ttml = """
            <tt xmlns="http://www.w3.org/ns/ttml"><body><div>
              <p begin="1s" end="3s"><span begin="1s" end="2s">Silver </span><span begin="2s" end="3s">rain</span></p>
            </div></body></tt>
            """
            let body = try JSONSerialization.data(withJSONObject: ["data": ["lyrics": ttml]])
            return MusicHTTPResponse(status: 200, body: body)
        }
        if url.host == "music.163.com", url.path == "/api/song/lyric/v1" {
            return MusicHTTPResponse(status: 200,
                body: Data(#"{"code":200,"lrc":{"lyric":"[00:01.00]Catalog fallback"}}"#.utf8))
        }
        // Every request stays in this fake transport, including unexpected fallback lookups.
        return MusicHTTPResponse(status: 404, body: Data())
    }
}

@Test func onlineTTMLIsPreferredOverCatalogLyricsWhenEnabled() async throws {
    let defaults = UserDefaults.standard
    let key = "musicOnlineTTMLEnabled"
    let previous = defaults.object(forKey: key)
    defaults.set(true, forKey: key)
    defer {
        if let previous { defaults.set(previous, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    let track = MusicTrack(platform: .netease, songID: "test-id", title: "Silver rain", artists: ["Test artist"])
    let lyrics = try #require(await MusicLyricsLoader(transport: OnlineTTMLRegressionTransport())
        .lyrics(for: track, playing: .netease))
    #expect(lyrics.lines.first?.words?.map(\.text) == ["Silver ", "rain"])
    #expect(lyrics.lines.first?.words?.map(\.time) == [1, 2])
    #expect(lyrics.lines.first?.words?.map(\.endTime) == [2, 3])
    #expect(lyrics.sourceName == "AMLL TTML DB")
}

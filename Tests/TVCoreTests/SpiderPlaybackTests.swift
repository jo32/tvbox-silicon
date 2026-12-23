import Foundation
import Testing
@testable import TVCore

/// Counts what a stand-in script's `proxy(params)` was asked.
private actor Asked {
    private(set) var queries: [String] = []
    func note(_ query: String) { queries.append(query) }
}

private func server(_ asked: Asked = Asked()) -> SpiderPlayback {
    SpiderPlayback { query in
        await asked.note(query)
        switch LoopbackPlaylist.parameters(query).first(where: { $0.name == "k" })?.value {
        case "master": return .init(status: 200, body: Data("""
            #EXTM3U
            #EXT-X-STREAM-INF:BANDWIDTH=1000000
            http://127.0.0.1:9978/proxy?do=js&k=media
            """.utf8), location: nil)
        case "media": return .init(status: 200, body: Data("""
            #EXTM3U
            #EXT-X-TARGETDURATION:4
            #EXT-X-KEY:METHOD=AES-128,URI="proxy://do=js&k=key"
            #EXTINF:4,
            https://cdn.example/1.ts?a=1&b=2
            #EXTINF:4,
            http://127.0.0.1:9978/proxy?do=js&siteKey=other&k=bytes
            #EXT-X-ENDLIST
            """.utf8), location: nil)
        case "key": return .init(status: 200, body: Data(0..<16), location: nil)
        case "moved": return .init(status: 302, body: Data(), location: URL(string: "https://cdn.example/plain.m3u8"))
        case "video": return .init(status: 200, body: Data([0, 0, 0, 24]) + Data("ftypisom".utf8), location: nil)
        default: return .init(status: 403, body: Data(), location: nil)
        }
    }
}

private func proxy(_ k: String) -> URL { URL(string: "http://127.0.0.1:9978/proxy?do=js&k=\(k)")! }

private func read(_ url: URL, range: String? = nil) async throws -> (status: Int, body: Data) {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    if let range { request.setValue(range, forHTTPHeaderField: "Range") }
    let (data, response) = try await URLSession.shared.data(for: request)
    return ((response as! HTTPURLResponse).statusCode, data)
}

@Test func aScriptsPlaylistIsServedWithItsOwnProxyAddresses() async throws {
    let asked = Asked(), server = server(asked)
    let master = try await server.open(proxy("master"), siteKey: "站 1")
    #expect(server.serves(master) && HLSProxy.isLoopbackPlaylist(master))
    let variants = String(decoding: try await read(master).body, as: UTF8.self)
    // The first read is the answer `open` checked; the next one asks the script again, as a live playlist needs.
    #expect(await asked.queries.count == 1)
    _ = try await read(master)
    #expect(await asked.queries == Array(repeating: "do=js&k=master&siteKey=%E7%AB%99%201", count: 2))

    let media = try #require(variants.split(separator: "\n").last.flatMap { URL(string: String($0)) })
    #expect(server.serves(media) && HLSProxy.isLoopbackPlaylist(media))
    let lines = String(decoding: try await read(media).body, as: UTF8.self).components(separatedBy: "\n")
    // An address the script wrote for the network stays as it is; its proxy addresses keep the source they name.
    #expect(lines[4] == "https://cdn.example/1.ts?a=1&b=2")
    #expect(lines[6].hasSuffix("/media.ts?do=js&siteKey=other&k=bytes"))
    let key = try #require(URL(string: String(lines[2].split(separator: "\"")[1])))
    #expect(try await read(key).body == Data(0..<16))
    let part = try await read(key, range: "bytes=4-7")
    #expect(part.status == 206 && part.body == Data(4..<8))
    #expect(await asked.queries.last == "do=js&k=key&siteKey=%E7%AB%99%201")
    // Only behind the token.
    var outside = try #require(URLComponents(url: master, resolvingAgainstBaseURL: false))
    outside.path = "/proxy"
    #expect(try await read(try #require(outside.url)).status == 404)
}

@Test func aScriptsRedirectPlaysAndOtherAnswersAreRefused() async throws {
    let server = server()
    #expect(try await server.open(proxy("moved"), siteKey: "a") == URL(string: "https://cdn.example/plain.m3u8"))
    await #expect(throws: TVError.self) { try await server.open(proxy("video"), siteKey: "a") }
    await #expect(throws: TVError.self) { try await server.open(proxy("denied"), siteKey: "a") }
}

@Test func aScriptsPlaylistKeepsItsAddressAfterTheListenerIsLost() async throws {
    let server = server()
    let address = try await server.open(proxy("media"), siteKey: "a")
    await server.drop()
    for _ in 0..<100 where await !PlaybackFailure.loopbackPortRefuses(address) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(await PlaybackFailure.loopbackPortRefuses(address))
    await server.wake(address)
    #expect(try await read(address).status == 200)
}

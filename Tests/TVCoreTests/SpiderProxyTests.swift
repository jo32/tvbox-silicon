import Foundation
import Testing
@testable import TVCore

/// A JavaScript source whose site encrypts its posters, as FongMi sources are written: the list hands out
/// `getProxy()` addresses, and `proxy(params)` answers each with the picture's bytes.
private let spider = #"""
export default {
    async home() { return { class: [], list: [{ vod_id: '1', vod_pic: getProxy(true) + '&url=' + encodeURIComponent('https://img.example/1.enc') }] }; },
    async proxy(params) {
        if (params.k === 'base64') return [200, 'image/png', 'data:image/png;base64,iVBORw0=', null, 1];
        if (params.k === 'bytes') return [200, 'image/jpeg', new Uint8Array([255, 216, 255])];
        if (params.k === 'list') return [200, 'image/jpeg', [1, 2, 255]];
        if (params.k === 'moved') return [302, 'text/plain', '', { Location: 'https://img.example/plain.jpg' }];
        if (params.k === 'moved-relative') return [302, 'text/plain', '', { Location: '/proxy?do=js&k=bytes' }];
        if (params.k === 'moved-protocol-relative') return [302, 'text/plain', '', { Location: '//img.example/plain.jpg' }];
        if (params.k === 'text') return JSON.stringify([200, 'text/plain', '中']);
        return [404, 'text/plain', JSON.stringify(params)];
    }
};
"""#

@Test func spiderProxyAddressesAreJavaScriptOnes() {
    #expect(SpiderProxy.handles(URL(string: "http://127.0.0.1:9978/proxy?do=js&siteKey=a&url=https://x.example/1.jpg")!))
    #expect(SpiderProxy.handles(URL(string: "http://localhost:1234/proxy/?do=js")!))
    #expect(!SpiderProxy.handles(URL(string: "http://127.0.0.1:9978/proxy?do=py")!))
    #expect(!SpiderProxy.handles(URL(string: "http://127.0.0.1:9978/proxy?do=live&url=https://x.example/a.m3u")!))
    #expect(!SpiderProxy.handles(URL(string: "http://127.0.0.1:9978/file?do=js")!))
    #expect(!SpiderProxy.handles(URL(string: "https://img.example/proxy?do=js")!))
    // A cover's address stays whole, media-server token names included: the source reads it.
    let address = URL(string: "http://127.0.0.1:9978/proxy?do=js&siteKey=a&api_key=1")!
    #expect(PosterResource(url: address).url == address)
}

@Test func javaScriptSourcesAnswerTheirOwnProxy() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("spider-proxy-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/spider.js", key: "站点 1", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: spider)
    defer { session.close() }
    func answer(_ params: [String: String]) async throws -> [String: JSONValue] {
        let envelope = try await session.call(params)
        let result = try #require(envelope["result"]?.string, "\(envelope)")
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))
    }
    // The address names the source, as FongMi's do.
    let home = try await answer([:])
    let poster = try #require(home["list"]?.array?.first?.object?["vod_pic"]?.string)
    #expect(poster == "http://127.0.0.1:9978/proxy?do=js&siteKey=%E7%AB%99%E7%82%B9%201&url=https%3A%2F%2Fimg.example%2F1.enc")
    #expect(SpiderProxy.handles(try #require(URL(string: poster))))

    func proxy(_ query: String) async throws -> LoopbackPlaylist.Answer { try LoopbackPlaylist.Answer(try await answer(["proxy": query])) }
    #expect(try await proxy("do=js&k=base64") == LoopbackPlaylist.Answer(status: 200, body: Data(base64Encoded: "iVBORw0=")!, location: nil))
    #expect(try await proxy("do=js&k=bytes").body == Data([255, 216, 255]))
    #expect(try await proxy("do=js&k=list").body == Data([1, 2, 255]))
    #expect(try await proxy("do=js&k=text").body == Data("中".utf8))
    let moved = try await proxy("do=js&k=moved")
    #expect(moved.status == 302 && moved.location == URL(string: "https://img.example/plain.jpg"))
    // A relative Location resolves against the proxy address that was asked, not dropped.
    let relative = try await proxy("do=js&k=moved-relative")
    #expect(relative.location == URL(string: "http://127.0.0.1:9978/proxy?do=js&k=bytes"))
    let protocolRelative = try await proxy("do=js&k=moved-protocol-relative")
    #expect(protocolRelative.location == URL(string: "http://img.example/plain.jpg"))
    // A raw `+` in the query reaches the spider as `+`, as the app reads the same query.
    let plus = try await proxy("do=js&url=https://img.example/a+b.jpg")
    #expect(try JSONDecoder().decode([String: String].self, from: plus.body)["url"] == "https://img.example/a+b.jpg")
    // The spider gets the address's query, decoded.
    let echoed = try await proxy(String(poster.split(separator: "?", maxSplits: 1)[1]))
    #expect(echoed.status == 404)
    let params = try JSONDecoder().decode([String: String].self, from: echoed.body)
    #expect(params == ["do": "js", "siteKey": "站点 1", "url": "https://img.example/1.enc"])
}

import Foundation
import Testing
@testable import TVCore

@Test func webPlayerPagesYieldTheMediaTheyEmbed() throws {
    let base = URL(string: "https://site.example/play/1-1.html")!
    let plain = #"<script>var player_aaaa={"flag":"play","encrypt":0,"url":"https:\/\/cdn.example\/a\/index.m3u8"};</script>"#
    #expect(WebPlayback.embeddedMedia(in: plain, base: base)?.absoluteString == "https://cdn.example/a/index.m3u8")
    let encoded = Data("https%3A%2F%2Fcdn.example%2Fb.mp4".utf8).base64EncodedString()
    let hidden = #"<script>var player_data = {"encrypt":2,"url":"\#(encoded)"}</script>"#
    #expect(WebPlayback.embeddedMedia(in: hidden, base: base)?.absoluteString == "https://cdn.example/b.mp4")
    let inline = #"new DPlayer({video: {url: 'https:\/\/v.example\/x\/index.m3u8?sign=1'}})"#
    #expect(WebPlayback.embeddedMedia(in: inline, base: base)?.absoluteString == "https://v.example/x/index.m3u8?sign=1")
    let attribute = #"<div id="video-player" data-src="/hls/abc/master.m3u8"></div>"#
    #expect(WebPlayback.embeddedMedia(in: attribute, base: base)?.absoluteString == "https://site.example/hls/abc/master.m3u8")
    let attributeQuery = #"<div data-url='stream/index.m3u8?token=1&amp;exp=2'></div>"#
    #expect(WebPlayback.embeddedMedia(in: attributeQuery, base: base)?.absoluteString == "https://site.example/play/stream/index.m3u8?token=1&exp=2")
    #expect(WebPlayback.embeddedMedia(in: "<html><body>no video</body></html>", base: base) == nil)
}

@Test func parseServicesKeepTypeAndHeaders() throws {
    let config = try Subscription.parse(Data(#"""
    {"sites":[{"key":"a","api":"https://example.com/api","type":1}],
     "parses":[{"name":"json","type":1,"url":"https://jx.example/?url=","ext":{"header":{"Origin":"https://jx.example"}}},
               {"name":"web","type":"0","url":"https://web.example/?url="},
               {"name":"broken"}]}
    """#.utf8), origin: URL(string: "https://example.com/tv.json")!)
    #expect(config.parseServices == [
        ParseService(name: "json", type: 1, url: "https://jx.example/?url=", headers: ["Origin": "https://jx.example"]),
        ParseService(name: "web", type: 0, url: "https://web.example/?url=", headers: [:]),
    ])
}

@Test func sniffSubscriptionReadsAdsRulesAndParseFlags() throws {
    let config = try Subscription.parse(Data(#"""
    {"sites":[{"key":"a","api":"https://example.com/api","type":1}],
     "ads":["ads.example","tracker"],
     "rules":[{"hosts":"player.example","regex":["token"],"script":["open()"],"exclude":[".html"],"click":[".close"]},
              {"hosts":["other.example"],"regex":"one"}],
     "parses":[{"name":"mix","type":4,"url":"csp_Mix","click":"parseClick()","ext":{"flag":["线路1","线路2"],"header":{"Referer":"https://jx.example"}}}]}
    """#.utf8), origin: URL(string: "https://example.com/tv.json")!)
    #expect(config.sniffAds == ["ads.example", "tracker"])
    #expect(config.sniffRules.count == 2)
    #expect(config.sniffRules[0] == SniffRule(hosts: ["player.example"], regex: ["token"], script: ["open()"], exclude: [".html"], click: [".close"]))
    #expect(config.sniffRules[1].regex == ["one"])
    #expect(config.parseServices == [
        ParseService(name: "mix", type: 4, url: "csp_Mix", headers: ["Referer": "https://jx.example"], flags: ["线路1", "线路2"], click: "parseClick()")
    ])
}

@Test func jsonParseServicesFollowTheEpisodeFlag() {
    let qq = ParseService(name: "qq", type: 1, url: "https://qq.example/?url=", headers: [:], flags: ["qq"])
    let mgtv = ParseService(name: "mgtv", type: 1, url: "https://mgtv.example/?url=", headers: [:], flags: ["mgtv"])
    let generic = ParseService(name: "generic", type: 1, url: "https://jx.example/?url=", headers: [:])
    let web = ParseService(name: "web", type: 0, url: "https://web.example/?url=", headers: [:], flags: ["qq"])
    let loopback = ParseService(name: "loopback", type: 1, url: "http://127.0.0.1:9978/?url=", headers: [:], flags: ["qq"])
    let parses = [qq, mgtv, generic, web, loopback]
    // A parser scoped to another line is not sent the page, and neither is the
    // unflagged one once a parser names this flag — the super-parse rule.
    #expect(WebPlayback.jsonParsers(parses, flag: "qq") == [qq])
    #expect(WebPlayback.jsonParsers(parses, flag: "mgtv") == [mgtv])
    // No parser names the flag (or the episode carries none): all eligible
    // type 1 parsers stay in, as before.
    #expect(WebPlayback.jsonParsers(parses, flag: "youku") == [qq, mgtv, generic])
    #expect(WebPlayback.jsonParsers(parses, flag: "") == [qq, mgtv, generic])
}

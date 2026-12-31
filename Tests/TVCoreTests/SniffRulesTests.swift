import Foundation
import Testing
@testable import TVCore

private let media = "https://cdn.example/video/abcd.m3u8"
private let page = "https://player.example/watch/1"

@Test func sniffRulesRejectExcludedMediaAndAcceptARuleRegex() {
    let excluded = SniffRule(hosts: ["cdn.example"], exclude: [".m3u8"])
    #expect(SniffRules.isVideo(url: media, pageURL: page, detect: true, rules: [excluded]) == false)
    let forced = SniffRule(hosts: ["cdn.example"], regex: ["cdn.example"])
    #expect(SniffRules.isVideo(url: "https://cdn.example/no-extension", pageURL: page, detect: true, rules: [forced]))
}

@Test func sniffRulesUseTVBoxSuffixChecks() {
    #expect(SniffRules.isVideo(url: "https://jx.example/?url=http://cdn.example/a.m3u8", pageURL: page, detect: true, rules: []) == false)
    #expect(SniffRules.isVideo(url: "https://jx.example/?v=http://cdn.example/a.m3u8", pageURL: page, detect: true, rules: []) == false)
    #expect(SniffRules.isVideo(url: "https://site.example/play.html", pageURL: page, detect: true, rules: []) == false)
    #expect(SniffRules.isVideo(url: "https://cdn.example/video/tos/plain", pageURL: page, detect: true, rules: []))
    #expect(SniffRules.isVideo(url: "rtmp://live.example/app/stream", pageURL: page, detect: true, rules: []))
    #expect(SniffRules.isVideo(url: "https://a.co/b.m3u8", pageURL: page, detect: true, rules: []) == false)
    #expect(SniffRules.isVideo(url: media + "?file=play.html", pageURL: page, detect: true, rules: []))
}

@Test func sniffRulesBlockAdsButNotCloudflareOrLocalDocuments() {
    let ads = ["ads.example"]
    #expect(SniffRules.decision(url: "https://ads.example/a.m3u8", pageURL: page, detect: true, followedCount: 0, ads: ads, rules: []) == .block)
    #expect(SniffRules.decision(url: "not a url", pageURL: page, detect: true, followedCount: 0, ads: ads, rules: []) == .block)
    #expect(SniffRules.decision(url: "about:blank", pageURL: page, detect: true, followedCount: 0, ads: ads, rules: []) == .allow)
    #expect(SniffRules.decision(url: "data:text/plain,hi", pageURL: page, detect: true, followedCount: 0, ads: ["data"], rules: []) == .allow)
    let cloudflare = "https://challenges.cloudflare.com/turnstile/v0"
    #expect(SniffRules.decision(url: cloudflare, pageURL: page, detect: true, followedCount: 0, ads: ["cloudflare"], rules: []) == .allow)
    let broken = SniffRule(exclude: ["("])
    #expect(SniffRules.isVideo(url: media, pageURL: page, detect: true, rules: [broken]))
}

/// A page looked through for its video can't hand over to an app of its own; what it loads on the web still goes on.
@Test func sniffedPagesCannotOpenOtherApps() {
    func decision(_ url: String) -> SniffDecision {
        SniffRules.decision(url: url, pageURL: "https://example.com/play", detect: true, followedCount: 0, ads: [], rules: [])
    }
    #expect(decision("exampleapp://video/1") == .block)
    #expect(decision("ExampleApp://open?id=1") == .block)
    #expect(decision("https://example.com/style.css") == .allow)
    #expect(decision("wss://example.com/socket") == .allow)
    #expect(decision("about:blank") == .allow)
    #expect(decision("exampleapp://video/1.m3u8") != .allow)
}

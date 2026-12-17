import Foundation
import Testing
@testable import TVCore

@Suite("App deep links")
struct AppLinkTests {
    private func link(_ text: String) -> AppLink? { URL(string: text).flatMap(AppLink.init(url:)) }

    @Test func searchSourcePlayAndContinueAreRead() {
        #expect(link("yingxia://search?q=%E4%B8%89%E4%BD%93") == .search("三体"))
        #expect(link("YINGXIA://Search?query=%20the%20%20office%0A") == .search("the office"))
        #expect(link("yingxia://source/qa-standard") == .source("qa-standard"))
        #expect(link("yingxia://source?key=a%2Fb") == .source("a/b"))
        #expect(link("yingxia://play?url=https%3A%2F%2Fexample.com%2Fa.m3u8") == .play(URL(string: "https://example.com/a.m3u8")!))
        #expect(link("yingxia://play?url=example.com/v.mp4") == .play(URL(string: "http://example.com/v.mp4")!))
        #expect(link("yingxia://continue") == .continueWatching)
    }

    @Test func anythingElseIsLeftAlone() {
        // Files, other schemes and hostless addresses never play.
        #expect(link("yingxia://play?url=file%3A%2F%2F%2Fetc%2Fpasswd") == nil)
        #expect(link("yingxia://play?url=javascript%3Aalert(1)") == nil)
        #expect(link("yingxia://play?url=") == nil)
        #expect(link("yingxia://play") == nil)
        // Empty, missing or over-long text, and extra path parts.
        #expect(link("yingxia://search?q=%20%20") == nil)
        #expect(link("yingxia://search") == nil)
        #expect(link("yingxia://search?q=" + String(repeating: "a", count: 201)) == nil)
        #expect(link("yingxia://source/") == nil)
        #expect(link("yingxia://source/a/b") == nil)
        // The scheme's other links, and other schemes.
        #expect(link("yingxia://widget/watch?id=1") == nil)
        #expect(link("yingxia://import?url=https%3A%2F%2Fexample.com") == nil)
        #expect(link("https://search?q=a") == nil)
    }

    @Test func aLinkReadsBackAsItself() {
        for value in [AppLink.search("海贼王 & one piece?"), .source("a/b c"), .play(URL(string: "https://example.com/a?b=1&c=2")!), .continueWatching] {
            #expect(AppLink(url: value.url) == value)
        }
    }
}

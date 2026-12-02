import Foundation
import Testing
@testable import TVCore

// The local proxies (HLSProxy, MediaRelay) apply the shared rewrite once, where each upstream
// request is built. These are the two properties that make that safe: one application is one
// hop, and an address that already names the alias is not redirected a second time.

@Test func rewriteAppliesASingleHop() {
    let redirects = [HostRedirect(pattern: "a.example", target: "b.example"),
                     HostRedirect(pattern: "b.example", target: "c.example")]
    let url = URL(string: "https://a.example/live/index.m3u8")!
    #expect(HostRedirects.rewrite(url, using: redirects).host() == "b.example")
}

@Test func anAddressAlreadyAtTheAliasIsLeftAlone() {
    let redirects = [HostRedirect(pattern: "a.example", target: "b.example")]
    let url = URL(string: "https://b.example/live/segment1.ts")!
    #expect(HostRedirects.rewrite(url, using: redirects) == url)
}

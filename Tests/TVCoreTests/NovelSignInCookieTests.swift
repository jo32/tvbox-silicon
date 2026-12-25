import Testing
@testable import TVCore

@Test func novelSignInCookiesKeepTheSitesOwn() {
    // The page's own host and its parent domain, as before.
    #expect(NovelSignInCookies.applies(cookieDomain: "www.example.com", pageHost: "www.example.com"))
    #expect(NovelSignInCookies.applies(cookieDomain: ".example.com", pageHost: "www.example.com"))
    // The account API's host on the same site (#7503): the session cookie set for it is kept.
    #expect(NovelSignInCookies.applies(cookieDomain: "api.example.com", pageHost: "www.example.com"))
    #expect(NovelSignInCookies.applies(cookieDomain: "api.example.com.cn", pageHost: "www.example.com.cn"))
    // Another site's cookies, and a lookalike suffix, stay out.
    #expect(!NovelSignInCookies.applies(cookieDomain: "api.other.com", pageHost: "www.example.com"))
    #expect(!NovelSignInCookies.applies(cookieDomain: "notexample.com", pageHost: "www.example.com"))
    #expect(!NovelSignInCookies.applies(cookieDomain: "", pageHost: "www.example.com"))
    // An address is its own domain.
    #expect(NovelSignInCookies.applies(cookieDomain: "192.168.1.2", pageHost: "192.168.1.2"))
    #expect(!NovelSignInCookies.applies(cookieDomain: "192.168.1.3", pageHost: "192.168.1.2"))
}

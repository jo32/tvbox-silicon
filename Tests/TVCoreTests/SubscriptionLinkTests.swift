import Foundation
import Testing
@testable import TVCore

@Test func importLinkReadsTheAddressAndName() throws {
    let url = try #require(URL(string: "yingxia://import?url=https%3A%2F%2Fexample.com%2Ftv.json&name=%E9%A5%AD%E5%A4%AA%E7%A1%AC"))
    let link = try #require(SubscriptionImportLink(url))
    #expect(link.address.absoluteString == "https://example.com/tv.json")
    #expect(link.name == "饭太硬")
    #expect(link.id == link.address.absoluteString)
}

@Test func importLinkKeepsAQueryTheAddressCarries() throws {
    let address = "https://example.com/tv.json?token=abc&v=2"
    let encoded = try #require(address.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
    let url = try #require(URL(string: "yingxia://import?url=\(encoded)"))
    let link = try #require(SubscriptionImportLink(url))
    #expect(link.address.absoluteString == address)
    #expect(link.name == nil)
}

@Test func importLinkRefusesAnythingTheAppWouldNotFetch() throws {
    for text in ["yingxia://import",
                 "yingxia://import?url=",
                 "yingxia://import?url=file%3A%2F%2F%2Fetc%2Fhosts",
                 "yingxia://import?url=javascript%3Aalert(1)",
                 "yingxia://import?url=not%20an%20address",
                 "https://example.com/import?url=https%3A%2F%2Fexample.com%2Ftv.json",
                 "yingxia://douyin-login?host=1.2.3.4&port=9&key=abc"] {
        let url = try #require(URL(string: text), "\(text)")
        #expect(SubscriptionImportLink(url) == nil, "\(text)")
    }
}

@Test func importLinkRoundTripKeepsTheAddressAndTrimsTheName() throws {
    let address = try #require(URL(string: "https://example.com/tv.json?token=abc"))
    let link = SubscriptionImportLink(address: address, name: "  Living Room  ")
    #expect(link.name == "Living Room")
    let again = try #require(SubscriptionImportLink(link.url))
    #expect(again.address == address)
    #expect(again.name == "Living Room")
    let unnamed = try #require(SubscriptionImportLink(SubscriptionImportLink(address: address).url))
    #expect(unnamed.name == nil)
    #expect(SubscriptionImportLink(address: address, name: "   ").name == nil)
}

@Test func importLinkReadsAnAddressAsSettingsDoes() throws {
    // A Chinese domain, as many TVBox addresses are, arrives in Punycode, as Settings fetches it.
    let idn = try #require(URL(string: "yingxia://import?url=http%3A%2F%2Fwww.%E9%A5%AD%E5%A4%AA%E7%A1%AC.net%2Ftv"))
    #expect(SubscriptionImportLink(idn)?.address.absoluteString == "http://www.xn--sss604efuw.net/tv")
    // Settings repairs a missing slash after the scheme; a link does too.
    let slash = try #require(URL(string: "yingxia://import?url=https%3A%2Fexample.com%2Ftv.json"))
    #expect(SubscriptionImportLink(slash)?.address.absoluteString == "https://example.com/tv.json")
}

/// `type=` sends an import link to a subtitle source, a danmaku server or a badge pack (#7416); every other link reads as before.
@Test func importLinkTypeNamesWhatItAdds() throws {
    let address = "url=https%3A%2F%2Fexample.com%2Fa.js"
    for (type, kind) in [("subtitle", SettingImportLink.Kind.subtitle), ("danmaku", .danmaku), ("badges", .badges), ("Badges", .badges)] {
        let url = try #require(URL(string: "yingxia://import?type=\(type)&\(address)"))
        let link = try #require(SettingImportLink(url), "\(type)")
        #expect(link.kind == kind)
        #expect(link.address.absoluteString == "https://example.com/a.js")
        // Never both: a subtitle script must not be offered as a subscription.
        #expect(SubscriptionImportLink(url) == nil, "\(type)")
    }
    for text in ["yingxia://import?\(address)", "yingxia://import?type=subscription&\(address)", "yingxia://import?type=other&\(address)"] {
        let url = try #require(URL(string: text))
        #expect(SettingImportLink(url) == nil, "\(text)")
        #expect(SubscriptionImportLink(url)?.address.absoluteString == "https://example.com/a.js", "\(text)")
    }
    for text in ["yingxia://import?type=subtitle", "yingxia://import?type=badges&url=file%3A%2F%2F%2Fetc%2Fhosts", "yingxia://search?type=danmaku&\(address)"] {
        #expect(SettingImportLink(try #require(URL(string: text))) == nil, "\(text)")
    }
}

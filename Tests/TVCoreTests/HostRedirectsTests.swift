import Foundation
import Testing
@testable import TVCore

private let live = "\"sites\": [{\"key\": \"a\", \"name\": \"A\", \"type\": 0, \"api\": \"https://a.example/api\"}]"

private func subscription(_ json: String) throws -> Subscription {
    try Subscription.parse(Data(json.utf8), origin: URL(string: "https://config.example/")!)
}

@Test func hostsEntriesParseInOrderAndLaterOnesWin() throws {
    let sub = try subscription("{\(live), \"hosts\": [\"a.example=one.example\", \"b.example=two.example\", \"a.example=final.example\"]}")
    #expect(sub.hostRedirects == [HostRedirect(pattern: "a.example", target: "final.example"),
                                  HostRedirect(pattern: "b.example", target: "two.example")])
}

@Test func hostsEntriesDropTheBrokenOnes() throws {
    let sub = try subscription("{\(live), \"hosts\": [\"noequals\", \"=alias.example\", \"a.example=\", \"b.example=ip\", \"c.example=https://x.example/\", \"d.example=ok.example\"]}")
    #expect(sub.hostRedirects == [HostRedirect(pattern: "d.example", target: "ok.example")])
}

@Test func dohProvidersParseAndKeepTheirBootstrapAddresses() throws {
    let sub = try subscription("{\(live), \"doh\": [{\"name\": \"Ali\", \"url\": \"https://dns.alidns.com/dns-query\", \"ips\": [\"223.5.5.5\"]}, {\"url\": \"https://doh.pub/dns-query\"}, {\"name\": \"broken\"}]}")
    #expect(sub.dohProviders == [DohProvider(name: "Ali", url: "https://dns.alidns.com/dns-query", ips: ["223.5.5.5"]),
                                 DohProvider(name: "https://doh.pub/dns-query", url: "https://doh.pub/dns-query")])
}

@Test func anExactEntryBeatsAContainingOne() {
    let redirects = [HostRedirect(pattern: "cmvideo.cn", target: "generic.example"),
                     HostRedirect(pattern: "cache.ott.cmvideo.cn", target: "exact.example")]
    #expect(HostRedirects.target(for: "cache.ott.cmvideo.cn", in: redirects) == "exact.example")
    #expect(HostRedirects.target(for: "other.cmvideo.cn", in: redirects) == "generic.example")
    #expect(HostRedirects.target(for: "unrelated.example", in: redirects) == nil)
}

@Test func aRegexEntryMustMatchTheWholeName() {
    let redirects = [HostRedirect(pattern: "cache\\d+\\.example", target: "cdn.example")]
    #expect(HostRedirects.target(for: "cache7.example", in: redirects) == "cdn.example")
    #expect(HostRedirects.target(for: "xcache7.example", in: redirects) == nil)
}

@Test func rewriteSwapsOnlyTheHost() {
    let redirects = [HostRedirect(pattern: "cache.ott.cmvideo.cn", target: "base-v4-free.cdn.example")]
    let url = URL(string: "https://cache.ott.cmvideo.cn:8443/live/index.m3u8?token=a=b&x=1")!
    #expect(HostRedirects.rewrite(url, using: redirects).absoluteString == "https://base-v4-free.cdn.example:8443/live/index.m3u8?token=a=b&x=1")
    let other = URL(string: "https://other.example/live/index.m3u8")!
    #expect(HostRedirects.rewrite(other, using: redirects) == other)
    #expect(HostRedirects.rewrite(url, using: []) == url)
}

@Test func aMergeKeepsEverySubscriptionsHostsAndTheFirstDoh() throws {
    let one = try subscription("{\(live), \"hosts\": [\"a.example=one.example\"], \"doh\": [{\"name\": \"One\", \"url\": \"https://one.example/dns-query\"}]}")
    let two = try subscription("{\(live), \"hosts\": [\"a.example=one.example\", \"b.example=two.example\"], \"doh\": [{\"name\": \"Two\", \"url\": \"https://two.example/dns-query\"}]}")
    let merged = try #require(Subscription.merge([one, two]))
    #expect(merged.hostRedirects == [HostRedirect(pattern: "a.example", target: "one.example"),
                                     HostRedirect(pattern: "b.example", target: "two.example")])
    #expect(merged.dohProviders.map(\.name) == ["One"])
}

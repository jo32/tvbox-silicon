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

@Test func rewriteSwapsOnlyTheHost() {
    let redirects = [HostRedirect(pattern: "cache.ott.cmvideo.cn", target: "base-v4-free.cdn.example")]
    let url = URL(string: "https://cache.ott.cmvideo.cn:8443/live/index.m3u8?token=a=b&x=1")!
    #expect(HostRedirects.rewrite(url, using: redirects).absoluteString == "https://base-v4-free.cdn.example:8443/live/index.m3u8?token=a=b&x=1")
    let other = URL(string: "https://other.example/live/index.m3u8")!
    #expect(HostRedirects.rewrite(other, using: redirects) == other)
    #expect(HostRedirects.rewrite(url, using: []) == url)
}

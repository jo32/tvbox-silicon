import Foundation
import Testing
@testable import TVCore

private func switchSite(_ key: String, name: String? = nil, origin: URL? = nil) -> Site {
    var site = Site(key: key, name: name ?? key, type: 1, api: "https://example.com/" + key, raw: ["key": .string(key)])
    site.provenance = origin.map { SourceProvenance(origin: $0, spider: nil) }
    return site
}

@Test func sourceSwitchNeverUsesAnUnrelatedSubscription() {
    let first = URL(string: "https://a.example/sub")!
    let second = URL(string: "https://b.example/sub")!
    let current = switchSite("current", origin: first)
    let other = switchSite("other", origin: second)
    let sibling = switchSite("sibling", origin: first)
    let unknown = switchSite("unknown")
    #expect(SitePageSwitch.inSubscription(of: current, from: [other, current, sibling, unknown]).map(\.id) == ["current", "sibling"])
    #expect(SitePageSwitch.inSubscription(of: unknown, from: [unknown, current]).isEmpty)
}

@Test func sourceSwitchSearchAndBoundPreserveSelectedSource() {
    let sites = (0..<201).map { switchSite("source" + String($0)) }
    let result = SitePageSwitch.matching(sites + [sites[0]], query: "", selectedID: "source200")
    #expect(result.count == 200)
    #expect(result.last?.id == "source200")
    let named = switchSite("example", name: "玩偶")
    #expect(SitePageSwitch.matching([named, named, sites[0]], query: "wo", selectedID: "example").map(\.id) == ["example"])
}

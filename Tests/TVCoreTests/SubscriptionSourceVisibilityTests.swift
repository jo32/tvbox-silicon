import Foundation
import Testing
@testable import TVCore

@Test @MainActor func subscriptionVisibilityRowsIncludeUserHiddenSourcesWithoutMerging() throws {
    let origin = URL(string: "https://one.example/config.json")!
    let other = URL(string: "https://two.example/config.json")!
    let data = Data(#"{"sites":[{"key":"one","name":"First","type":1,"api":"./api"},{"key":"two","name":"Second","type":1,"api":"./other"},{"key":"secret","type":1,"api":"./search","hide":1},{"key":"unsupported","type":9,"api":"./unsupported"}]}"#.utf8)
    let copy = try Subscription.parse(data, origin: origin)
    let suite = "subscription.visibility." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let rows = SubscriptionSourceVisibility.sources(in: copy)
    #expect(rows.map(\.sourceKey) == ["one", "two"])
    let first = try #require(rows.first)
    hidden.setHidden([first], origin: origin, hidden: true)
    #expect(SubscriptionSourceVisibility.sources(in: copy).map(\.sourceKey) == ["one", "two"])
    #expect(hidden.contains(first, origin: origin))
    #expect(!hidden.contains(first, origin: other))
    hidden.setHidden([first], origin: origin, hidden: false)
    #expect(!hidden.contains(first, origin: origin))
}

@Test func subscriptionVisibilityPagesNeverDropTheLastSources() {
    let sites = (0..<251).map {
        Site(key: String($0), name: String($0), type: 1, api: "https://example.com", raw: [:])
    }
    let pages = (0..<3).map { SubscriptionSourceVisibility.page(of: sites, index: $0) }
    #expect(pages.flatMap { $0.sites }.map(\.key) == sites.map(\.key))
    #expect(pages.map { $0.sites.count } == [100, 100, 51])
    #expect(SubscriptionSourceVisibility.page(of: sites, index: 999).index == 2)
    #expect(SubscriptionSourceVisibility.page(of: [], index: 2).sites.isEmpty)
    #expect(SubscriptionSourceVisibility.page(of: sites, index: -1).index == 0)
}

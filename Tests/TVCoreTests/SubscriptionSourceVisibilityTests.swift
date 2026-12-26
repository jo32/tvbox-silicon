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

/// Recent Subscriptions never shows a subscription switched off or with every source hidden (#10087), even
/// when that leaves the shelf empty; one with a source still shown, and one whose copy hasn't loaded, stay.
@Test func recentShelfLeavesOutOffAndAllHiddenSubscriptions() {
    let hidden = URL(string: "https://hidden.example/config.json")!
    let mixed = URL(string: "https://mixed.example/config.json")!
    let plain = URL(string: "https://plain.example/config.json")!
    let entries = [
        SubscriptionEntry(address: "off", enabled: false),
        SubscriptionEntry(address: "hidden"),
        SubscriptionEntry(address: "mixed"),
        SubscriptionEntry(address: "plain"),
        SubscriptionEntry(address: "unloaded"),
    ]
    let origins = ["off": plain, "hidden": hidden, "mixed": mixed, "plain": plain]
    let shown = SubscriptionSourceVisibility.recentShelf(entries, origin: { origins[$0.address] },
                                                         hiddenOrigins: [hidden, mixed],
                                                         visibleOrigins: [mixed, plain])
    #expect(shown.map(\.address) == ["mixed", "plain", "unloaded"])
    let allHidden = SubscriptionSourceVisibility.recentShelf(entries, origin: { origins[$0.address] ?? hidden },
                                                             hiddenOrigins: [hidden, mixed, plain],
                                                             visibleOrigins: [])
    #expect(allHidden.isEmpty)
}

/// The shelf reads what is hidden from the groups the page itself makes (#8963, #10087).
@Test func recentShelfFindsHiddenSourcesInThePagesGroups() throws {
    func copy(_ name: String, _ keys: [String]) throws -> Subscription {
        let sites = keys.map { #"{"key":"\#($0)","name":"\#($0)","type":1,"api":"https://api.example/\#($0)"}"# }.joined(separator: ",")
        return try Subscription.parse(Data(#"{"sites":[\#(sites)]}"#.utf8), origin: URL(string: "https://\(name).example/a.json")!)
    }
    let documents = ["hidden": try copy("hidden", ["one", "two"]), "mixed": try copy("mixed", ["three", "four"]), "plain": try copy("plain", ["five"])]
    let entries = ["hidden", "mixed", "plain"].map { SubscriptionEntry(address: $0) }
    let merged = try #require(Subscription.merge(entries.compactMap { documents[$0.address] }))
    func shelf(hiding keys: Set<String>) -> [String] {
        let groups = SourceGroups.make(entries: entries, documents: documents, builtIns: [], builtInOrigin: merged.origin, mergedSites: merged.sites,
                                       pinOrder: [], userHidden: { keys.contains($0.key) }, includeHidden: false, jarURL: nil)
        return SubscriptionSourceVisibility.recentShelf(entries, origin: { documents[$0.address]?.origin }, groups: groups).map(\.address)
    }
    #expect(shelf(hiding: []) == ["hidden", "mixed", "plain"])
    #expect(shelf(hiding: ["one", "two", "three"]) == ["mixed", "plain"])
    #expect(shelf(hiding: ["one", "two", "three", "four", "five"]).isEmpty)
}

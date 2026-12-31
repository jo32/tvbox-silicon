import Foundation
import Testing
@testable import TVCore

/// A search kept to one subscription leaves the others out until the scope is cleared or reset (#10843).
@MainActor @Test func searchKeepsToOneSubscription() throws {
    func part(_ name: String) throws -> Subscription {
        try Subscription.parse(Data(#"{"sites":[{"key":"NAME","name":"NAME","type":1,"api":"https://NAME.example.com/api"}]}"#.replacingOccurrences(of: "NAME", with: name).utf8),
                               origin: URL(string: "https://\(name).example.com/config")!)
    }
    let one = try part("one"), two = try part("two")
    let merged = try #require(Subscription.merge([one, two]))
    let scope = SubscriptionSearchScope(origin: one.origin, title: "One")
    #expect(merged.sites.filter(scope.contains).map(\.key) == ["one"])

    let model = SearchModel(store: nil)
    model.limit(to: scope)
    var offered: [String] = []
    // Every source is turned away, so nothing is asked; only those inside the scope get this far.
    model.search("word", config: merged) { offered.append($0.key); return true }
    #expect(offered == ["one"])
    model.limit(to: nil)
    offered = []
    model.search("word", config: merged) { offered.append($0.key); return true }
    #expect(Set(offered) == ["one", "two"])
    model.limit(to: scope)
    model.reset()
    #expect(model.scope == nil)
}

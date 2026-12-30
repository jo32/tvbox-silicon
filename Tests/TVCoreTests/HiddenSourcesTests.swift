import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}

@Test @MainActor func hiddenSourcesPersistAndStayQualifiedBySubscription() throws {
    let suite = "hidden." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = source("a")
    let hidden = HiddenSources(defaults: defaults)
    #expect(!hidden.contains(site, origin: origin))
    hidden.toggle(site, origin: origin)
    #expect(hidden.contains(site, origin: origin))
    #expect(hidden.containsAll([site], origin: origin))
    #expect(!hidden.containsAll([site, source("b")], origin: origin))
    #expect(!hidden.containsAll([], origin: origin))
    #expect(HiddenSources(defaults: defaults).contains(site, origin: origin))
    #expect(!hidden.contains(site, origin: URL(string: "https://other.example/a.json")!))
    hidden.toggle(site, origin: origin)
    #expect(!hidden.contains(site, origin: origin))
    hidden.insert(site, origin: origin)
    hidden.insert(site, origin: origin)
    #expect(hidden.contains(site, origin: origin))
}

@Test @MainActor func hiddenSourcesFollowARefreshRedirect() throws {
    let suite = "hidden.refresh." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let hidden = HiddenSources(defaults: defaults)
    let entry = SubscriptionEntry(address: "https://example.org/latest")
    let old = URL(string: "https://cdn.example/config?version=1")!
    let new = URL(string: "https://cdn.example/config?version=2")!
    let data = Data(#"{"sites":[{"key":"a","type":1,"api":"./api"}]}"#.utf8)
    let first = try Subscription.parse(data, origin: old)
    let refreshed = try Subscription.parse(data, origin: new)
    var documents = [entry.address: first]
    let before = try #require(Subscription.merge([first]))
    hidden.insert(before.sites[0], origin: before.origin)
    if let previous = entry.replaceCopy(with: refreshed, in: &documents) {
        hidden.moveOrigin(from: previous, to: refreshed.origin)
    }
    let after = try #require(Subscription.merge(Array(documents.values)))
    #expect(after.sites[0].origin(or: origin) == new)
    #expect(HiddenSources(defaults: defaults).contains(after.sites[0], origin: after.origin))
    #expect(!hidden.contains(source("a"), origin: old))
    #expect(entry.replaceCopy(with: refreshed, in: &documents) == nil)
    documents["https://example.org/other"] = refreshed
    #expect(entry.replaceCopy(with: first, in: &documents) == nil)
}

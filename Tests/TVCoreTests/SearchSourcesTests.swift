import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}

@MainActor private func fresh() throws -> (SearchSources, UserDefaults, String) {
    let suite = "searchSources." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (SearchSources(defaults: defaults), defaults, suite)
}

@Test @MainActor func everySourceIsSearchedUntilOneIsLeftOut() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = source("a"), b = source("b")
    #expect(!scope.isLimited)
    #expect(scope.includes(a, origin: origin) && scope.includes(b, origin: origin))
    scope.set([a], origin: origin, included: false)
    #expect(scope.isLimited)
    #expect(!scope.includes(a, origin: origin))
    #expect(scope.includes(b, origin: origin))
    // Another subscription's source of the same key is another source.
    #expect(scope.includes(a, origin: URL(string: "https://other.example/a.json")!))
    // Saved.
    #expect(!SearchSources(defaults: defaults).includes(a, origin: origin))
    scope.set([a], origin: origin, included: true)
    #expect(!scope.isLimited)
}

/// The difference between the two rules: a source the subscription adds later.
@Test @MainActor func aNewSourceIsSearchedUnderABlacklistAndNotUnderAWhitelist() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = source("a"), b = source("b"), c = source("c"), later = source("later")
    scope.set([c], origin: origin, included: false)
    #expect(scope.includes(later, origin: origin))

    // Switching keeps what is ticked: a and b.
    scope.setMode(.only, sites: [a, b, c], origin: origin)
    #expect(scope.mode == .only)
    #expect(scope.includes(a, origin: origin) && scope.includes(b, origin: origin))
    #expect(!scope.includes(c, origin: origin))
    #expect(!scope.includes(later, origin: origin))
    #expect(scope.savedKeys.count == 2)

    // And back: c stays out, the new one is searched again.
    scope.setMode(.except, sites: [a, b, c], origin: origin)
    #expect(!scope.includes(c, origin: origin))
    #expect(scope.includes(later, origin: origin))
    #expect(SearchSources(defaults: defaults).mode == .except)
}

@Test @MainActor func anEmptyWhitelistSearchesNothingAndResetSearchesEverything() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = source("a")
    scope.setMode(.only, sites: [], origin: origin)
    #expect(scope.isLimited)
    #expect(!scope.includes(a, origin: origin))
    scope.set([a], origin: origin, included: true)
    #expect(scope.includes(a, origin: origin))
    scope.reset()
    #expect(scope.mode == .except && !scope.isLimited && scope.includes(a, origin: origin))
}

@Test @MainActor func iCloudCarriesTheRuleWithTheList() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let (other, otherDefaults, otherSuite) = try fresh()
    defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
    let a = source("a"), b = source("b")
    var changes = 0
    scope.onChange = { changes += 1 }
    scope.setMode(.only, sites: [a, b], origin: origin)
    scope.set([b], origin: origin, included: false)
    #expect(changes == 2)
    #expect(scope.syncItems.first == SearchSources.onlyItem)

    other.onChange = { Issue.record("adopting isn't a change to send back") }
    other.adoptSync(scope.syncItems)
    #expect(other.mode == .only)
    #expect(other.includes(a, origin: origin) && !other.includes(b, origin: origin))
    other.adoptSync([])
    #expect(other.mode == .except && !other.isLimited)
}

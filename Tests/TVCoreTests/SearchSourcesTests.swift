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

/// Saved groups (#3404, #6983): a named snapshot switches the whole scope in one tap.
@Test @MainActor func savedGroupsSwitchTheWholeScope() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = source("a"), b = source("b"), c = source("c")
    scope.setMode(.only, sites: [a, b, c], origin: origin)
    scope.set([c], origin: origin, included: false)
    scope.saveGroup(named: " 4K ")
    #expect(scope.groups.map(\.name) == ["4K"])
    #expect(scope.isCurrent(scope.groups[0]))

    // Back to everything, then one tap restores the group.
    scope.reset()
    #expect(!scope.isLimited)
    scope.apply(scope.groups[0])
    #expect(scope.mode == .only)
    #expect(scope.includes(a, origin: origin) && scope.includes(b, origin: origin))
    #expect(!scope.includes(c, origin: origin))

    // Groups survive a relaunch; renaming, updating and deleting stick too.
    let again = SearchSources(defaults: defaults)
    #expect(again.groups.map(\.name) == ["4K"])
    again.renameGroup(again.groups[0].id, to: "Cloud")
    again.reset()
    again.updateGroup(again.groups[0].id)
    #expect(again.isCurrent(again.groups[0]))
    again.deleteGroup(again.groups[0].id)
    #expect(SearchSources(defaults: defaults).groups.isEmpty)
}

/// Switching the rule keeps the ticks of sources the editor doesn't list (hidden, not searchable),
/// given the whole source list: rebuilding from the listed ones alone dropped them, as pinned
/// built-ins once were dropped (#4594).
@Test @MainActor func switchingRuleKeepsTicksOfUnlistedSources() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let listed = source("listed"), unlisted = source("unlisted"), unticked = source("unticked")
    // Blacklist: only `unticked` is left out; `unlisted` is ticked by the rule, with no key of its own.
    scope.set([unticked], origin: origin, included: false)
    scope.setMode(.only, sites: [listed, unlisted, unticked], origin: origin)
    #expect(scope.includes(listed, origin: origin))
    #expect(scope.includes(unlisted, origin: origin))
    #expect(!scope.includes(unticked, origin: origin))
    // And back: the same ticks, the other rule.
    scope.setMode(.except, sites: [listed, unlisted, unticked], origin: origin)
    #expect(scope.includes(listed, origin: origin))
    #expect(scope.includes(unlisted, origin: origin))
    #expect(!scope.includes(unticked, origin: origin))
}

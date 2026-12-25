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

/// #6214: the source list puts sources that answered with results first, most results first; ties keep their order,
/// sources still waiting (`nil`) follow those with results in their own order, and sources with nothing come last.
@Test func searchSourceListIsOrderedByResultCount() {
    let counts: [(name: String, count: Int?)] = [("zero", 0), ("five", 5), ("twelve", 12)]
    #expect(SearchSources.byResultCount(counts) { $0.count }.map(\.name) == ["twelve", "five", "zero"])

    let ties: [(name: String, count: Int?)] = [("a", 3), ("b", 5), ("c", 3), ("d", 3), ("e", 5)]
    #expect(SearchSources.byResultCount(ties) { $0.count }.map(\.name) == ["b", "e", "a", "c", "d"])

    let waiting: [(name: String, count: Int?)] = [("first", nil), ("results", 4), ("second", nil), ("nothing", 0), ("third", nil)]
    #expect(SearchSources.byResultCount(waiting) { $0.count }.map(\.name)
            == ["results", "first", "second", "third", "nothing"])

    #expect(SearchSources.byResultCount([String]()) { _ in nil }.isEmpty)
    #expect(SearchSources.byResultCount(["a", "b", "c"]) { _ in 0 } == ["a", "b", "c"])
    #expect(SearchSources.byResultCount(["a", "b", "c"]) { _ in nil } == ["a", "b", "c"])
}

/// A chip chosen in an earlier search comes back only where the choice is the whole search: picked to look at one
/// source's results, it narrowed the next search to that source whatever the scope said (#6874), and by title,
/// which has no chips, a kept choice hid every other source's results there (#5065, #5075, #5107).
@Test @MainActor func aChosenSourceCarriesOverOnlyAsTheWholeSearch() throws {
    let suite = "searchChoice." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("site-a", forKey: "searchSource")
    #expect(SearchModel.carriedChoice(defaults) == nil)
    defaults.set(true, forKey: SearchModel.bySourceKey)
    #expect(SearchModel.carriedChoice(defaults) == nil)
    defaults.set(false, forKey: SearchModel.bySourceKey)
    defaults.set(true, forKey: SearchModel.restrictsKey)
    #expect(SearchModel.carriedChoice(defaults) == "site-a")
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

/// #6859: searching just the viewer's own drives is one change, not unticking every other source.
@Test @MainActor func onlyMyDrivesSearchesJustThoseSources() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let drive = source("drive"), other = source("other"), later = source("later")
    scope.set([other], origin: origin, included: false)
    scope.only([drive, drive], origin: origin)
    #expect(scope.mode == .only)
    #expect(scope.includes(drive, origin: origin))
    #expect(!scope.includes(other, origin: origin))
    #expect(!scope.includes(later, origin: origin))
    #expect(scope.savedKeys.count == 1)
    #expect(SearchSources(defaults: defaults).includes(drive, origin: origin))
    scope.reset()
    #expect(scope.includes(other, origin: origin) && scope.includes(later, origin: origin))
}

/// #7005: a saved group's sources join the ones ticked, whichever rule each was made with.
@Test @MainActor func aGroupCanBeSearchedBesideTheCurrentTicks() throws {
    let (scope, defaults, suite) = try fresh()
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = source("a"), b = source("b"), c = source("c"), later = source("later")
    func asked() -> [Bool] { [a, b, c, later].map { scope.includes($0, origin: origin) } }
    scope.only([a], origin: origin); scope.saveGroup(named: "A")
    scope.only([b], origin: origin); scope.saveGroup(named: "B")
    scope.reset(); scope.set([a, c], origin: origin, included: false); scope.saveGroup(named: "Not A or C")
    let groups = scope.groups
    scope.apply(groups[0]); scope.add(groups[1])
    #expect(asked() == [true, true, false, false])
    scope.apply(groups[2]); scope.add(groups[0])
    #expect(asked() == [true, true, false, true])
    scope.apply(groups[0]); scope.add(groups[2])
    #expect(asked() == [true, true, false, true])
    #expect(scope.groups == groups)
}

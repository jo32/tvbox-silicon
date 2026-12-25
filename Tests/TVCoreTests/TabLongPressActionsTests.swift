import Foundation
import Testing
@testable import TVCore

/// Nothing changes for anyone until they pick a shortcut (#9361).
@Test func noTabHasALongPressActionToStartWith() {
    let actions = TabLongPressActions(stored: "")
    #expect(actions == .builtIn && actions.targets.isEmpty && actions.stored.isEmpty)
    #expect(actions.action(for: "Watch Now") == nil)
}

@Test func aPickedLongPressActionIsSavedAndNoneClearsIt() {
    var actions = TabLongPressActions(stored: "")
    actions.set("Global Search", for: "Watch Now")
    actions.set("Manga", for: "Novels")
    #expect(actions.stored == #"{"Novels":"Manga","Watch Now":"Global Search"}"#)
    #expect(TabLongPressActions(stored: actions.stored) == actions)

    actions.set(nil, for: "Watch Now")
    #expect(actions.action(for: "Watch Now") == nil)
    #expect(actions.action(for: "Novels") == "Manga")
    actions.set(nil, for: "Novels")
    #expect(actions == .builtIn && actions.stored.isEmpty)
}

@Test func damagedLongPressActionsAreIgnored() {
    for bad in ["not json", "[]", String(repeating: "a", count: TabLongPressActions.maxStoredLength + 1), #"{"Watch Now":42}"#] {
        #expect(TabLongPressActions(stored: bad).targets.isEmpty, "stored: \(bad.prefix(20))")
    }
    // An invalid entry is dropped while the valid entries in the same object are still read.
    let partial = TabLongPressActions(stored: #"{"": "Manga", "Novels": "Music"}"#)
    #expect(partial.targets == ["Novels": "Music"])
}

@Test func aTabCannotOpenItselfOrABadName() {
    var actions = TabLongPressActions(stored: "")
    actions.set("Watch Now", for: "Watch Now")
    actions.set("Global Search", for: "")
    actions.set("bad.name", for: "Music")
    actions.set("Global Search", for: "bad name!")
    #expect(actions.targets.isEmpty)
}

@Test func longPressActionsSaveAndReset() throws {
    let name = "TabLongPressActionsTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: name))
    defer { suite.removePersistentDomain(forName: name) }
    var actions = TabLongPressActions(defaults: suite)
    actions.set("Music", for: "Novels")
    actions.save(to: suite)
    #expect(TabLongPressActions(defaults: suite).action(for: "Novels") == "Music")
    TabLongPressActions.reset(defaults: suite)
    #expect(suite.string(forKey: TabLongPressActions.key) == nil)
}

@Test func maxEntriesCapsSections() {
    var raw: [String: String] = [:]
    for index in 0..<(TabLongPressActions.maxEntries + 5) { raw["Section \(index)"] = "Global Search" }
    #expect(TabLongPressActions(raw).targets.count == TabLongPressActions.maxEntries)
}

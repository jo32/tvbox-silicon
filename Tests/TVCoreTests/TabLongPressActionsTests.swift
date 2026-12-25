import Foundation
import Testing
@testable import TVCore

@Test func builtInShortcutsApplyUntilCustomized() {
    let actions = TabLongPressActions(stored: "")
    #expect(actions.action(for: "Watch Now") == "Global Search")
    #expect(actions.action(for: "Discover") == "Global Search")
    #expect(actions.action(for: "Novels") == "Manga")
    #expect(actions.action(for: "Music") == nil)
    #expect(actions.stored.isEmpty)
}

@Test func anExplicitOffDisablesABuiltInShortcut() {
    let actions = TabLongPressActions(stored: #"{"Watch Now":""}"#)
    #expect(actions.action(for: "Watch Now") == nil)
    #expect(actions.action(for: "Discover") == "Global Search")
    #expect(actions.action(for: "Novels") == "Manga")
}

@Test func aCustomTargetOverridesTheBuiltInShortcut() {
    let actions = TabLongPressActions(stored: #"{"Novels":"Music"}"#)
    #expect(actions.action(for: "Novels") == "Music")
    #expect(actions.action(for: "Watch Now") == "Global Search")
}

@Test func aNewShortcutCanBeAddedToAnyTab() {
    var actions = TabLongPressActions(stored: "")
    actions.set("Global Search", for: "Music")
    #expect(actions.action(for: "Music") == "Global Search")
    #expect(actions.stored == #"{"Music":"Global Search"}"#)
}

@Test func storedOnlySavesDifferencesFromDefaults() {
    var actions = TabLongPressActions(stored: "")
    actions.set(nil, for: "Watch Now")
    actions.set("Music", for: "Novels")
    #expect(actions.stored == #"{"Novels":"Music","Watch Now":""}"#)

    let restored = TabLongPressActions(stored: actions.stored)
    #expect(restored.action(for: "Watch Now") == nil)
    #expect(restored.action(for: "Novels") == "Music")
    #expect(restored.action(for: "Discover") == "Global Search")
    #expect(restored.stored == actions.stored)

    // Picking the built-in target back removes the difference, so the stored value clears.
    actions.set("Global Search", for: "Watch Now")
    actions.set("Manga", for: "Novels")
    #expect(actions.stored.isEmpty)
}

@Test func invalidStoredValuesFallBackToDefaults() {
    for bad in ["not json", "[]", String(repeating: "a", count: TabLongPressActions.maxStoredLength + 1),
                #"{"Watch Now":42,"Discover":"Global Search"}"#] {
        let actions = TabLongPressActions(stored: bad)
        #expect(actions.action(for: "Watch Now") == "Global Search", "stored: \(bad)")
        #expect(actions.action(for: "Novels") == "Manga", "stored: \(bad)")
    }
    // An invalid entry is dropped while the valid entries in the same object are still read.
    let partial = TabLongPressActions(stored: #"{"": "Manga", "Novels": "Music"}"#)
    #expect(partial.action(for: "Watch Now") == "Global Search")
    #expect(partial.action(for: "Novels") == "Music")
}

@Test func selfTargetAndBadNamesAreRejected() {
    var actions = TabLongPressActions(stored: "")
    actions.set("Watch Now", for: "Watch Now")
    actions.set("Global Search", for: "")
    actions.set("bad.name", for: "Music")
    actions.set("Global Search", for: "bad name!")
    #expect(actions.action(for: "Watch Now") == "Global Search")
    #expect(actions.action(for: "Music") == nil)
    #expect(actions.stored.isEmpty)
}

@Test func saveAndResetUseAppWideDefaults() {
    let suite = UserDefaults(suiteName: "TabLongPressActionsTests.\(UUID().uuidString)")!
    var actions = TabLongPressActions(defaults: suite)
    actions.set("Music", for: "Novels")
    actions.set(nil, for: "Discover")
    actions.save(to: suite)

    #expect(TabLongPressActions(defaults: suite).action(for: "Novels") == "Music")
    #expect(TabLongPressActions(defaults: suite).action(for: "Discover") == nil)

    TabLongPressActions.reset(defaults: suite)
    #expect(suite.string(forKey: TabLongPressActions.key) == nil)
    #expect(TabLongPressActions(defaults: suite).action(for: "Novels") == "Manga")
    #expect(TabLongPressActions(defaults: suite).action(for: "Discover") == "Global Search")
}

@Test func maxEntriesCapsSections() {
    var raw: [String: String] = [:]
    for index in 0..<(TabLongPressActions.maxEntries + 5) { raw["Section \(index)"] = "Global Search" }
    #expect(TabLongPressActions(raw).targets.count == TabLongPressActions.maxEntries)
}

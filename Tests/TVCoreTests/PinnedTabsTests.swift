import Foundation
import Testing
@testable import TVCore

// Category chips pinned to the front of their rows (PinnedTabs).
private func tabDefaults(_ suite: String) throws -> UserDefaults {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@Test @MainActor func pinnedTabsArrangePutsPinsFirstInPinOrder() throws {
    let suite = "pinnedTabs.arrange." + UUID().uuidString
    let defaults = try tabDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let tabs = PinnedTabs(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "live", owner: "playlist|https://example/tv.m3u")
    tabs.toggle(scope: scope, id: "体育")
    tabs.toggle(scope: scope, id: "央视")
    #expect(tabs.arrange(["央视", "卫视", "体育", "少儿"], scope: scope, id: \.self) == ["体育", "央视", "卫视", "少儿"])
    #expect(tabs.arrange(["央视", "卫视", "体育", "少儿"], scope: PinnedTabs.scope(kind: "live", owner: "other"), id: \.self) == ["央视", "卫视", "体育", "少儿"])
    // Untoggling returns the row to its own order, and a fresh instance reads what was saved.
    tabs.toggle(scope: scope, id: "体育")
    tabs.toggle(scope: scope, id: "央视")
    #expect(tabs.arrange(["央视", "卫视", "体育", "少儿"], scope: scope, id: \.self) == ["央视", "卫视", "体育", "少儿"])
    #expect(tabs.isEmpty)
    tabs.toggle(scope: scope, id: "少儿")
    #expect(PinnedTabs(defaults: defaults).contains(scope: scope, id: "少儿"))
}

@Test @MainActor func pinnedTabsFirstPinnedIsTheRowSelectionWithPins() throws {
    let suite = "pinnedTabs.firstPinned." + UUID().uuidString
    let defaults = try tabDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let tabs = PinnedTabs(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "live", owner: "playlist")
    #expect(tabs.firstPinned(["央视", "卫视", "体育"], scope: scope, id: \.self) == nil)
    tabs.toggle(scope: scope, id: "体育")
    tabs.toggle(scope: scope, id: "央视")
    #expect(tabs.firstPinned(["央视", "卫视", "体育"], scope: scope, id: \.self) == "体育")
    tabs.toggle(scope: scope, id: "体育")
    #expect(tabs.firstPinned(["央视", "卫视", "体育"], scope: scope, id: \.self) == "央视")
}

@Test @MainActor func pinnedTabsAdoptReplacesTheList() throws {
    let suite = "pinnedTabs.adopt." + UUID().uuidString
    let defaults = try tabDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let tabs = PinnedTabs(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "novel", owner: "books")
    var changes = 0
    tabs.onChange = { changes += 1 }
    tabs.toggle(scope: scope, id: "a")
    #expect(changes == 1)
    tabs.adopt(tabs.savedKeys)
    tabs.adopt([])
    #expect(!tabs.contains(scope: scope, id: "a"))
    // adopt is the sync merge, not a local change: it does not echo back.
    #expect(changes == 1)
}

@Test @MainActor func pinnedTabScopesDoNotCollide() throws {
    let suite = "pinnedTabs.scopes." + UUID().uuidString
    let defaults = try tabDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let tabs = PinnedTabs(defaults: defaults)
    // Identifiers with delimiters cannot leak into another scope or id: keys are JSON pairs.
    tabs.toggle(scope: "a|b", id: "c")
    #expect(!tabs.contains(scope: "a", id: "b|c"))
    #expect(tabs.contains(scope: "a|b", id: "c"))
}

@Test @MainActor func pinnedTabsFollowTheNewSubscriptionAddress() throws {
    let suite = "pinnedTabs.address." + UUID().uuidString
    let defaults = try tabDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let old = URL(string: "https://old.example/tv.json")!
    let new = URL(string: "https://mirror.example/tv.json")!
    let site = Site(key: "a", name: "a", type: 1, api: "https://api.example/a", raw: ["key": .string("a")])
    let tabs = PinnedTabs(defaults: defaults)
    let siteScope = PinnedTabs.scope(site: site, origin: old)
    tabs.toggle(scope: siteScope, id: "电影")
    tabs.toggle(scope: PinnedTabs.scope(kind: "live", owner: "playlist"), id: "央视")
    tabs.moveOrigin(from: old, to: new)
    // The source's pins move with its subscription; a playlist's are its own and stay.
    #expect(tabs.contains(scope: PinnedTabs.scope(site: site, origin: new), id: "电影"))
    #expect(!tabs.contains(scope: siteScope, id: "电影"))
    #expect(tabs.contains(scope: PinnedTabs.scope(kind: "live", owner: "playlist"), id: "央视"))
    #expect(PinnedTabs(defaults: defaults).contains(scope: PinnedTabs.scope(site: site, origin: new), id: "电影"))
    // Moving again with nothing to move changes nothing.
    let keys = tabs.savedKeys
    tabs.moveOrigin(from: old, to: new)
    #expect(tabs.savedKeys == keys)
}

import Foundation
import Testing
@testable import TVCore

// A category row in the viewer's order, with hidden chips (TabLayout, #4157).
private func layoutDefaults(_ suite: String) throws -> UserDefaults {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

@Test @MainActor func tabLayoutMoveSavesTheRowAndArrangesIt() throws {
    let suite = "tabLayout.move." + UUID().uuidString
    let defaults = try layoutDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = TabLayout(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "site", owner: "bilibili")
    let row = ["popular", "dynamic", "following", "later"]
    #expect(!layout.hasOrder(scope: scope))
    #expect(layout.arrange(row, scope: scope, id: \.self) == row)
    layout.move(scope: scope, id: "later", by: -1, current: row, visible: row)
    #expect(layout.hasOrder(scope: scope))
    #expect(layout.arrange(row, scope: scope, id: \.self) == ["popular", "dynamic", "later", "following"])
    // A category new since follows the arranged ones; another row is untouched.
    #expect(layout.arrange(row + ["rank"], scope: scope, id: \.self) == ["popular", "dynamic", "later", "following", "rank"])
    #expect(layout.arrange(row, scope: PinnedTabs.scope(kind: "site", owner: "other"), id: \.self) == row)
    // Moving past either end does nothing, and a fresh instance reads what was saved.
    layout.move(scope: scope, id: "popular", by: -1, current: layout.arrange(row, scope: scope, id: \.self), visible: row)
    #expect(TabLayout(defaults: defaults).arrange(row, scope: scope, id: \.self) == ["popular", "dynamic", "later", "following"])
}

@Test @MainActor func tabLayoutHideKeepsTheChipsPlace() throws {
    let suite = "tabLayout.hide." + UUID().uuidString
    let defaults = try layoutDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = TabLayout(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "site", owner: "bilibili")
    let row = ["popular", "dynamic", "following", "later"]
    layout.setHidden(scope: scope, id: "dynamic", true, current: row)
    #expect(layout.isHidden(scope: scope, id: "dynamic"))
    // The order was saved with the hide, so showing it again returns it to its place.
    layout.setHidden(scope: scope, id: "dynamic", false, current: row)
    #expect(!layout.isHidden(scope: scope, id: "dynamic"))
    #expect(layout.arrange(row, scope: scope, id: \.self) == row)
    // A move swaps with the next visible chip, never with a hidden one.
    layout.setHidden(scope: scope, id: "dynamic", true, current: row)
    let visible = row.filter { !layout.isHidden(scope: scope, id: $0) }
    layout.move(scope: scope, id: "popular", by: 1, current: layout.arrange(row, scope: scope, id: \.self), visible: visible)
    #expect(layout.arrange(row, scope: scope, id: \.self) == ["following", "dynamic", "popular", "later"])
    layout.showAll(scope: scope)
    #expect(!layout.isHidden(scope: scope, id: "dynamic"))
}

@Test @MainActor func tabLayoutAdoptAndMoveOrigin() throws {
    let suite = "tabLayout.sync." + UUID().uuidString
    let defaults = try layoutDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = TabLayout(defaults: defaults)
    let old = URL(string: "https://old.example/tv.json")!
    let new = URL(string: "https://mirror.example/tv.json")!
    let site = Site(key: "a", name: "a", type: 1, api: "https://api.example/a", raw: ["key": .string("a")])
    let scope = PinnedTabs.scope(site: site, origin: old)
    var changes = 0
    layout.onChange = { changes += 1 }
    layout.setHidden(scope: scope, id: "电影", true, current: ["电影", "剧集"])
    #expect(changes == 2)
    // adopt is the sync merge, not a local change: it does not echo back.
    layout.adoptOrder(layout.savedOrderKeys)
    layout.adoptHidden([])
    #expect(!layout.isHidden(scope: scope, id: "电影"))
    #expect(changes == 2)
    layout.setHidden(scope: scope, id: "电影", true, current: ["电影", "剧集"])
    layout.moveOrigin(from: old, to: new)
    let moved = PinnedTabs.scope(site: site, origin: new)
    #expect(layout.isHidden(scope: moved, id: "电影"))
    #expect(layout.hasOrder(scope: moved))
    #expect(!layout.hasOrder(scope: scope))
}

/// #9428: the library's tiles are arranged and hidden as a row is; a tile with nothing in it yet keeps its place.
@Test @MainActor func tabLayoutArrangesTheItemsThereAmongTheWholeRow() throws {
    let suite = "tabLayout.among." + UUID().uuidString
    let defaults = try layoutDefaults(suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let layout = TabLayout(defaults: defaults)
    let scope = PinnedTabs.scope(kind: "library", owner: "tiles"), other = PinnedTabs.scope(kind: "site", owner: "bilibili")
    let all = ["all", "drives", "local", "live", "music", "rss"]
    layout.saveOrder(scope: other, ids: ["b", "a"])
    // No live channels yet: the five others are arranged around its place.
    layout.saveOrder(scope: scope, ids: ["music", "all", "drives", "local", "rss"], among: all)
    #expect(layout.arrange(all, scope: scope, id: \.self) == ["music", "all", "drives", "live", "local", "rss"])
    #expect(TabLayout(defaults: defaults).arrange(all, scope: scope, id: \.self) == ["music", "all", "drives", "live", "local", "rss"])
    // An id the row doesn't have is left out, and nothing else is lost.
    layout.saveOrder(scope: scope, ids: ["gone", "rss", "music"], among: layout.arrange(all, scope: scope, id: \.self))
    #expect(layout.arrange(all, scope: scope, id: \.self) == ["rss", "all", "drives", "live", "local", "music"])
    // Restore Defaults: this row only.
    layout.setHidden(scope: scope, id: "local", true, current: all)
    layout.setHidden(scope: other, id: "a", true, current: ["b", "a"])
    layout.reset(scope: scope)
    #expect(!layout.hasOrder(scope: scope) && !layout.isHidden(scope: scope, id: "local"))
    #expect(layout.arrange(all, scope: scope, id: \.self) == all)
    #expect(layout.arrange(["a", "b"], scope: other, id: \.self) == ["b", "a"] && layout.isHidden(scope: other, id: "a"))
}

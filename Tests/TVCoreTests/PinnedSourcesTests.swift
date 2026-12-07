import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private func source(_ key: String) -> Site {
    Site(key: key, name: key, type: 1, api: "https://api.example/" + key, raw: ["key": .string(key)])
}

@Test @MainActor func pinnedSourcesPersistAndStayQualifiedBySubscription() throws {
    let suite = "pinned." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = source("a")
    let pinned = PinnedSources(defaults: defaults)
    #expect(!pinned.contains(site, origin: origin))
    pinned.toggle(site, origin: origin)
    #expect(pinned.contains(site, origin: origin))
    #expect(PinnedSources(defaults: defaults).contains(site, origin: origin))
    #expect(!pinned.contains(site, origin: URL(string: "https://other.example/a.json")!))
    pinned.toggle(site, origin: origin)
    #expect(!pinned.contains(site, origin: origin))
}

/// `contains` reads a set kept beside the saved list, so a Sources page with thousands of sources doesn't
/// scan the list and JSON-encode a key for every card on every scroll (#4930). Synced and moved lists
/// keep it in step.
@Test @MainActor func pinnedLookupFollowsSyncAndMoves() throws {
    let suite = "pinned.lookup." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let pinned = PinnedSources(defaults: defaults)
    let sites = (0..<3000).map { source("s\($0)") }
    for site in sites.prefix(2900) { pinned.toggle(site, origin: origin) }
    #expect(pinned.savedKeys.count == 2900)
    let visible = sites.filter { !pinned.contains($0, origin: origin) }
    #expect(visible.map(\.key) == sites.suffix(100).map(\.key))
    let synced = pinned.savedKeys
    pinned.adopt([])
    #expect(!pinned.contains(sites[0], origin: origin))
    pinned.adopt(synced)
    #expect(pinned.contains(sites[0], origin: origin) && !pinned.contains(sites[2999], origin: origin))
    let moved = URL(string: "https://two.example/a.json")!
    pinned.moveOrigin(from: origin, to: moved)
    #expect(pinned.contains(sites[0], origin: moved) && !pinned.contains(sites[0], origin: origin))
    #expect(PinnedSources(defaults: defaults).contains(sites[1], origin: moved))
}

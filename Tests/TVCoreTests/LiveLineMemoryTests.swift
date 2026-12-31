import Foundation
import Testing
@testable import TVCore

private func line(_ name: String, _ group: String, _ address: String) -> Channel {
    Channel(name: name, group: group, url: URL(string: address)!)
}

@Test func liveLineRemembersExplicitChoice() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let flv = line("News", "TV", "https://a.example/live.flv")
    let hls = line("News", "TV", "https://a.example/live.m3u8")
    let lines = [flv, hls]
    let scope = LiveLineMemory.scope(sourceID: nil, group: "TV", name: "News")

    // Nothing remembered: start on the first line.
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == nil)
    LiveLineMemory.remember(1, of: lines, scope: scope, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)
}

@Test func liveLineMatchesByAddressAcrossReorderAndByIndexAcrossRenewal() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "Sports", name: "Game")
    let original = [line("Game", "Sports", "https://a.example/main.flv"), line("Game", "Sports", "https://a.example/backup.m3u8")]
    LiveLineMemory.remember(1, of: original, scope: scope, defaults: defaults)

    // Lines reordered: the remembered HLS address is found at a new position.
    let reordered = [original[1], original[0]]
    #expect(LiveLineMemory.startIndex(for: scope, lines: reordered, defaults: defaults) == 0)

    // Host renewed and order kept: no address matches, so the saved position is used.
    let renewed = [line("Game", "Sports", "https://cdn2.example/main.flv"), line("Game", "Sports", "https://cdn2.example/backup.m3u8")]
    #expect(LiveLineMemory.startIndex(for: scope, lines: renewed, defaults: defaults) == 1)
}

@Test func incognitoRemembersNoLineThatPlayedAndWritesNothing() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let switchSuite = "live.line.incognito." + UUID().uuidString
    let switchDefaults = try #require(UserDefaults(suiteName: switchSuite))
    defer { switchDefaults.removePersistentDomain(forName: switchSuite) }
    let incognito = Incognito(defaults: switchDefaults)
    incognito.isOn = true

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://a.example/live.m3u8"),
                 line("News", "TV", "https://a.example/live2.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "News")
    // The line that played is not saved: no channel name or address reaches the profile's defaults.
    LiveLineMemory.remember(1, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(defaults.data(forKey: LiveLineMemory.key) == nil)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults) == nil)

    // What was remembered before stays as it was: an automatic line is neither replaced nor moved to the front.
    incognito.isOn = false
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    let otherScope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "Sports")
    LiveLineMemory.remember(1, of: lines, scope: otherScope, source: .automatic, defaults: defaults, incognito: incognito)
    let before = defaults.data(forKey: LiveLineMemory.key)
    incognito.isOn = true
    LiveLineMemory.remember(0, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(defaults.data(forKey: LiveLineMemory.key) == before)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 2)

    // A line the viewer chooses or locks is kept on purpose, as favorites are; Incognito leaves that alone.
    LiveLineMemory.remember(1, of: lines, scope: scope, source: .manual, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)

    // Off again: the line that played is remembered as before.
    incognito.isOn = false
    LiveLineMemory.clear(scope, defaults: defaults)
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .automatic)
}

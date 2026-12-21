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

@Test func liveLineScopeSeparatesChannelsAndIgnoresSingleLine() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let news = line("News", "TV", "https://a.example/n.flv")
    let newsHLS = line("News", "TV", "https://a.example/n.m3u8")
    let sports = line("Sports", "TV", "https://a.example/s.flv")
    let sportsHLS = line("Sports", "TV", "https://a.example/s.m3u8")
    let newsScope = LiveLineMemory.scope(sourceID: nil, group: "TV", name: "News")
    let sportsScope = LiveLineMemory.scope(sourceID: nil, group: "TV", name: "Sports")

    LiveLineMemory.remember(1, of: [news, newsHLS], scope: newsScope, defaults: defaults)
    // A different channel with the same line does not inherit the choice.
    #expect(LiveLineMemory.startIndex(for: sportsScope, lines: [sports, sportsHLS], defaults: defaults) == nil)
    // A single-line channel is never remembered.
    LiveLineMemory.remember(0, of: [news], scope: newsScope, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: newsScope, lines: [news], defaults: defaults) == nil)
}

@Test func automaticMemoryIsKeptUntilTheViewerChoosesByHand() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://a.example/live.m3u8"),
                 line("News", "TV", "https://a.example/live2.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: nil, group: "TV", name: "News")
    // A line that played is remembered automatically: the next visit starts on it.
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 2)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .automatic)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.locked == false)
    // A later automatic line replaces an automatic one (the viewer did not choose either).
    LiveLineMemory.remember(1, of: lines, scope: scope, source: .automatic, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)
    // A manual choice wins, and automatic memories never overwrite it.
    LiveLineMemory.remember(0, of: lines, scope: scope, source: .manual, defaults: defaults)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 0)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)
}

@Test func lockingAPinsTheLineAndForgettingRestoresTheDefault() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://a.example/live.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: nil, group: "TV", name: "News")
    #expect(!LiveLineMemory.setLocked(true, for: scope, defaults: defaults))
    #expect(!LiveLineMemory.lock(0, of: [lines[0]], scope: scope, defaults: defaults))
    #expect(LiveLineMemory.lock(1, of: lines, scope: scope, defaults: defaults))
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.locked == true)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)
    // Automatic memory never replaces a locked line, even a different one.
    LiveLineMemory.remember(0, of: lines, scope: scope, source: .automatic, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.locked == true)
    // Unlocking keeps the remembered line.
    #expect(LiveLineMemory.setLocked(false, for: scope, defaults: defaults))
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.locked == false)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)
    // Checking an unlocked manual choice is still manual after an automatic attempt.
    // Forgetting makes the channel start from its own order again.
    LiveLineMemory.clear(scope, defaults: defaults)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == nil)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults) == nil)
    LiveLineMemory.clear(scope, defaults: defaults)
}

@Test func oldEntriesWithoutSourceOrLockReadAsManualUnlocked() throws {
    let suite = "live.line." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "Sports", name: "Game")
    let json = #"[{"scope":"\#(scope)","url":"https://cdn.example/backup.m3u8","index":1}]"#
    defaults.set(Data(json.utf8), forKey: LiveLineMemory.key)
    let remembered = try #require(LiveLineMemory.remembered(for: scope, defaults: defaults))
    #expect(remembered.source == .manual)
    #expect(remembered.locked == false)
    let lines = [line("Game", "Sports", "https://cdn.example/main.flv"), line("Game", "Sports", "https://cdn.example/backup.m3u8")]
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)
    LiveLineMemory.clearAll(defaults: defaults)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults) == nil)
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

@Test func lockingAndForgettingStayInTheProfileTheyWereMadeIn() throws {
    let first = "live.line.profile." + UUID().uuidString, second = "live.line.profile." + UUID().uuidString
    let profile = try #require(UserDefaults(suiteName: first))
    let other = try #require(UserDefaults(suiteName: second))
    defer { profile.removePersistentDomain(forName: first); other.removePersistentDomain(forName: second) }

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://a.example/live.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "News")
    LiveLineMemory.remember(0, of: lines, scope: scope, defaults: other)

    // Locked in one profile: the other profile's line is neither locked nor moved.
    #expect(LiveLineMemory.lock(1, of: lines, scope: scope, defaults: profile))
    #expect(LiveLineMemory.remembered(for: scope, defaults: profile)?.locked == true)
    #expect(LiveLineMemory.remembered(for: scope, defaults: other)?.locked == false)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: other) == 0)
    // Unlocked and forgotten there: the other profile keeps its line.
    #expect(LiveLineMemory.setLocked(false, for: scope, defaults: profile))
    #expect(!LiveLineMemory.setLocked(true, for: LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "Sports"), defaults: other))
    LiveLineMemory.clear(scope, defaults: profile)
    #expect(LiveLineMemory.remembered(for: scope, defaults: profile) == nil)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: other) == 0)
}

@Test func lockThenUnlockKeepsAnAutomaticLineAutomaticSoTheNextFallbackReplacesIt() throws {
    let suite = "live.line.lock.owner." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let incognito = Incognito(defaults: defaults)

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://b.example/live.m3u8"),
                 line("News", "TV", "https://c.example/live.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "News")
    // Line 1 played by itself, and the viewer locks it.
    LiveLineMemory.remember(1, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.lock(1, of: lines, scope: scope, source: .automatic, defaults: defaults))
    var entry = try #require(LiveLineMemory.remembered(for: scope, defaults: defaults))
    #expect(entry.locked)
    #expect(entry.source == .automatic)
    // Locked, a fallback that played line 2 doesn't move it.
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 1)

    // Unlocked: still the automatic line it was, not a manual choice.
    #expect(LiveLineMemory.setLocked(false, for: scope, defaults: defaults))
    entry = try #require(LiveLineMemory.remembered(for: scope, defaults: defaults))
    #expect(!entry.locked)
    #expect(entry.source == .automatic)
    // So the next fallback that plays line 2 is remembered in its place.
    LiveLineMemory.remember(2, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 2)
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .automatic)
}

@Test func lockThenUnlockKeepsAManualChoiceAndAFallbackLeavesIt() throws {
    let suite = "live.line.lock.manual." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let incognito = Incognito(defaults: defaults)

    let lines = [line("News", "TV", "https://a.example/live.flv"), line("News", "TV", "https://b.example/live.m3u8")]
    let scope = LiveLineMemory.scope(sourceID: "iptv", group: "TV", name: "News")
    // Chosen by hand, then locked as if it had opened by itself: the entry for that line keeps its owner.
    LiveLineMemory.remember(0, of: lines, scope: scope, source: .manual, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.lock(0, of: lines, scope: scope, source: .automatic, defaults: defaults))
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)
    #expect(LiveLineMemory.setLocked(false, for: scope, defaults: defaults))
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)?.source == .manual)
    // Unlocked, the viewer's choice still isn't replaced by a fallback.
    LiveLineMemory.remember(1, of: lines, scope: scope, source: .automatic, defaults: defaults, incognito: incognito)
    #expect(LiveLineMemory.startIndex(for: scope, lines: lines, defaults: defaults) == 0)

    // Locking another line than the one remembered takes the owner the caller gives, here a fallback's.
    #expect(LiveLineMemory.lock(1, of: lines, scope: scope, source: .automatic, defaults: defaults))
    #expect(LiveLineMemory.remembered(for: scope, defaults: defaults)
            == LiveLineMemory.Remembered(url: "https://b.example/live.m3u8", index: 1, source: .automatic, locked: true))
}

@Test func aLiveLineCountsAsPlayedOnlyOnceItReallyPlays() {
    let open = UUID()
    var check = LiveLineMemory.PlayCheck()
    // Ready alone, or playing without a frame (an FLV line that buffers on a black screen), is not enough.
    #expect(check.note(.itemReady, line: 0, attempt: open) == false)
    #expect(check.note(.playing, line: 0, attempt: open) == false)
    // It stalls before the frame shows: the frame alone doesn't count either.
    #expect(check.note(.notPlaying, line: 0, attempt: open) == false)
    #expect(check.note(.picture, line: 0, attempt: open) == false)
    // Playing again with the frame on screen: confirmed, once.
    #expect(check.note(.playing, line: 0, attempt: open) == true)
    #expect(check.note(.playing, line: 0, attempt: open) == false)
    #expect(check.note(.picture, line: 0, attempt: open) == false)

    // A fallback to line 1 in the same play waits for its own confirmation.
    #expect(check.note(.itemReady, line: 1, attempt: open) == false)
    #expect(check.note(.picture, line: 1, attempt: open) == false)
    #expect(check.note(.playing, line: 1, attempt: open) == true)

    // mpv or AetherEngine: its first frame is the confirmation; a new play starts over.
    let next = UUID()
    #expect(check.note(.engineFirstFrame, line: 1, attempt: next) == true)
    #expect(check.note(.engineFirstFrame, line: 1, attempt: next) == false)
    // A new play of the same line, still only ready, is not confirmed by the previous play's frame.
    #expect(check.note(.itemReady, line: 1, attempt: UUID() == true) == false)
}

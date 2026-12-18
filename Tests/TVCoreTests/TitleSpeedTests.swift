import Foundation
import Testing
@testable import TVCore

private func scratchDefaults() throws -> (UserDefaults, String) {
    let suite = "title-speed-tests." + UUID().uuidString
    return (try #require(UserDefaults(suiteName: suite)), suite)
}

@Test func titleSpeedIsRememberedPerTitle() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    TitleSpeed.remember(2, for: "drama", defaults: defaults, settings: defaults)
    TitleSpeed.remember(1.5, for: "film", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.speed(for: "drama", defaults: defaults) == 2)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 2)
    #expect(TitleSpeed.start(for: "film", defaults: defaults, settings: defaults) == 1.5)
    // A title never sped up starts at the default speed.
    #expect(TitleSpeed.speed(for: "other", defaults: defaults) == nil)
    #expect(TitleSpeed.start(for: "other", defaults: defaults, settings: defaults) == 1)
}

@Test func titleSpeedFallsBackToTheStartSpeedSetting() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    PlaybackSpeed.save(1.25, defaults: defaults)
    #expect(TitleSpeed.start(for: "new", defaults: defaults, settings: defaults) == 1.25)
    TitleSpeed.remember(2, for: "drama", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 2)
    // Picking the default speed again forgets the title's own, so it follows the setting from then on.
    TitleSpeed.remember(1.25, for: "drama", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.speed(for: "drama", defaults: defaults) == nil)
    PlaybackSpeed.save(1.5, defaults: defaults)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 1.5)
}

@Test func titleSpeedReplacesAndRejectsOddSpeeds() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    TitleSpeed.remember(2, for: "drama", defaults: defaults, settings: defaults)
    TitleSpeed.remember(3, for: "drama", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.speed(for: "drama", defaults: defaults) == 3)
    // Only the menus' speeds are kept.
    TitleSpeed.remember(1.4, for: "drama", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.speed(for: "drama", defaults: defaults) == 3)
}

@Test func titleSpeedKeepsTheNewestTitles() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    for index in 0...TitleSpeed.limit { TitleSpeed.remember(2, for: "title-\(index)", defaults: defaults, settings: defaults) }
    #expect(TitleSpeed.speed(for: "title-0", defaults: defaults) == nil)
    #expect(TitleSpeed.speed(for: "title-1", defaults: defaults) == 2)
    #expect(TitleSpeed.speed(for: "title-\(TitleSpeed.limit)", defaults: defaults) == 2)
    // Picking a speed again makes a title the newest.
    TitleSpeed.remember(1.5, for: "title-1", defaults: defaults, settings: defaults)
    TitleSpeed.remember(2, for: "one-more", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.speed(for: "title-1", defaults: defaults) == 1.5)
    #expect(TitleSpeed.speed(for: "title-2", defaults: defaults) == nil)
}

@Test func titleSpeedFollowsAMovedSubscription() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let old = URL(string: "https://old.example/sub.json")!, new = URL(string: "https://new.example/sub.json")!
    let elsewhere = URL(string: "https://other.example/sub.json")!
    let scope = EpisodeSkipSettings.scope(origin: old, source: "site", video: "42")
    let other = EpisodeSkipSettings.scope(origin: elsewhere, source: "site", video: "42")
    TitleSpeed.remember(2, for: scope, defaults: defaults, settings: defaults)
    TitleSpeed.remember(1.5, for: other, defaults: defaults, settings: defaults)
    TitleSpeed.moveOrigin(from: old, to: new, defaults: defaults)
    #expect(TitleSpeed.speed(for: EpisodeSkipSettings.scope(origin: new, source: "site", video: "42"), defaults: defaults) == 2)
    #expect(TitleSpeed.speed(for: scope, defaults: defaults) == nil)
    #expect(TitleSpeed.speed(for: other, defaults: defaults) == 1.5)
}

@Test func titleSpeedFineValueWaitsForFineControl() throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: PlaybackSpeed.fineControlKey)
    TitleSpeed.remember(1.3, for: "drama", defaults: defaults, settings: defaults)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 1.3)
    // Fine control off: the title starts at the setting's speed, not the unlisted 1.3×.
    defaults.set(false, forKey: PlaybackSpeed.fineControlKey)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 1)
    // The remembered speed itself survives for fine control's return.
    defaults.set(true, forKey: PlaybackSpeed.fineControlKey)
    #expect(TitleSpeed.start(for: "drama", defaults: defaults, settings: defaults) == 1.3)
}

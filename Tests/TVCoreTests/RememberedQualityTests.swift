import Foundation
import Testing
@testable import TVCore

/// The next episode plays in the quality picked for the source, matched by name (#2806).
@Test func rememberedQualityPicksTheSameNamedChoiceInTheNextEpisode() throws {
    let defaults = try #require(UserDefaults(suiteName: "RememberedQualityTests.\(UUID().uuidString)"))
    let plan = PlaybackPlan(choices: [PlaybackChoice(id: 0, name: "480P", address: "https://example.com/480.m3u8"),
                                      PlaybackChoice(id: 1, name: "1080P", address: "https://example.com/1080.m3u8")],
                            headers: [:], group: "line", requiresWebDetection: false)
    #expect(RememberedQuality.choice(in: plan, for: "site", defaults: defaults) == nil)

    RememberedQuality.remember("1080P", for: "site", defaults: defaults)
    #expect(RememberedQuality.choice(in: plan, for: "site", defaults: defaults)?.id == 1)
    // Another source's memory is its own.
    #expect(RememberedQuality.choice(in: plan, for: "other", defaults: defaults) == nil)

    // A quality the episode doesn't offer, or an episode with only one, falls back to the source's default.
    RememberedQuality.remember("4K", for: "site", defaults: defaults)
    #expect(RememberedQuality.choice(in: plan, for: "site", defaults: defaults) == nil)
    RememberedQuality.remember("480P", for: "site", defaults: defaults)
    let single = PlaybackPlan(choices: [plan.choices[0]], headers: [:], group: "line", requiresWebDetection: false)
    #expect(RememberedQuality.choice(in: single, for: "site", defaults: defaults) == nil)
}

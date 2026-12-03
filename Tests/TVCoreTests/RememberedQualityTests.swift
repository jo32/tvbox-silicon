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

private func drivePlan(_ names: [String]) -> PlaybackPlan {
    PlaybackPlan(choices: names.enumerated().map { PlaybackChoice(id: $0.offset, name: $0.element, address: "https://example.com/\($0.offset).mp4") },
                 headers: [:], group: "drive", requiresWebDetection: false)
}

/// A source with no pick of its own no longer asks unless the viewer wants it to (#2609, #1708): the default plays.
@Test func automaticQualityFollowsTheDefaultForANewSource() throws {
    let defaults = try #require(UserDefaults(suiteName: "RememberedQualityTests.\(UUID().uuidString)"))
    let plan = drivePlan(["原画", "代理", "普画"])

    // Out of the box: Last Picked, and with nothing picked yet, the source's first.
    #expect(QualityDefault.current(defaults: defaults) == .lastPicked)
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", defaults: defaults)?.name == "原画")
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", mode: .first, defaults: defaults)?.name == "原画")
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", mode: .ask, defaults: defaults) == nil)

    // A pick on one source is the next source's too, matched by name, loosely.
    RememberedQuality.remember("代理", for: "one", defaults: defaults)
    #expect(RememberedQuality.lastPicked(defaults: defaults) == "代理")
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", defaults: defaults)?.name == "代理")
    #expect(RememberedQuality.automaticChoice(in: drivePlan(["原画", " 代理 "]), for: "new", defaults: defaults)?.id == 1)
    // Another source that hasn't that quality plays its first.
    #expect(RememberedQuality.automaticChoice(in: drivePlan(["1080P", "720P"]), for: "new", defaults: defaults)?.name == "1080P")
    // Source's First ignores the last pick; Ask asks.
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", mode: .first, defaults: defaults)?.name == "原画")
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", mode: .ask, defaults: defaults) == nil)

    // The setting is read from the defaults, and an unknown value is the standard one.
    defaults.set(QualityDefault.ask.rawValue, forKey: QualityDefault.key)
    #expect(RememberedQuality.automaticChoice(in: plan, for: "new", defaults: defaults) == nil)
    defaults.set("bogus", forKey: QualityDefault.key)
    #expect(QualityDefault.current(defaults: defaults) == .lastPicked)
}

/// The source's own pick wins over the default, whatever it is; one quality always plays.
@Test func automaticQualityPrefersTheSourcesOwnPick() throws {
    let defaults = try #require(UserDefaults(suiteName: "RememberedQualityTests.\(UUID().uuidString)"))
    let plan = drivePlan(["原画", "代理", "普画"])
    RememberedQuality.remember("普画", for: "site", defaults: defaults)
    RememberedQuality.remember("代理", for: "other", defaults: defaults)
    for mode in QualityDefault.allCases {
        #expect(RememberedQuality.automaticChoice(in: plan, for: "site", mode: mode, defaults: defaults)?.name == "普画")
    }
    let single = drivePlan(["第1集"])
    for mode in QualityDefault.allCases {
        #expect(RememberedQuality.automaticChoice(in: single, for: "fresh", mode: mode, defaults: defaults)?.id == 0)
    }
    #expect(RememberedQuality.automaticChoice(in: drivePlan([]), for: "fresh", defaults: defaults) == nil)
}

/// Choose Quality shows in an episode's menu only for a source seen offering several.
@Test func rememberedQualityNotesSourcesThatOfferSeveral() throws {
    let defaults = try #require(UserDefaults(suiteName: "RememberedQualityTests.\(UUID().uuidString)"))
    #expect(!RememberedQuality.offersSeveral("site", defaults: defaults))
    RememberedQuality.noteChoices(in: drivePlan(["第1集"]), for: "site", defaults: defaults)
    #expect(!RememberedQuality.offersSeveral("site", defaults: defaults))
    RememberedQuality.noteChoices(in: drivePlan(["原画", "代理"]), for: "site", defaults: defaults)
    #expect(RememberedQuality.offersSeveral("site", defaults: defaults))
    #expect(!RememberedQuality.offersSeveral("other", defaults: defaults))
}

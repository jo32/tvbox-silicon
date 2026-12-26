import Foundation
import Testing
@testable import TVCore

@Test func resetRemovesOnlyTheSettingsItIsGiven() throws {
    let name = "settings-reset-\(UUID().uuidString)"
    // Its own suite; `object(forKey:)` also sees the global domain, so the keys are ones nothing else has.
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    for key in ["reset.theme", "reset.speed", "reset.words", "reset.favorites"] { defaults.set("set", forKey: key) }
    let keys = ["reset.theme", "reset.speed", "reset.words", "reset.untouched"]
    #expect(SettingsReset.reset(defaults, keys: keys, keeping: ["reset.words"]) == 2)
    #expect(defaults.object(forKey: "reset.theme") == nil && defaults.object(forKey: "reset.speed") == nil)
    // Kept: what was asked to stay, and everything not listed.
    #expect(defaults.string(forKey: "reset.words") == "set" && defaults.string(forKey: "reset.favorites") == "set")
    #expect(SettingsReset.reset(defaults, keys: keys, keeping: ["reset.words"]) == 0)
}

import Foundation
import Testing
@testable import TVCore

@Test func homeHeroPosterDefaultsToVisibleAndCanBeHidden() throws {
    let name = "home-hero-poster-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    #expect(HomeHeroPosterPreference.current(defaults))
    defaults.set(false, forKey: HomeHeroPosterPreference.key)
    #expect(!HomeHeroPosterPreference.current(defaults))
}

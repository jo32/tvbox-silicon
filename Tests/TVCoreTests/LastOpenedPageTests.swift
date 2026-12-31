import Foundation
import Testing
@testable import TVCore

struct LastOpenedPageTests {
    private func defaults() -> UserDefaults {
        let name = "LastOpenedPageTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// Choosing a fixed launch page and then switching back must restore the page noted before the switch (#10999 B-15).
    @Test func switchingBackToLastOpenedKeepsTheEarlierPage() {
        let defaults = defaults()
        let valid: (String) -> Bool = { ["Favorites", "Live", "Discover"].contains($0) }
        defaults.set(LastOpenedPage.value, forKey: "launchSection")
        LastOpenedPage.remember("Favorites", in: defaults)
        #expect(LastOpenedPage.page(in: defaults) == "Favorites")
        #expect(LastOpenedPage.remembered(defaults, valid: valid) == "Favorites")

        // A fixed launch page ends "last opened" without erasing what was remembered.
        defaults.set("Live", forKey: "launchSection")
        #expect(LastOpenedPage.isChosen(defaults) == false)
        #expect(LastOpenedPage.page(in: defaults) == nil)
        #expect(LastOpenedPage.remembered(defaults, valid: valid) == "Favorites")

        // Turning "last opened" back on picks up Favorites, not the page open now.
        defaults.set(LastOpenedPage.value, forKey: "launchSection")
        let restored = LastOpenedPage.remembered(defaults, valid: valid)
        #expect(restored == "Favorites")
        LastOpenedPage.remember(restored ?? "Live", in: defaults)
        #expect(LastOpenedPage.page(in: defaults) == "Favorites")
    }

    @Test func anUnknownRememberedPageIsIgnored() {
        let defaults = defaults()
        defaults.set(LastOpenedPage.value, forKey: "launchSection")
        LastOpenedPage.remember("RemovedSection", in: defaults)
        #expect(LastOpenedPage.remembered(defaults, valid: { ["Favorites", "Live"].contains($0) }) == nil)
    }
}

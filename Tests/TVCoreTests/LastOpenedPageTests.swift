import Foundation
import Testing
@testable import TVCore

@Test func lastOpenedPageIsKeptOnlyWhileChosen() throws {
    let name = "last-opened-page-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }

    defaults.set("live", forKey: "launchSection")
    LastOpenedPage.remember("music", in: defaults)
    #expect(!LastOpenedPage.isChosen(defaults))
    #expect(defaults.string(forKey: LastOpenedPage.key) == nil)

    defaults.set(LastOpenedPage.value, forKey: "launchSection")
    #expect(LastOpenedPage.isChosen(defaults))
    #expect(LastOpenedPage.page(in: defaults) == nil)
    LastOpenedPage.remember("music", in: defaults)
    LastOpenedPage.remember("discover", in: defaults)
    #expect(LastOpenedPage.page(in: defaults) == "discover")

    defaults.set("home", forKey: "launchSection")
    #expect(LastOpenedPage.page(in: defaults) == nil)
}

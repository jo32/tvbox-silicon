import Foundation
import Testing
@testable import TVCore

@Test func watchNowHeroTitleDefaultsToLogo() throws {
    let suite = "WatchNowHeroTitleTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(WatchNowHeroTitle.current(defaults) == .logo)
    defaults.set("text", forKey: WatchNowHeroTitle.key)
    #expect(WatchNowHeroTitle.current(defaults) == .text)
    defaults.set("unknown", forKey: WatchNowHeroTitle.key)
    #expect(WatchNowHeroTitle.current(defaults) == .logo)
}

@Test func watchNowHeroTitleUsesTextOnDemandOrWhenNoLogoExists() throws {
    let logo = try #require(URL(string: "https://example.com/title.png"))
    #expect(WatchNowHeroTitle.logo.preferredLogo(logo) == logo)
    #expect(WatchNowHeroTitle.logo.preferredLogo(nil) == nil)
    #expect(WatchNowHeroTitle.text.preferredLogo(logo) == nil)
    #expect(WatchNowHeroTitle.text.preferredLogo(nil) == nil)
}

@Test func watchNowHeroTitleChoicesAreTranslated() {
    for language in L10n.supportedLanguages {
        let titles = WatchNowHeroTitle.allCases.map { $0.title(language: language) }
        #expect(Set(titles).count == 2)
        if language != "en" {
            #expect(L10n.text("Watch Now Hero Title", language: language) != "Watch Now Hero Title")
            #expect(WatchNowHeroTitle.logo.title(language: language) != "Title Logo")
            #expect(WatchNowHeroTitle.text.title(language: language) != "Plain Title")
        }
    }
}

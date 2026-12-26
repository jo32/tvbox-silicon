import Foundation
import Testing
@testable import TVCore

@Test func posterTitlesStayCompactUntilEnabled() throws {
    let suite = "PosterTitlePreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(PosterTitlePreference.current(defaults) == false)
    #expect(PosterTitlePreference.lineLimit(fullTitles: PosterTitlePreference.current(defaults)) == 2)
    defaults.set(true, forKey: PosterTitlePreference.key)
    #expect(PosterTitlePreference.current(defaults))
    #expect(PosterTitlePreference.lineLimit(fullTitles: PosterTitlePreference.current(defaults)) == nil)
    defaults.set(false, forKey: PosterTitlePreference.key)
    #expect(PosterTitlePreference.lineLimit(fullTitles: PosterTitlePreference.current(defaults)) == 2)
}

@Test func posterTitleSettingIsLocalized() {
    for language in L10n.supportedLanguages where language != "en" {
        let title = "Show Full Poster Titles"
        let note = "Show the whole title under posters in source and search grids. Rows can grow taller."
        #expect(L10n.text(title, language: language) != title)
        #expect(L10n.text(note, language: language) != note)
    }
}

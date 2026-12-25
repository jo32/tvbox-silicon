import Foundation
import Testing
@testable import TVCore

/// #4948: Cover Shape is Automatic until chosen, and reads back what was saved; an unknown value stays Automatic.
@Test func coverShapePreferenceDefaultsToAutomatic() throws {
    let suite = "CoverShapePreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(CoverShapePreference.current(defaults) == .automatic)
    defaults.set("landscape", forKey: CoverShapePreference.key)
    #expect(CoverShapePreference.current(defaults) == .landscape)
    defaults.set("square", forKey: CoverShapePreference.key)
    #expect(CoverShapePreference.current(defaults) == .automatic)
    #expect(CoverShapePreference(stored: nil) == .automatic)
    #expect(CoverShapePreference.allCases.map(\.rawValue) == ["automatic", "landscape", "portrait"])
}

/// #4948: Automatic lays lists out as before (#3622): the shape the source or its covers gave, else posters.
@Test func automaticCoverShapeKeepsWhatTheListSays() {
    #expect(CoverShapePreference.automatic.shape(nil) == CoverShape.poster)
    #expect(CoverShapePreference.automatic.shape(1.78) == 1.78)
    #expect(CoverShapePreference.automatic.shape(1) == 1)
    #expect(CoverShapePreference.automatic.shape(CoverShape.poster) == CoverShape.poster)
}

/// #4948: Landscape makes every list wide: 16:9 for posters, squares or nothing said yet; a wide shape the source
/// gave is kept, so a 4:3 list stays 4:3.
@Test func landscapeCoverShapeMakesListsWide() {
    let landscape = CoverShapePreference.landscape
    #expect(landscape.shape(nil) == 16.0 / 9.0)
    #expect(landscape.shape(CoverShape.poster) == CoverShapePreference.landscapeShape)
    #expect(landscape.shape(1) == CoverShapePreference.landscapeShape)
    #expect(landscape.shape(4.0 / 3) == 4.0 / 3)
    #expect(landscape.shape(2) == 2)
    // Every shape it gives lays out wide columns (`Layout.coverColumns` takes more than 1 as wide).
    for found in [nil, 0.5, CoverShape.poster, 1, 1.2, 1.78, 2] as [Double?] { #expect(landscape.shape(found) > 1) }
}

/// #4948: the row's choices are named in every language the app has.
@Test func coverShapeChoicesAreTranslated() {
    for language in L10n.supportedLanguages {
        let titles = CoverShapePreference.allCases.map { $0.title(language: language) }
        #expect(Set(titles).count == titles.count)
        if language != "en" {
            #expect(L10n.text("Cover Shape", language: language) != "Cover Shape")
            #expect(CoverShapePreference.landscape.title(language: language) != "Landscape Covers")
        }
    }
}

/// #4649: Portrait makes every list posters: the poster shape for wide stills, squares or nothing said yet; a
/// narrower shape the source gave is kept.
@Test func portraitCoverShapeMakesListsPosters() {
    let portrait = CoverShapePreference.portrait
    #expect(portrait.shape(nil) == CoverShape.poster)
    #expect(portrait.shape(16.0 / 9) == CoverShape.poster)
    #expect(portrait.shape(1) == CoverShape.poster)
    #expect(portrait.shape(0.5) == 0.5)
    for found in [nil, 0.5, CoverShape.poster, 1, 1.78] as [Double?] { #expect(portrait.shape(found) < 1) }
}

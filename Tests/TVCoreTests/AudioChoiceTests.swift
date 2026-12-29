import Foundation
import Testing
@testable import TVCore

struct AudioChoiceTests {
    @Test func thePickedTrackIsFoundAgainInTheNextEpisode() {
        let italian = AudioChoice(scope: "show", name: "Italiano", language: "it")
        // The same name and language, wherever it stands in the list.
        #expect(italian.index(among: [("English", "en"), ("Français", "fr"), ("Italiano", "it")]) == 2)
        // Named differently in this episode: the first track in its language.
        #expect(italian.index(among: [("English", "en"), ("Italian", "it")]) == 1)
        // None like it: nothing is picked.
        #expect(italian.index(among: [("English", "en")]) == nil)
        #expect(italian.index(among: []) == nil)
        // A track without a language is only found by its name.
        let untagged = AudioChoice(scope: "show", name: "Track 3", language: nil)
        #expect(untagged.index(among: [("Track 2", nil), ("Track 3", nil)]) == 1)
        #expect(untagged.index(among: [("Track 2", nil), ("English", "en")]) == nil)
    }

    @Test func anotherTitleGetsATrackInTheSameLanguage() {
        let italian = AudioChoice(scope: "show", name: "Italiano", language: "it")
        #expect(italian.index(among: [("English", "en"), ("Italian", "it")], in: "other") == 1)
        #expect(italian.index(among: [("English", "en")], in: "other") == nil)
        // A track without a language is picked again only in its own title.
        let untagged = AudioChoice(scope: "show", name: "Track 3", language: nil)
        #expect(untagged.index(among: [("Track 3", nil)], in: "show") == 0)
        #expect(untagged.index(among: [("Track 3", nil)], in: "other") == nil)
        #expect(untagged.index(among: [("Track 3", nil)], in: nil) == nil)
    }

}

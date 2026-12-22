import Foundation
import Testing
@testable import TVCore

struct SubtitleChoiceTests {
    @Test func thePickedTrackIsFoundAgainInTheNextEpisode() {
        let chinese = SubtitleChoice(scope: "show", name: "简体中文", language: "zh")
        // The same name and language, wherever it stands in the list.
        #expect(chinese.index(among: [("English", "en"), ("繁體中文", "zh"), ("简体中文", "zh")]) == 2)
        // Named differently in this episode: the first track in its language.
        #expect(chinese.index(among: [("English", "en"), ("Chinese", "zh")]) == 1)
        // None like it: nothing is picked.
        #expect(chinese.index(among: [("English", "en")]) == nil)
        #expect(chinese.index(among: []) == nil)
        // A track without a language is only found by its name.
        let untagged = SubtitleChoice(scope: "show", name: "Track 3", language: nil)
        #expect(untagged.index(among: [("Track 2", nil), ("Track 3", nil)]) == 1)
        #expect(untagged.index(among: [("Track 2", nil), ("English", "en")]) == nil)
    }

    @Test func anotherTitleGetsATrackInTheSameLanguage() {
        let chinese = SubtitleChoice(scope: "show", name: "简体中文", language: "zh")
        #expect(chinese.index(among: [("English", "en"), ("Chinese", "zh")], in: "other") == 1)
        #expect(chinese.index(among: [("English", "en")], in: "other") == nil)
        // A track without a language is picked again only in its own title.
        let untagged = SubtitleChoice(scope: "show", name: "Track 3", language: nil)
        #expect(untagged.index(among: [("Track 3", nil)], in: "show") == 0)
        #expect(untagged.index(among: [("Track 3", nil)], in: "other") == nil)
        #expect(untagged.index(among: [("Track 3", nil)], in: nil) == nil)
    }

    @Test func perSeriesChoicesSurviveReorderingMissingTracksAndOff() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Track = TrackLabel.Option
        let pgs = Track(displayName: "中文", language: "zh", title: "Bilingual", format: "PGS")
        let ass = Track(displayName: "中文", language: "zh", title: "Bilingual", format: "ASS")
        let srt = Track(displayName: "中文", language: "zh", title: "简体", format: "SRT")
        let old = SubtitleChoice(scope: "old", name: "中文", language: "zh")
        defaults.set(Data(#"{"scope":"old","name":"中文","language":"zh"}"#.utf8), forKey: SubtitleChoice.key)
        SubtitleChoice.remember(ass, for: "A", in: defaults)
        SubtitleChoice.remember(srt, for: "B", in: defaults)
        #expect(SubtitleChoice.preference(for: "old", in: defaults) == .track(old))
        guard case let .track(a) = SubtitleChoice.preference(for: "A", in: defaults) else {
            Issue.record("Expected A's choice"); return
        }
        #expect(a.match([srt, ass, pgs], in: "A") == 1)
        #expect(a.match([pgs], in: "A") == 0)
        #expect(a.match([pgs, srt, ass], in: "A") == 2)
        var commentary = ass
        commentary.rendition = "Bilingual (2)"
        SubtitleChoice.remember(commentary, for: "duplicates", in: defaults)
        guard case let .track(duplicate) = SubtitleChoice.preference(for: "duplicates", in: defaults) else {
            Issue.record("Expected saved rendition"); return
        }
        #expect(duplicate.match([ass, commentary], in: "duplicates") == 1)
        SubtitleChoice.remember(nil, for: "B", in: defaults)
        #expect(SubtitleChoice.preference(for: "B", in: defaults) == .off)
        #expect(SubtitleChoice.preference(for: "A", in: defaults) == .track(a))
        guard case let .track(global) = SubtitleChoice.preference(for: "new", in: defaults) else {
            Issue.record("Expected language fallback"); return
        }
        #expect(global.match([pgs, ass, srt], in: "new") == 0)
    }

    @Test func theSecondaryChoiceIsKeptApartFromTheMainOne() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Track = TrackLabel.Option
        let main = Track(displayName: "中文", language: "zh", title: "简体")
        let secondary = Track(displayName: "English", language: "en", title: "English SDH")
        SubtitleChoice.remember(main, for: "show", in: defaults)
        SubtitleChoice.remember(secondary, for: "show", source: "site", key: SubtitleChoice.secondaryKey, in: defaults)
        guard case let .track(keptMain) = SubtitleChoice.preference(for: "show", in: defaults),
              case let .track(keptSecondary) = SubtitleChoice.preference(for: "show",
                                                                           key: SubtitleChoice.secondaryKey,
                                                                           in: defaults) else {
            Issue.record("Expected both choices kept"); return
        }
        #expect(keptMain.name == "简体")
        #expect(keptSecondary.name == "English SDH")
        // Turning the secondary off leaves the main choice, and forgets the secondary's source and last
        // records, so the next title does not turn it back on (#7296).
        SubtitleChoice.remember(nil, for: "show", source: "site", key: SubtitleChoice.secondaryKey, in: defaults)
        #expect(SubtitleChoice.preference(for: "show", key: SubtitleChoice.secondaryKey, in: defaults) == .off)
        #expect(SubtitleChoice.preference(for: "show", in: defaults) == .track(keptMain))
        #expect(SubtitleChoice.preference(for: "new", source: "site",
                                          key: SubtitleChoice.secondaryKey, in: defaults) == nil)
        #expect(SubtitleChoice.preference(for: "new", key: SubtitleChoice.secondaryKey, in: defaults) == nil)
    }

    @Test func theChoiceIsKeptAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: "SubtitleChoiceTests"))
        defaults.removePersistentDomain(forName: "SubtitleChoiceTests")
        #expect(SubtitleChoice.saved(in: defaults) == nil)
        let chinese = SubtitleChoice(scope: "show", name: "简体中文", language: "zh")
        SubtitleChoice.save(chinese, in: defaults)
        #expect(SubtitleChoice.saved(in: defaults) == chinese)
        // Off forgets it.
        SubtitleChoice.save(nil, in: defaults)
        #expect(SubtitleChoice.saved(in: defaults) == nil)
        defaults.removePersistentDomain(forName: "SubtitleChoiceTests")
    }
}

/// #8705: a streaming service's files tag both scripts `chi`, Traditional first, and only the title says which.
@Test func theNextShowTakesThePickedChineseScript() {
    func tracks(_ named: (String, String?)...) -> [TrackLabel.Option] {
        named.map { TrackLabel.Option(displayName: "Chinese", language: $0.0, title: $0.1) }
    }
    let simplified = SubtitleChoice(scope: "a", name: "Simplified", language: "chi")
    #expect(simplified.match(tracks(("chi", "Traditional"), ("chi", "Simplified")), in: "b") == 1)
    #expect(simplified.match(tracks(("chi", "繁體中文"), ("chi", "简体中文")), in: "b") == 1)
    #expect(simplified.match(tracks(("zh-Hant", nil), ("zh-Hans", nil)), in: "b") == 1)
    // The same show's next episode, with its tracks named another way.
    #expect(simplified.match(tracks(("chi", "繁"), ("chi", "简")), in: "a") == 1)
    // A track that doesn't say is likelier than the other script, and that one is better than none.
    #expect(simplified.match(tracks(("chi", "Traditional"), ("chi", nil)), in: "b") == 1)
    #expect(simplified.match(tracks(("chi", "Traditional")), in: "b") == 0)
    let traditional = SubtitleChoice(scope: "a", name: "繁体中文", language: "zh")
    #expect(traditional.match(tracks(("chi", "CHS"), ("chi", "CHT")), in: "b") == 1)
    // Without a script in the pick, the first stays, as before.
    #expect(SubtitleChoice(scope: "a", name: "Chinese", language: "chi").match(tracks(("chi", "Traditional"), ("chi", "Simplified")), in: "b") == 0)
    #expect(SubtitlePriority.classify(.init(tracks(("chi", "Traditional"))[0])) == .traditionalChinese)
}

@Test func subtitlePriorityKeepsOnlyTheTitlesOwnPick() throws {
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let track = TrackLabel.Option(displayName: "English", language: "en", title: nil)
    SubtitleChoice.remember(track, for: "A", source: "s", in: defaults)
    #expect(SubtitleChoice.preference(for: "B", source: "s", in: defaults) != nil)
    defaults.set(try JSONEncoder().encode(SubtitlePriorityList.standard()), forKey: SubtitlePriorityList.key)
    #expect(SubtitleChoice.preference(for: "B", source: "s", in: defaults) == nil)
    #expect(SubtitleChoice.preference(for: "A", source: "s", in: defaults) != nil)
    SubtitleChoice.remember(nil, for: "A", source: "s", in: defaults)
    #expect(SubtitleChoice.preference(for: "A", source: "s", in: defaults) == .off)
}

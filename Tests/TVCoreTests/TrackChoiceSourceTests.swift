import Foundation
import Testing
@testable import TVCore

/// Subtitle and audio picks remembered per source, with their kind (#6818).
struct TrackChoiceSourceTests {
    typealias Track = TrackLabel.Option

    private func defaults() throws -> (UserDefaults, String) {
        let suite = UUID().uuidString
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test func aNewTitleFromTheSameSourceTakesThatSourcesLanguage() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let japanese = Track(displayName: "Japanese", language: "ja", title: nil)
        let english = Track(displayName: "English", language: "en", title: nil)
        SubtitleChoice.remember(japanese, for: "anime-1", source: "anime-site", in: defaults)
        SubtitleChoice.remember(english, for: "film-1", source: "film-site", in: defaults)
        // Another title on the anime source: Japanese, though English was picked last anywhere.
        guard case .track(let choice)? = SubtitleChoice.preference(for: "anime-2", source: "anime-site", in: defaults) else {
            Issue.record("expected the source's pick"); return
        }
        #expect(choice.language == "ja")
        #expect(choice.match([english, japanese], in: "anime-2") == 1)
        // A source never picked on: the last pick anywhere.
        guard case .track(let last)? = SubtitleChoice.preference(for: "other", source: "new-site", in: defaults) else {
            Issue.record("expected the last pick"); return
        }
        #expect(last.language == "en")
        // The title's own pick still comes first.
        SubtitleChoice.remember(english, for: "anime-3", source: "anime-site", in: defaults)
        SubtitleChoice.remember(japanese, for: "anime-1", source: "anime-site", in: defaults)
        guard case .track(let own)? = SubtitleChoice.preference(for: "anime-3", source: "anime-site", in: defaults) else {
            Issue.record("expected the title's pick"); return
        }
        #expect(own.language == "en")
    }

    @Test func offStaysWithItsTitle() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let chinese = Track(displayName: "Chinese", language: "zh-Hans", title: nil)
        SubtitleChoice.remember(chinese, for: "a", source: "s", in: defaults)
        SubtitleChoice.remember(nil, for: "b", source: "s", in: defaults)
        #expect(SubtitleChoice.preference(for: "b", source: "s", in: defaults) == .off)
        guard case .track(let next)? = SubtitleChoice.preference(for: "c", source: "s", in: defaults) else {
            Issue.record("expected the source's language"); return
        }
        #expect(next.language == "zh-Hans")
    }

    @Test func thePlainTrackIsPickedOverAForcedOrSDHOne() {
        let forced = Track(displayName: "English", language: "en", title: "English (Forced)")
        let sdh = Track(displayName: "English", language: "en", title: "English SDH")
        let plain = Track(displayName: "English", language: "en", title: "English")
        #expect(forced.kind == .forced && sdh.kind == .sdh && plain.kind.isEmpty)
        let choice = SubtitleChoice(scope: "old", name: "English", language: "en")
        #expect(choice.match([forced, sdh, plain], in: "new") == 2)
        // An SDH pick finds an SDH track, under whatever title.
        let wantsSDH = SubtitleChoice(scope: "old", name: "English SDH", language: "en", kind: .sdh)
        let marked = Track(displayName: "English", language: "en", title: "Subtitles", kind: .sdh)
        #expect(wantsSDH.match([plain, marked], in: "new") == 1)
        // None of that kind: the plain one; none plain either: the first.
        #expect(wantsSDH.match([forced, plain], in: "new") == 1)
        #expect(choice.match([forced, sdh], in: "new") == 0)
    }

    @Test func theDubIsPickedOverTheCommentary() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let commentary = Track(displayName: "English", language: "en", title: "Director's Commentary", format: "AAC 2.0")
        let dub = Track(displayName: "English", language: "en", title: "English", format: "E-AC-3 5.1")
        let japanese = Track(displayName: "Japanese", language: "ja", title: nil)
        #expect(commentary.kind == .commentary)
        AudioChoice.remember(dub, for: "show-1", source: "site", in: defaults)
        let next = try #require(AudioChoice.preference(for: "show-2", source: "site", in: defaults))
        #expect(next.match([japanese, commentary, dub], in: "show-2") == 2)
        // Ungrouped tracks too.
        let choices = [UngroupedAudio.Choice(id: 1, name: "Commentary", language: "en"),
                       UngroupedAudio.Choice(id: 2, name: "English", language: "en")]
        #expect(next.match(choices, in: "show-2") == 2)
        // Another source falls back to the last pick anywhere.
        #expect(AudioChoice.preference(for: "x", source: "elsewhere", in: defaults)?.language == "en")
    }

    @Test func languagesMatchAcrossEnginesTags() {
        // mpv's "chi" becomes "zh"; AVPlayer may say "zh-Hans": the same language where one leaves the script out.
        #expect(TrackLanguage.candidates("zh-Hans", among: ["en", "zh"]) == [1])
        #expect(TrackLanguage.candidates("zh", among: ["zh-Hant", "en"]) == [0])
        // Simplified and Traditional stay apart; an exact tag wins.
        #expect(TrackLanguage.candidates("zh-Hans", among: ["zh-Hant"]) == [])
        #expect(TrackLanguage.candidates("zh-Hans", among: ["zh", "zh-Hans"]) == [1])
        #expect(TrackLanguage.related("zh-TW", "zh-Hant"))
        #expect(TrackLanguage.related("en-US", "en"))
        #expect(!TrackLanguage.related("en", "ja"))
        // Three-letter tags (an MP4's "chi", a remuxed MKV's "zh") are the same languages as their two-letter ones.
        #expect(TrackLanguage.candidates("chi", among: ["en", "zh"]) == [1])
        #expect(TrackLanguage.candidates("zh", among: ["eng", "chi"]) == [1])
        #expect(TrackLanguage.related("ger", "de"))
        #expect(TrackLanguage.related("jpn", "ja"))
        #expect(TrackLanguage.related("zho-Hant", "zh-TW"))
        #expect(!TrackLanguage.related("chi-Hans", "zh-Hant"))
        #expect(!TrackLanguage.related("fre", "de"))
    }

    @Test func aFilesLanguageBecomesTheSourcesWithoutTouchingTheTitle() throws {
        let (defaults, suite) = try defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        SubtitleChoice.remember(nil, for: "show", source: "drive", in: defaults)
        SubtitleChoice.rememberLanguage(of: Track(displayName: "show.cht.srt", language: "zh-Hant", title: "show.cht.srt"),
                                        source: "drive", in: defaults)
        #expect(SubtitleChoice.preference(for: "show", source: "drive", in: defaults) == .off)
        #expect(SubtitleChoice.language(for: "another", source: "drive", in: defaults)?.language == "zh-Hant")
        #expect(SubtitleChoice.language(for: "another", source: "other", in: defaults)?.language == "zh-Hant")
    }

    @Test func mpvMarksForcedAndHearingImpairedTracks() {
        let tracks = MPVTrack.list(#"[{"id":1,"type":"sub","lang":"eng","forced":true},{"id":2,"type":"sub","lang":"eng","hearing-impaired":true},{"id":3,"type":"sub","lang":"eng"}]"#)
        #expect(tracks.map(\.label.kind) == [.forced, .sdh, []])
        let choice = SubtitleChoice(scope: "a", name: "English", language: "en")
        #expect(choice.match(tracks.map(\.label), in: "b") == 2)
    }
}

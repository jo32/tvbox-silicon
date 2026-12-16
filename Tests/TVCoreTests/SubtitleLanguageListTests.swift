import Foundation
import Testing
@testable import TVCore

/// Settings › Subtitle Languages and how online results follow it (#6262).
struct SubtitleLanguageListTests {
    @Test func theStandardListFollowsTheAppLanguage() {
        let hant = SubtitleLanguageList.standard(appLanguage: "zh-Hant", preferred: ["zh-Hant-TW"])
        #expect(hant.wanted == ["zh-Hant", "zh-Hans", "en"])
        let hans = SubtitleLanguageList.standard(appLanguage: "zh-Hans", preferred: ["zh-Hans-CN", "en-US"])
        #expect(hans.wanted == ["zh-Hans", "zh-Hant", "en"])
        let japanese = SubtitleLanguageList.standard(appLanguage: "ja", preferred: ["ja-JP"])
        #expect(japanese.wanted == ["ja", "en"])
        // The device's other languages stay wanted, as the search's languages were before the list.
        let english = SubtitleLanguageList.standard(appLanguage: "en", preferred: ["en-GB", "fr-FR"])
        #expect(english.wanted == ["en", "fr"])
        // Every offered language is in the list, the rest unticked.
        #expect(Set(hant.languages.map(\.code)).isSuperset(of: SubtitleLanguageList.offered))
        #expect(hant.languages.first { $0.code == "ja" }?.shown == false)
    }

    @Test func savedListsKeepTheViewersOrderAndGainNewLanguages() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!SubtitleLanguageList.isSaved(defaults))
        let mine = SubtitleLanguageList(languages: [.init(code: "ja", shown: true), .init(code: "zh-Hant", shown: true),
                                                    .init(code: "en", shown: false)])
        mine.save(defaults)
        let loaded = SubtitleLanguageList.load(defaults)
        #expect(loaded.wanted == ["ja", "zh-Hant"])
        #expect(loaded.languages.prefix(3).map(\.code) == ["ja", "zh-Hant", "en"])
        #expect(loaded.languages.contains { $0.code == "ko" && !$0.shown })
        SubtitleLanguageList.reset(defaults)
        #expect(!SubtitleLanguageList.isSaved(defaults))
    }

    @Test func resultsFollowTheOrderAndUntickedLanguagesWait() {
        let list = SubtitleLanguageList(languages: [.init(code: "zh-Hant", shown: true), .init(code: "zh-Hans", shown: true),
                                                    .init(code: "ja", shown: true), .init(code: "en", shown: true),
                                                    .init(code: "ko", shown: false)])
        func result(_ key: String, _ language: String) -> SubtitleCandidate {
            SubtitleCandidate(provider: "p", key: key, title: key, language: language)
        }
        // Best-scored first, as the search hands them over.
        let found = [result("en1", "en"), result("hans1", "zh-Hans"), result("ko1", "ko"), result("none", ""),
                     result("hant1", "zh-Hant"), result("ja1", "ja"), result("fi1", "fi"), result("hant2", "zh-Hant"),
                     result("gb", "en-GB")]
        let arranged = list.arrange(found)
        #expect(arranged.shown.map(\.key) == ["hant1", "hant2", "hans1", "ja1", "en1", "gb", "none"])
        // Unticked and unlisted languages wait behind Show All Languages, in the search's order.
        #expect(arranged.hidden.map(\.key) == ["ko1", "fi1"])
    }

    @Test func chineseWithoutAScriptStandsWithTheFirstChineseTicked() {
        let list = SubtitleLanguageList(languages: [.init(code: "en", shown: true), .init(code: "zh-Hant", shown: true),
                                                    .init(code: "zh-Hans", shown: false)])
        #expect(list.rank(of: "zh") == 1)
        #expect(list.rank(of: "zh-Hans") == nil)
        let english = SubtitleLanguageList(languages: [.init(code: "en", shown: true)])
        #expect(english.rank(of: "zh") == nil)
    }

    @Test func fileNamesSetTheChineseScriptRight() {
        // Nothing from the source, or only "Chinese" (which reads as Simplified): the name decides.
        #expect(SubtitleLanguageGuess.refined("", name: "Show.S01E02.繁體中文.srt") == "zh-Hant")
        #expect(SubtitleLanguageGuess.refined("zh-Hans", name: "Show.S01E02.cht.ass") == "zh-Hant")
        #expect(SubtitleLanguageGuess.refined("zh-Hant", name: "[字幕组] Show 02 [简体].ass") == "zh-Hans")
        #expect(SubtitleLanguageGuess.refined("", name: "Show.S01E02.BIG5.srt") == "zh-Hant")
        // Both scripts named, or neither: as the source said.
        #expect(SubtitleLanguageGuess.refined("zh-Hans", name: "Show 简繁双语.ass") == "zh-Hans")
        #expect(SubtitleLanguageGuess.refined("zh-Hant", name: "Show.S01E02.1080p.srt") == "zh-Hant")
        // A telecine release (TC) is not Traditional Chinese; another language the source named stays.
        #expect(SubtitleLanguageGuess.refined("", name: "Movie.2020.TC.x264.srt") == "")
        #expect(SubtitleLanguageGuess.refined("en", name: "Movie.cht.srt") == "en")
    }

    @Test func theTextTellsSimplifiedFromTraditional() {
        #expect(SubtitleLanguageGuess.script(inText: "这个时候你还没来。我们说过了，你会见到他的。为什么？") == "zh-Hans")
        #expect(SubtitleLanguageGuess.script(inText: "這個時候你還沒來。我們說過了，你會見到他的。為什麼？") == "zh-Hant")
        // Too little to tell, or both scripts in one file.
        #expect(SubtitleLanguageGuess.script(inText: "你好") == nil)
        #expect(SubtitleLanguageGuess.script(inText: "Hello there, how are you?") == nil)
        #expect(SubtitleLanguageGuess.script(inText: "这个时候还没来\n這個時候還沒來") == nil)
    }

    @Test func aChineseFileWithoutALanguageIsReadForItsScript() throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n這個時候你還沒來\n\n2\n00:00:03,000 --> 00:00:04,000\n我們說過了，你會見到他的\n"
        let unnamed = try SubtitleDocument(id: "a", name: "episode.srt", data: Data(srt.utf8))
        #expect(unnamed.language == "zh-Hant")
        // "Chinese" from the source, which reads as Simplified, set right by the text.
        let labelled = try SubtitleDocument(id: "b", name: "episode.srt", language: "zh-Hans", data: Data(srt.utf8))
        #expect(labelled.language == "zh-Hant")
        let english = try SubtitleDocument(id: "c", name: "episode.srt", language: "en",
                                           data: Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8))
        #expect(english.language == "en")
    }

    @Test func searchScoringUsesTheRefinedLanguage() {
        let hint = SubtitleHint(title: "Show", languages: ["zh-Hant", "zh-Hans"])
        let candidate = SubtitleCandidate(provider: "p", key: "1", title: "Show.S01E01.繁體.srt", language: "zh")
        let scored = SubtitleSearch.score(candidate, hint: hint)
        #expect(scored?.language == "zh-Hant")
        #expect(scored?.reasons.contains(.language) == true)
    }
}

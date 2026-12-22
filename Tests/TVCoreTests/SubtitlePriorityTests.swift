import Foundation
import Testing
@testable import TVCore

/// Settings › Subtitle Priority and automatic picking (#8289).
struct SubtitlePriorityTests {
    private let simplifiedText = "这个时候你还没来。我们说过了，你会见到他的。"
    private let traditionalText = "這個時候你還沒來。我們說過了，你會見到他的。"
    private let bilingualSimplified = "Hello there, how are you?\n这个时候你还没来。\nWe said we would meet him.\n我们说过了，你会见到他的。\n"
    private let bilingualTraditional = "Hello there, how are you?\n這個時候你還沒來。\nWe said we would meet him.\n我們說過了，你會見到他的。\n"

    @Test func tracksAreClassifiedByTitleLanguageAndLines() {
        #expect(SubtitlePriority.classify(.init(language: nil, title: "CHS")) == .simplifiedChinese)
        #expect(SubtitlePriority.classify(.init(language: nil, title: "CHT")) == .traditionalChinese)
        // Language tags alone.
        #expect(SubtitlePriority.classify(.init(language: "en", title: "English")) == .english)
        #expect(SubtitlePriority.classify(.init(language: "zh-Hans", title: nil)) == .simplifiedChinese)
        #expect(SubtitlePriority.classify(.init(language: "zh-Hant", title: nil)) == .traditionalChinese)
        #expect(SubtitlePriority.classify(.init(language: "ja", title: "日本語")) == .other)
        // A title or file name names the script when the language doesn't (zh without a script).
        #expect(SubtitlePriority.classify(.init(language: "zh", title: "繁體中字")) == .traditionalChinese)
        #expect(SubtitlePriority.classify(.init(language: "zh", title: "简体中字")) == .simplifiedChinese)
        // Bilingual English–Chinese tracks, by the phrases their titles use.
        #expect(SubtitlePriority.classify(.init(language: nil, title: "Show.S01E01.简英双语.ass")) == .bilingualSimplified)
        #expect(SubtitlePriority.classify(.init(language: nil, title: "Show.S01E01.英繁双语.ass")) == .bilingualTraditional)
        #expect(SubtitlePriority.classify(.init(language: "zh-Hant", title: "雙語字幕")) == .bilingualTraditional)
        #expect(SubtitlePriority.classify(.init(language: "en", title: "ENG+CHS")) == .bilingualSimplified)
        // Chinese translated from English.
        #expect(SubtitlePriority.classify(.init(language: "zh-Hans", title: "英翻中")) == .englishTranslatedChinese)
        #expect(SubtitlePriority.classify(.init(language: "zh-Hans", title: "中字 英譯中")) == .englishTranslatedChinese)
        #expect(SubtitlePriority.classify(.init(language: nil, title: "Movie.2026.machine translation.srt")) == .englishTranslatedChinese)
    }

    @Test func aFilesLinesTellItsScriptAndWhetherItIsBilingual() {
        #expect(SubtitlePriority.classify(.init(language: nil, title: "episode.srt", text: simplifiedText)) == .simplifiedChinese)
        #expect(SubtitlePriority.classify(.init(language: nil, title: "episode.srt", text: traditionalText)) == .traditionalChinese)
        #expect(SubtitlePriority.classify(.init(language: "zh", title: "episode.srt", text: traditionalText)) == .traditionalChinese)
        // Chinese and English lines paired make a bilingual file even when its name says nothing.
        #expect(SubtitlePriority.classify(.init(language: nil, title: "episode.srt", text: bilingualSimplified)) == .bilingualSimplified)
        #expect(SubtitlePriority.classify(.init(language: nil, title: "episode.srt", text: bilingualTraditional)) == .bilingualTraditional)
        #expect(SubtitlePriority.isBilingual(bilingualSimplified))
        #expect(!SubtitlePriority.isBilingual(simplifiedText + "\n" + simplifiedText + "\n" + simplifiedText))
        #expect(!SubtitlePriority.isBilingual("Hello there, how are you?\nWe said we would meet him.\nGood night.\nSee you soon.\n"))
        // A stray English line in a Chinese file does not make it bilingual.
        #expect(!SubtitlePriority.isBilingual("这个时候你还没来。\n我们说过了，你会见到他的。\n这个时候你还没来。\n我们说过了，你会见到他的。\nHello\n"))
        // Japanese lines are not Chinese and not English.
        #expect(SubtitlePriority.classify(.init(language: nil, title: "episode.srt", text: "これは日本語の字幕です。\n私たちは彼に会うと言いました。\n")) == .other)
    }

    @Test func filesAndEmbeddedTracksShareOneRanking() {
        let list = SubtitlePriorityList.standard(appLanguage: "zh-Hans")
        let english = SubtitlePriority.Descriptor(language: "en")
        let chinese = SubtitlePriority.Descriptor(language: "zh-Hans")
        #expect(list.prefersFile(chinese, over: nil))
        #expect(list.prefersFile(chinese, over: english))
        #expect(!list.prefersFile(english, over: chinese))
        #expect(!list.prefersFile(.init(language: "en", kind: .named("en.forced.srt")), over: nil))
        #expect(!SubtitlePriorityList(items: []).prefersFile(chinese, over: nil))
        #expect(SubtitlePriority.classify(.init(language: "ja", text: bilingualSimplified)) == .other)
    }

    @Test func theStandardOrderFollowsTheAppLanguage() {
        #expect(SubtitlePriorityList.standard(appLanguage: "zh-Hans").wanted
                == [.bilingualSimplified, .englishTranslatedChinese, .simplifiedChinese, .traditionalChinese,
                    .bilingualTraditional, .english, .other])
        let hant = SubtitlePriorityList.standard(appLanguage: "zh-Hant").wanted
        #expect(hant.prefix(3) == [.bilingualTraditional, .traditionalChinese, .englishTranslatedChinese])
        #expect(Set(hant) == Set(SubtitlePriorityKind.allCases))
        let english = SubtitlePriorityList.standard(appLanguage: "en").wanted
        #expect(english.first == .english)
        #expect(Set(english) == Set(SubtitlePriorityKind.allCases))
    }

    @Test func aSavedOrderIsKeptUntilReset() throws {
        let suite = "subtitlepriority." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Nothing saved: the app keeps its own subtitle choice, so automatic picking is off.
        #expect(!SubtitlePriorityList.isSaved(defaults))
        #expect(SubtitlePriorityList.automatic(defaults) == nil)
        // Once the viewer arranges the order it is saved and used.
        let mine = SubtitlePriorityList(items: [
            .init(kind: .traditionalChinese, enabled: true),
            .init(kind: .bilingualSimplified, enabled: true),
            .init(kind: .simplifiedChinese, enabled: false),
        ])
        defaults.set(try JSONEncoder().encode(mine), forKey: SubtitlePriorityList.key)
        #expect(SubtitlePriorityList.isSaved(defaults))
        let loaded = try #require(SubtitlePriorityList.automatic(defaults))
        #expect(loaded.wanted == [.traditionalChinese, .bilingualSimplified])
        #expect(loaded.items.prefix(3).map(\.kind) == [.traditionalChinese, .bilingualSimplified, .simplifiedChinese])
        // Kinds it never saved join the list unticked.
        #expect(loaded.items.contains { $0.kind == .english && !$0.enabled })
        defaults.removeObject(forKey: SubtitlePriorityList.key)
        #expect(!SubtitlePriorityList.isSaved(defaults))
        #expect(SubtitlePriorityList.automatic(defaults) == nil)
    }

    @Test func theBestTrackFollowsTheOrderAndPrefersPlainSubtitles() {
        let list = SubtitlePriorityList(items: [
            .init(kind: .bilingualSimplified, enabled: true),
            .init(kind: .englishTranslatedChinese, enabled: true),
            .init(kind: .simplifiedChinese, enabled: true),
            .init(kind: .traditionalChinese, enabled: true),
            .init(kind: .english, enabled: true),
        ])
        let tracks: [SubtitlePriority.Descriptor] = [
            .init(language: "zh-Hant", title: "繁體"),
            .init(language: "en", title: "English"),
            .init(language: "zh-Hans", title: "简英双语"),
            .init(language: "zh-Hans", title: "简体"),
            .init(language: "zh-Hans", title: "英翻中"),
            .init(language: "zh-Hans", title: "简英双语", kind: [.forced]),
        ]
        // English + Simplified Chinese is first; a forced track is never picked automatically.
        #expect(list.best(tracks, descriptor: { $0 }) == 2)
        #expect(list.rank(of: tracks[2]) == 0)
        #expect(list.rank(of: .init(language: "ja", title: nil)) == nil)
        // Without it, Chinese translated from English comes next.
        #expect(list.best(Array(tracks.enumerated()).filter { $0.offset != 2 }.map(\.element), descriptor: { $0 }) == 3)
        // Unticked kinds are left out.
        let withoutBilingual = SubtitlePriorityList(items: list.items.map { $0.kind == .bilingualSimplified ? .init(kind: $0.kind, enabled: false) : $0 })
        #expect(withoutBilingual.best(tracks, descriptor: { $0 }) == 4)
        // A plain track beats an SDH one of the same kind, whichever comes first.
        let sdhFirst: [SubtitlePriority.Descriptor] = [
            .init(language: "zh-Hans", title: "简体", kind: [.sdh]),
            .init(language: "zh-Hans", title: "简体"),
        ]
        #expect(list.best(sdhFirst, descriptor: { $0 }) == 1)
        // Nothing to pick: no ticked kind, no candidates, or only forced and commentary tracks.
        #expect(SubtitlePriorityList(items: list.items.map { .init(kind: $0.kind, enabled: false) }).best(tracks, descriptor: { $0 }) == nil)
        #expect(list.best([SubtitlePriority.Descriptor](), descriptor: { $0 }) == nil)
        #expect(list.best([SubtitlePriority.Descriptor(language: "zh-Hans", title: "简英双语", kind: [.commentary])], descriptor: { $0 }) == nil)
    }
}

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

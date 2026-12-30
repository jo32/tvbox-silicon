import Foundation
import Testing
@testable import TVCore

/// Stands in for Apple's Translation: marks each line, fails, or never answers.
struct FakeTranslator: SubtitleTranslating {
    enum Mode { case mark, fail, hang }
    var target = Locale.Language(identifier: "zh-Hans")
    var mode = Mode.mark
    var unsupported: Set<String> = []
    func supports(_ source: Locale.Language) async -> Bool { !unsupported.contains(source.languageCode?.identifier ?? "") }
    func translate(_ lines: [String], from source: Locale.Language) async throws -> [String] {
        switch mode {
        case .mark: return lines.map { "译<\($0)>" }
        case .fail: throw TVError.unsupported("no model")
        case .hang: try await Task.sleep(for: .seconds(60)); return lines
        }
    }
}

@Test func translatedCuesKeepTheirTimes() async {
    let cues = [RemuxPlan.Cue(start: 500_000, end: 2_000_000, text: "<i>Hello</i> &amp; welcome"), .init(start: 3_000_000, end: 4_000_000, text: "Second\nline")]
    let english = Locale.Language(identifier: "en")
    let done = await SubtitleTranslation.translate(cues, from: english, with: FakeTranslator())
    #expect(done.translated && done.error == nil)
    #expect(done.cues == [.init(start: 500_000, end: 2_000_000, text: "译&lt;Hello &amp; welcome&gt;"), .init(start: 3_000_000, end: 4_000_000, text: "译&lt;Second\nline&gt;")])
    // A translator that fails, or doesn't answer in time, leaves the words as they were.
    let failed = await SubtitleTranslation.translate(cues, from: english, with: FakeTranslator(mode: .fail))
    #expect(!failed.translated && failed.cues == cues && failed.error != nil)
    let slow = await SubtitleTranslation.translate(cues, from: english, with: FakeTranslator(mode: .hang), patience: .milliseconds(100))
    #expect(!slow.translated && slow.cues == cues)
    #expect(SubtitleTranslation.cueText("a --> b\n\n\nc") == "a --&gt; b\nc" && SubtitleTranslation.cueText(" \n") == nil)
}

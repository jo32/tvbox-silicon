import Foundation
import Testing
@testable import TVCore

/// The item's own subtitles translated as AVPlayer hands them over ahead of their time (#5946, #4667), and a video
/// page's title and synopsis translated on request (#6673).
@Suite struct NativeSubtitleTranslationTests {
    @Test func handedOverLinesReadAsCuesUntilTheNextHandOver() {
        var schedule = SubtitleSchedule()
        schedule.ahead = 60
        schedule.enqueue(["Where were you?"], at: 12)
        schedule.enqueue([], at: 14.5)
        schedule.enqueue(["At the station.", "Waiting."], at: 15)
        schedule.enqueue(["At the station.", "Waiting."], at: 15)
        schedule.enqueue(["Who for?"], at: 19)
        let cues = schedule.cues(current: (10, ["Hello."]), from: 0, to: 60_000_000)
        #expect(cues == [
            SubtitleDocument.Cue(start: 10_000_000, end: 12_000_000, text: "Hello."),
            SubtitleDocument.Cue(start: 12_000_000, end: 14_500_000, text: "Where were you?"),
            SubtitleDocument.Cue(start: 15_000_000, end: 19_000_000, text: "At the station.\nWaiting."),
            // Its end isn't handed over yet.
            SubtitleDocument.Cue(start: 19_000_000, end: 25_000_000, text: "Who for?"),
        ])
        // Only those in the window; what is up now still counts while it shows.
        #expect(schedule.cues(current: (10, ["Hello."]), from: 11_000_000, to: 13_000_000).map(\.text) == ["Hello.", "Where were you?"])
        #expect(schedule.cues(current: nil, from: 0, to: 60_000_000).first?.text == "Where were you?")
    }

    @Test func aMinuteOfLinesWaitsWithoutBeingCut() {
        var schedule = SubtitleSchedule()
        for index in 0..<100 {
            schedule.enqueue(["Line \(index)"], at: Double(index))
            schedule.enqueue([], at: Double(index) + 0.5)
        }
        #expect(schedule.pending.count == 200)
        #expect(schedule.cues(current: nil, from: 0, to: 200_000_000).count == 100)
    }

    @MainActor @Test func aPagesTitleAndSynopsisAreTranslatedTogetherAndKept() async {
        let device = PageDevice()
        let memory = SubtitleTranslationMemory(directory: nil)
        let texts = ["ある日、彼女が変身した話", "ある日、メスガキ彼女が綺麗に変身してオトナ誘惑ささやく話。何度でも耳元で囁いてくれる。", ""]
        #expect(SubtitleAITranslation.language(ofTexts: texts)?.languageCode == "ja")
        #expect(SubtitleAITranslation.language(ofTexts: ["短い"]) == nil)
        let cues = SubtitleAITranslation.cues(texts)
        #expect(cues.count == 2)
        let translator = LiveSubtitleTranslator(target: "zh-Hant", title: nil, memory: memory, cues: { _, _ in cues }, device: device)
        translator.advance(to: 0)
        for _ in 0..<300 where device.requests.isEmpty || translator.state == .translating { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(device.requests == [cues.map(\.text)])
        #expect(translator.lines(cues.map(\.text)) == cues.map { "\($0.text) [zh]" })
        // Opened again: from memory, nothing asked.
        let again = LiveSubtitleTranslator(target: "zh-Hant", title: nil, memory: memory, cues: { _, _ in cues }, device: device)
        again.advance(to: 0)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(device.requests.count == 1)
        #expect(again.lines([texts[0]]) == ["\(texts[0]) [zh]"])
    }
}

private final class PageDevice: SubtitleTranslating, @unchecked Sendable {
    let target = Locale.Language(identifier: "zh-Hant")
    private let lock = NSLock()
    private var _requests: [[String]] = []
    var requests: [[String]] { lock.withLock { _requests } }
    func supports(_ source: Locale.Language) async -> Bool { true }
    func translate(_ lines: [String], from source: Locale.Language) async throws -> [String] {
        lock.withLock { _requests.append(lines) }
        return lines.map { "\($0) [zh]" }
    }
}

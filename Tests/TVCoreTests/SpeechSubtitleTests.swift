import Foundation
import Testing
@testable import TVCore

/// Generate Subtitles (#6337, #6380): how heard speech becomes lines, what is listened to next, the track's SubRip and
/// cache, and the generator following the playhead. The model itself runs in `TVBoxProbe --speech-subs`.
@Suite struct SpeechLinesTests {
    @Test func longChineseSplitsAtPunctuationWithinTheLimitAndSharesTheTime() {
        let text = "今天晚上的天气很冷，你出门的时候记得多穿一件衣服。我们明天早上八点在火车站见面。"
        let cues = SpeechLines.cues(SpeechUtterance(start: 10, end: 19, text: text))
        #expect(cues.count >= 3)
        #expect(cues.allSatisfy { $0.text.count <= SpeechLines.wideLimit })
        #expect(cues.map(\.text).joined() == text)
        #expect(cues.first?.start == 10)
        #expect(abs((cues.last?.end ?? 0) - 19) < 0.002)
        for (a, b) in zip(cues, cues.dropFirst()) { #expect(abs(a.end - b.start) < 0.002) }
        // Longer lines are up longer.
        let longest = cues.max { $0.text.count < $1.text.count }!, shortest = cues.min { $0.text.count < $1.text.count }!
        #expect(longest.end - longest.start >= shortest.end - shortest.start)
    }

}

@Suite struct SpeechCoverageTests {
    @Test func theGapIsTheFirstStretchNotListenedToWithinTheWindow() {
        let coverage = SpeechCoverage([0...30, 60...90])
        #expect(coverage.gap(from: 5, within: 100) == 30..<60)
        #expect(coverage.gap(from: 65, within: 100) == 90..<165)
        #expect(coverage.gap(from: 65, within: 100, duration: 120) == 90..<120)
        #expect(coverage.gap(from: 65, within: 20) == nil)
        #expect(coverage.gap(from: 31, within: 10) == 31..<41)
        #expect(SpeechCoverage([0...120]).gap(from: 10, within: 150, duration: 120) == nil)
    }
}

@Suite struct SpeechTrackTests {
    @Test func srtIsNumberedTimedAndLingersWithoutRunningIntoTheNextLine() {
        var track = SpeechTrack(language: .english)
        track.add(SpeechUtterance(start: 2, end: 3.9, text: "Good evening, and welcome back.", language: "en"))
        track.add(SpeechUtterance(start: 4.2, end: 4.5, text: "Yes.", language: "en"))
        #expect(track.srt() == """
        1
        00:00:02,000 --> 00:00:04,200
        Good evening, and welcome back.

        2
        00:00:04,200 --> 00:00:05,100
        Yes.

        """)
        #expect(SpeechTrack.stamp(3725.5) == "01:02:05,500")
    }

}

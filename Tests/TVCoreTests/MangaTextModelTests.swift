import CoreGraphics
import Foundation
import Testing
@testable import TVCore

@Suite struct MangaTextModelTests {
    private func column(_ x: Double, _ y: Double, _ height: Double, _ text: String) -> MangaTextLine {
        MangaTextLine(box: CGRect(x: x, y: y, width: 0.03, height: height), text: text, vertical: true)
    }

    @Test func columnsOfABubbleAreOneSentenceFromTheRight() {
        let lines = [column(0.40, 0.35, 0.05, "何か"), column(0.365, 0.35, 0.12, "思い出した？"), column(0.80, 0.36, 0.1, "助かるわ")]
        let bubbles = MangaTextBubbles.bubbles(lines, aspect: 0.7)
        #expect(bubbles.map(\.text) == ["助かるわ", "何か思い出した？"] && bubbles.map(\.lines) == [1, 2])
        #expect(abs(bubbles[1].box.minX - 0.365) < 0.001 && abs(bubbles[1].box.maxX - 0.43) < 0.001)
    }

    @Test func rowsGoFromTheTopWithSpacesBetweenWords() {
        func row(_ y: Double, _ text: String) -> MangaTextLine { MangaTextLine(box: CGRect(x: 0.1, y: y, width: 0.2, height: 0.03), text: text, vertical: false) }
        #expect(MangaTextBubbles.bubbles([row(0.235, "LATER"), row(0.2, "SEE YOU"), row(0.6, "あ"), row(0.635, "い")], aspect: 0.7).map(\.text) == ["SEE YOU LATER", "あい"])
    }

    @Test func visionKeepsAlphabetsAndKorean() {
        let english = ["I WON'T BE ABLE", "TO SLEEP TONIGHT"], japanese = ["なんとか直してやる", "もっといい猫を描くんだ"]
        #expect(MangaTextBubbles.visionReads(english, model: english) && MangaTextBubbles.visionReads(english, model: english + ["ガラ"]))
        #expect(MangaTextBubbles.isKorean(["오늘은 좋네요"]) && !MangaTextBubbles.isKorean(["なんとか"]))
        #expect(!MangaTextBubbles.visionReads([], model: japanese) && !MangaTextBubbles.visionReads(["TRANSLATED BY THE CLUB"], model: japanese))
    }

    @Test func repeatedAnswersAreOneLetterUnlessAGapParts() {
        let read = MangaTextModel.text([0, 1, 1, 0, 1, 2, 3], [1, 0.8, 1, 1, 0.8, 0.8, 0.8], ["a", "b"])
        #expect(read.text == "aab" && abs(read.sure - 0.8) < 0.001)
        #expect(!MangaTextModel.isWords("I") && MangaTextModel.isWords("な") && MangaTextModel.isWords("WOW"))
    }

    @Test func patchesAreBoxedAndSpecksLeftOut() {
        var mask = [Float](repeating: 0, count: 20 * 20)
        for y in 2..<12 { for x in 3..<9 { mask[y * 20 + x] = 255 } }
        mask[15 * 20 + 15] = 255
        #expect(MangaTextModel.spots(mask, width: 20, height: 20) == [CGRect(x: 3, y: 2, width: 6, height: 10)])
    }
}

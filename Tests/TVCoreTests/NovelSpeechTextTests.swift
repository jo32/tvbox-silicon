import Foundation
import Testing
@testable import TVCore

/// How Read Aloud cuts a chapter into the sentences it speaks and highlights.
@Suite struct NovelSpeechTextTests {
    private func texts(_ text: String, limit: Int = 64) -> [String] {
        NovelSpeechText.sentences(in: text, limit: limit).map(\.text)
    }

    @Test func chineseSentencesKeepTheirMarksAndQuotes() {
        #expect(texts("“我喜欢《第九交响曲》。”这句话，影山梓说不出口。最后的形同陌路就是从这里开始的！")
                == ["“我喜欢《第九交响曲》。”", "这句话，影山梓说不出口。", "最后的形同陌路就是从这里开始的！"])
        #expect(texts("真的吗？！……他问。") == ["真的吗？！……", "他问。"])
    }

    @Test func rangesPointBackIntoTheText() {
        let text = "  第一句。\n第二句，还没完\n\n“第三句！”"
        let string = text as NSString
        for sentence in NovelSpeechText.sentences(in: text) {
            #expect(string.substring(with: sentence.range) == sentence.text)
        }
        #expect(texts(text) == ["第一句。", "第二句，还没完", "“第三句！”"])
    }

    @Test func dialogueIsCutFromNarration() {
        let text = "他推开门。“你来了。”她没有抬头。「坐吧。」"
        let sentences = NovelSpeechText.sentences(in: text, dialogue: true)
        #expect(sentences.map(\.text) == ["他推开门。", "“你来了。”", "她没有抬头。", "「坐吧。」"])
        #expect(sentences.map(\.dialogue) == [false, true, false, true])
        let string = text as NSString
        for sentence in sentences { #expect(string.substring(with: sentence.range) == sentence.text) }
        // Narration before a quote in the same sentence is its own part; the full stop after the quote says nothing.
        let mixed = NovelSpeechText.sentences(in: "他说：“走吧。”", dialogue: true)
        #expect(mixed.map(\.text) == ["他说：", "“走吧。”"])
        #expect(mixed.map(\.dialogue) == [false, true])
    }

    @Test func dialogueOffKeepsTheOriginalSegmentation() {
        // Off is the default, and the cut is the one from before there was a dialogue voice: narration and
        // dialogue in one sentence stay one sentence, and nothing is marked dialogue.
        let text = "他推开门。他说：“你来了。坐吧。”她没有抬头。"
        let sentences = NovelSpeechText.sentences(in: text)
        #expect(sentences.map(\.text) == ["他推开门。", "他说：“你来了。", "坐吧。”", "她没有抬头。"])
        #expect(sentences.allSatisfy { !$0.dialogue })
        #expect(texts("他说：“走吧。”") == ["他说：“走吧。”"])
    }

    @Test func aQuoteHoldingSeveralSentencesIsDialogueInEach() {
        // The quote ranges are the paragraph's, met with the sentence cuts: neither sentence alone holds both
        // marks, and both are dialogue all the same.
        let sentences = NovelSpeechText.sentences(in: "他说：“你来了。坐吧。”她没有抬头。", dialogue: true)
        #expect(sentences.map(\.text) == ["他说：", "“你来了。", "坐吧。”", "她没有抬头。"])
        #expect(sentences.map(\.dialogue) == [false, true, true, false])
        let string = "他说：“你来了。坐吧。”她没有抬头。" as NSString
        for sentence in sentences { #expect(string.substring(with: sentence.range) == sentence.text) }
    }

    @Test func switchingMidChapterResumesAtTheSameOffset() {
        // Reading had reached “坐吧。” with the dialogue voice off; switching it on recuts the chapter, and the
        // piece holding that UTF-16 offset is where reading carries on — then back off again, the same place.
        let text = "他推开门。他说：“你来了。坐吧。”她没有抬头。「好。」"
        let off = NovelSpeechText.sentences(in: text)
        let reached = off.first { $0.text == "坐吧。”" }!
        let on = NovelSpeechText.sentences(in: text, dialogue: true)
        let resumed = on[NovelSpeechText.resumeIndex(in: on.map(\.range), at: reached.range.location)]
        #expect(resumed.text == "坐吧。”")
        #expect(resumed.dialogue)
        let backOff = NovelSpeechText.sentences(in: text)
        let again = backOff[NovelSpeechText.resumeIndex(in: backOff.map(\.range), at: resumed.range.location)]
        #expect(again.text == "坐吧。”")
        #expect(!again.dialogue)
    }

    @Test func punctuationAloneIsNotSpoken() {
        #expect(texts("……\n。。。\n——\n好。") == ["好。"])
    }

    @Test func longSentencesAreCutAfterACommaOrAtTheLimit() {
        let long = String(repeating: "很长的一段话", count: 6) + "，" + String(repeating: "接着说下去", count: 6) + "。"
        let pieces = texts(long, limit: 40)
        #expect(pieces.count >= 2)
        #expect(pieces.allSatisfy { ($0 as NSString).length <= 40 })
        #expect(pieces.joined() == long)
        let noCommas = String(repeating: "字", count: 100)
        #expect(texts(noCommas, limit: 30).map { ($0 as NSString).length } == [30, 30, 30, 10])
    }

    @Test func englishFullStopsEndSentencesButNotNumbers() {
        #expect(texts("It costs 3.5 dollars. Fine! Ok?") == ["It costs 3.5 dollars.", "Fine!", "Ok?"])
    }

    @Test func surrogatePairsAreNeverSplit() {
        let text = String(repeating: "𠀋", count: 40)
        for sentence in NovelSpeechText.sentences(in: text, limit: 15) {
            #expect(!sentence.text.unicodeScalars.contains { $0.value == 0xFFFD })
            #expect(sentence.text.allSatisfy { $0 == "𠀋" })
        }
    }
}

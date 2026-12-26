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
        #expect(texts("真的吗？！……他问。") == ["真的吗？！", "他问。"])
    }

    @Test func rangesPointBackIntoTheText() {
        let text = "  第一句。\n第二句，还没完\n\n“第三句！”"
        let string = text as NSString
        for sentence in NovelSpeechText.sentences(in: text) {
            #expect(string.substring(with: sentence.range) == sentence.text)
        }
        #expect(texts(text) == ["第一句。", "第二句，还没完", "“第三句！”"])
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

/// Six full stops in a row, a line a text file wrapped, and a word on its own were what the voice stumbled over (#10126).
@Test func ellipsesAndWrappedLinesAreReadAsPauses() {
    func said(_ text: String) -> [String] { NovelSpeechText.sentences(in: text).map(\.text) }
    #expect(said("我……我不知道。") == ["我，我不知道。"])
    #expect(said("“他走了……”她说。") == ["“他走了。”", "她说。"])
    #expect(said("……好吧。") == ["好吧。"])
    #expect(said("真的吗……？") == ["真的吗？"])
    #expect(said("他慢慢地走进了那间暗室……里面没有人。") == ["他慢慢地走进了那间暗室。", "里面没有人。"])
    #expect(said("等等......别走。") == ["等等，别走。"])
    // The place highlighted is still the text's own.
    let text = "天黑了，\n风很大。\n第三节\n他来了。"
    #expect(said(text) == ["天黑了，风很大。", "第三节", "他来了。"])
    #expect(NovelSpeechText.sentences(in: text).first?.range == NSRange(location: 0, length: 9))
    let line = String(repeating: "山", count: 30)
    #expect(said(line + "\n水流。") == [line + "水流。"])
    #expect(said(line + "\n\n水流。") == [line, "水流。"])
}

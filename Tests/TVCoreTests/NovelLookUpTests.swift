import Testing
@testable import TVCore

@Test func novelLookUpTerm() {
    #expect(NovelLookUp.term(in: "hello world", at: 8) == "world")
    #expect(NovelLookUp.term(in: "hello, world", at: 5) == "hello")
    #expect(NovelLookUp.term(in: "", at: 0) == "")
    #expect(NovelLookUp.term(in: "，。", at: 0) == "")
    // The second paragraph's punctuation doesn't reach into the first.
    #expect(NovelLookUp.term(in: "one\n…two", at: 4) == "")
    #expect(NovelLookUp.term(in: "one\n…two", at: 6) == "two")
    // Chinese has no spaces: a word, holding the pressed character.
    let chinese = NovelLookUp.term(in: "他望着远山，久久没有说话。", at: 8)
    #expect(chinese.contains("没") && chinese.count <= 3)
    // Offsets are UTF-16: an emoji before the word counts as two.
    #expect(NovelLookUp.term(in: "😀 word", at: 3) == "word")
}

@Test func aPressedSentenceIsTheWholeOneUnderIt() {
    // #8868: an ad line inside a paragraph goes without the sentences around it.
    let text = "上一段。\n他走了。请记住本站网址。她笑了。"
    #expect(NovelLookUp.sentence(in: text, at: 12) == "请记住本站网址。")
    #expect(NovelLookUp.sentence(in: text, at: 1) == "上一段。")
    #expect(NovelLookUp.sentence(in: "", at: 0) == "")
}

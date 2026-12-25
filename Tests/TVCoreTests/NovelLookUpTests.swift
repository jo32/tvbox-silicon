import Testing
@testable import TVCore

@Test func novelLookUpTerm() {
    #expect(NovelLookUp.term(in: "hello world", at: 8) == "world")
    #expect(NovelLookUp.term(in: "hello, world", at: 5) == "hello")
    #expect(NovelLookUp.term(in: "", at: 0) == "")
    #expect(NovelLookUp.term(in: "，。", at: 0) == "")
    let chinese = NovelLookUp.term(in: "他望着远山，久久没有说话。", at: 3)
    #expect(!chinese.isEmpty && chinese.count <= 17)
}

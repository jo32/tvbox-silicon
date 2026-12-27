import Testing
@testable import TVCore

@Test func mangaSearchRanksExactTitleFirst() {
    let loose = MangaComic(id: "1", sourceKey: "a", title: "斗破苍穹之大主宰")
    let contains = MangaComic(id: "2", sourceKey: "a", title: "新斗破苍穹")
    let exact = MangaComic(id: "3", sourceKey: "b", title: "斗破苍穹")
    let author = MangaComic(id: "4", sourceKey: "b", title: "武动乾坤", subtitle: "斗破苍穹")
    let ranked = MangaComic.ranked([loose, author, contains, exact], for: "斗破苍穹")
    #expect(ranked.map(\.id) == ["3", "1", "2", "4"])
}

@Test func mangaSearchRankKeepsAnswerOrderWithinOneRank() {
    let first = MangaComic(id: "1", sourceKey: "a", title: "斗破苍穹外传")
    let second = MangaComic(id: "2", sourceKey: "b", title: "斗破苍穹前传")
    #expect(MangaComic.ranked([first, second], for: "斗破苍穹").map(\.id) == ["1", "2"])
    #expect(MangaComic.ranked([second, first], for: "斗破苍穹").map(\.id) == ["2", "1"])
}

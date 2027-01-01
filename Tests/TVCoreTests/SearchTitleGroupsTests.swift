import Foundation
import Testing
@testable import TVCore

private struct Hit { let id: String; let name: String; var year: String? = nil; var note = ""; var folder = false; var rank = 0 }

private func groups(_ hits: [Hit]) -> [SearchTitleGroups.Group<Hit>] {
    SearchTitleGroups.group(hits, id: \.id, name: \.name, year: \.year, note: \.note, mergeable: { !$0.folder }, sourceRank: \.rank)
}

@Test func copiesOfOneWorkMakeOneGroup() {
    let result = groups([
        Hit(id: "a", name: "凡人修仙传"),
        Hit(id: "b", name: "凡人修仙傳【4K高码】"),
        Hit(id: "c", name: "凡人 修仙传 [国语]"),
        Hit(id: "d", name: "凡人修仙传 第二季"),
        Hit(id: "e", name: "完全不同"),
    ])
    #expect(result.map { $0.items.map(\.id) } == [["b", "a", "c"], ["d"], ["e"]])
}

@Test func differentYearsAreDifferentWorks() {
    let result = groups([
        Hit(id: "old", name: "射雕英雄传", year: "1983"),
        Hit(id: "new", name: "射雕英雄传", year: "2017"),
        Hit(id: "near", name: "射雕英雄传", year: "2018-01-02"),
        Hit(id: "none", name: "射雕英雄传"),
    ])
    #expect(result.map { $0.items.map(\.id) } == [["old", "none"], ["new", "near"]])
    #expect(Set(result.map(\.id)).count == 2)
}

@Test func aiRankingPromptCarriesNoAddresses() {
    let prompt = SearchAIRanking.prompt(keyword: "凡人", entries: [.init(id: "1", title: "凡人修仙传", year: "2020", note: "更新至20集", sources: 3, quality: "4K")])
    #expect(prompt.hasPrefix("Search: 凡人\n"))
    #expect(prompt.contains("\"sources\":3"))
    #expect(!prompt.contains("http"))
}

@Test func prioritizeByYearRanksMatchingYearAheadOfOtherYears() {
    let cards: [(id: String, year: Int?)] = [
        ("2001", 2001),
        ("undated", nil),
        ("2026", 2026),
        ("2011", 2011),
        ("2025", 2025),
    ]
    let ordered = SearchTitleGroups.prioritizeByYear(cards, preferredYear: 2026, year: \.year)
    #expect(ordered.map(\.id) == ["2026", "2025", "undated", "2001", "2011"])
}

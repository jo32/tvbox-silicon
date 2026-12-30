import Observation
import Testing
@testable import TVCore

@Test func aTitleThatHoldsTheKeywordMatches() {
    #expect(TitleMatch.matches(title: "机动搜查队404", keyword: "机动搜查队"))
    #expect(TitleMatch.matches(title: "Mission: Impossible - Fallout", keyword: "mission impossible"))
    #expect(TitleMatch.matches(title: "ＡＢＣ　剧", keyword: "abc剧"))
}

@Test func traditionalAndSimplifiedAreTheSame() {
    #expect(TitleMatch.matches(title: "機動搜查隊404", keyword: "机动搜查队"))
    #expect(TitleMatch.matches(title: "机动搜查队", keyword: "機動搜查隊"))
}

@Test func unrelatedTitlesDoNotMatch() {
    #expect(!TitleMatch.matches(title: "后会友期", keyword: "后会无期"))
    #expect(!TitleMatch.matches(title: "Spider-Man", keyword: "batman"))
}

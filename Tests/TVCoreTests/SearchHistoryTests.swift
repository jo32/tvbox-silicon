import Foundation
import Testing
@testable import TVCore

@Test func searchHistoryPutsNewestFirstOnce() {
    let history = SearchHistory.adding(" 庆余年 ", to: ["三体", "庆余年", "繁花"])
    #expect(history == ["庆余年", "三体", "繁花"])
}

@Test func searchHistoryIgnoresBlankText() {
    #expect(SearchHistory.adding("  \n", to: ["三体"]) == ["三体"])
}

@Test func searchHistoryKeepsTwenty() {
    let full = (1...20).map { "show \($0)" }
    let history = SearchHistory.adding("new", to: full)
    #expect(history.count == SearchHistory.limit)
    #expect(history.first == "new")
    #expect(!history.contains("show 20"))
}

@Test func searchHistoryRoundTripsAndToleratesBadData() {
    #expect(SearchHistory.decode(SearchHistory.encode(["a", "b"])) == ["a", "b"])
    #expect(SearchHistory.decode(Data()) == [])
    #expect(SearchHistory.decode(Data("nope".utf8)) == [])
}

@Test func searchHistoryForgetsOneKeepingTheOrder() {
    #expect(SearchHistory.removing("庆余年", from: ["三体", "庆余年", "繁花"]) == ["三体", "繁花"])
    #expect(SearchHistory.removing("没搜过", from: ["三体"]) == ["三体"])
    #expect(SearchHistory.removing("三体", from: ["三体"]) == [])
}

@Test func searchHistorySiteKeyIsStableAndPerSource() {
    let origin = URL(string: "https://example.com/a.json")!
    #expect(SearchHistory.siteKey(origin: origin, siteKey: "one") == SearchHistory.siteKey(origin: origin, siteKey: "one"))
    #expect(SearchHistory.siteKey(origin: origin, siteKey: "one") != SearchHistory.siteKey(origin: origin, siteKey: "two"))
    #expect(!SearchHistory.siteKey(origin: origin, siteKey: "one").contains("example.com"))
}

import Foundation
import Testing
@testable import TVCore

/// Issue #358: a source's `filters` (类型, 地区, 年份…) were dropped, so its finer categories could not be chosen.
@Test func homeFiltersAttachToTheirCategories() throws {
    let json = try JSONDecoder().decode([String: JSONValue].self, from: Data(#"""
    {"class": [{"type_id": "1", "type_name": "电影"}, {"type_id": 2, "type_name": "剧集"}],
     "filters": {"1": [
        {"key": "cateId", "name": "类型", "value": [{"n": "全部", "v": ""}, {"n": "动作片", "v": "6"}, {"n": "喜剧片", "v": "7"}]},
        {"key": "year", "name": "年份", "init": "2024", "value": [{"n": "2024", "v": 2024}, {"n": "2023", "v": 2023}]},
        {"key": "one", "name": "只有一个", "value": [{"n": "全部", "v": ""}]},
        {"name": "没有 key", "value": [{"n": "a", "v": "a"}, {"n": "b", "v": "b"}]}
     ]}}
    """#.utf8))
    let page = CatalogPage(json: json, origin: URL(string: "https://example.com")!)
    let movies = try #require(page.categories.first)
    #expect(movies.filters.map(\.key) == ["cateId", "year"])
    #expect(movies.filters[0].options.map(\.name) == ["全部", "动作片", "喜剧片"])
    #expect(movies.filters[1].options.map(\.value) == ["2024", "2023"])
    #expect(CategoryFilter.initialChoices(movies.filters) == ["cateId": "", "year": "2024"])
    #expect(page.categories[1].id == "2" && page.categories[1].filters.isEmpty)
}

@Test func filterChoicesReachEachKindOfSource() throws {
    let choices = ["area": "美国", "cateId": "", "year": "2024"]
    let json = #"{"area":"美国","year":"2024"}"#
    #expect(CatalogClient.filterParameters(choices, siteType: 3) == ["filters": json])
    #expect(CatalogClient.filterParameters(choices, siteType: 1) == ["f": json])
    #expect(CatalogClient.filterParameters(choices, siteType: 4) == ["ext": Data(json.utf8).base64EncodedString()])
    #expect(CatalogClient.filterParameters(["cateId": ""], siteType: 3).isEmpty)

    // Base64 can hold `+`, which a server reads as a space unless it is escaped.
    let base = URL(string: "https://example.com/config.json")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","api":"https://example.com/api?token=a+b","type":4}]}"#.utf8), origin: base)
    let client = CatalogClient(site: config.sites[0], origin: base)
    let ext = Data(">>>???".utf8).base64EncodedString()
    #expect(ext == "Pj4+Pz8/")
    let url = try client.requestURL(["t": "1", "ext": ext])
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(query.percentEncodedQuery?.contains("token=a+b") == true)
    #expect(query.queryItems?.first { $0.name == "ext" }?.value == ext)
    #expect(!(query.percentEncodedQueryItems?.first { $0.name == "ext" }?.value?.contains("+") ?? true))
}

private let filterSpider = #"""
export default {
    async category(tid, pg, filter, extend) { return JSON.stringify({ list: [{ vod_id: tid, vod_name: JSON.stringify(extend) }] }); },
    async search(wd, quick, pg, extend = {}) { return JSON.stringify({ list: [{ vod_id: wd, vod_name: JSON.stringify(extend) }] }); }
};
"""#

@Test func javaScriptSpidersGetTheFilterChoices() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("script-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let session = try await ScriptSession.start(api: "https://scripts.example/filters.js", key: "test", ext: "", profile: folder.appendingPathComponent("profile"), label: "test", source: filterSpider)
    defer { session.close() }
    func extend(_ params: [String: String]) async throws -> [String: String] {
        let envelope = try await session.call(params)
        let result = try #require(envelope["result"]?.string, "\(envelope)")
        let page = try JSONDecoder().decode([String: JSONValue].self, from: Data(result.utf8))
        let name = try #require(page["list"]?.array?.first?.object?["vod_name"]?.string)
        return try JSONDecoder().decode([String: String].self, from: Data(name.utf8))
    }
    #expect(try await extend(["t": "1", "pg": "1", "filters": #"{"area":"美国"}"#]) == ["area": "美国"])
    #expect(try await extend(["t": "1", "pg": "1"]).isEmpty)
    #expect(try await extend(["wd": "x", "pg": "1", "filters": #"{"days":"7"}"#]) == ["days": "7"])
    #expect(try await extend(["wd": "x", "pg": "1"]).isEmpty)
}

@Test func requestURLPlusIsEscapedInEveryValueItAdds() throws {
    let base = URL(string: "https://example.com/config.json")!
    // The endpoint's own `token=a+b` stays exactly as written; values the request adds do not.
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","api":"https://example.com/api?token=a+b","type":4}]}"#.utf8), origin: base)
    let client = CatalogClient(site: config.sites[0], origin: base)
    let url = try client.requestURL(["wd": "a+b", "ids": "x+y", "t": "1"])
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(query.percentEncodedQuery?.contains("token=a+b") == true)
    #expect(query.percentEncodedQuery?.contains("wd=a%2Bb") == true)
    #expect(query.percentEncodedQuery?.contains("ids=x%2By") == true)
    #expect(query.queryItems?.first { $0.name == "wd" }?.value == "a+b")
}

/// #11007, item 5: a filter with 400 choices (performer, studio, tag) is hard to search by scrolling,
/// so past 30 choices it gets a search box and typing narrows the names in the source's order.
@Test func longFilterListsGetASearchBox() {
    let many = CategoryFilter(key: "actor", name: "女优",
                              options: (0...400).map { .init(name: "Performer \($0)", value: "\($0)") }
                                  + [.init(name: "Satō Yui", value: "sato")])
    #expect(many.isSearchable)
    #expect(many.matchingOptions(query: "").count == many.options.count)
    #expect(many.matchingOptions(query: "  ").count == many.options.count)
    #expect(many.matchingOptions(query: "performer 40").map(\.value) == ["40", "400"])
    #expect(many.matchingOptions(query: "sato").map(\.value) == ["sato"])
    #expect(many.matchingOptions(query: "nobody").isEmpty)

    // The line itself: 30 choices still fit a menu, the 31st brings the search box.
    let thirty = CategoryFilter(key: "year", name: "年份",
                                options: (0..<30).map { .init(name: "\(2026 - $0)", value: "\(2026 - $0)") })
    #expect(!thirty.isSearchable)
    #expect(thirty.matchingOptions(query: "202").count == 7)
    let thirtyOne = CategoryFilter(key: "year", name: "年份",
                                   options: (0..<31).map { .init(name: "\(2026 - $0)", value: "\(2026 - $0)") })
    #expect(thirtyOne.isSearchable)
}

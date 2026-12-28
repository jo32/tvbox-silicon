import Foundation
import Testing
@testable import TVCore

/// A source's title that ends in its year, for a work the catalogs list without it (#9590).
@Suite struct DanmakuTrailingYearTests {
    /// Lists `works` (title, year) under the keywords that name them exactly.
    private actor Server {
        var keywords: [String] = []
        let works: [(title: String, year: String)]
        init(_ works: [(title: String, year: String)]) { self.works = works }
        func send(_ request: URLRequest) throws -> Data {
            let path = request.url!.path
            if path.hasSuffix("search/anime") {
                let keyword = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "keyword" }?.value ?? ""
                keywords.append(keyword)
                let rows: [[String: Any]] = works.enumerated().filter { $0.element.title == keyword }.map {
                    ["animeId": $0.offset + 1, "animeTitle": $0.element.title, "startDate": $0.element.year + "-01-01T00:00:00", "source": "tencent"]
                }
                return try JSONSerialization.data(withJSONObject: ["animes": rows])
            }
            if path.contains("/bangumi/") {
                return Data(#"{"bangumi":{"episodes":[{"episodeId":22,"episodeTitle":"第22集","episodeNumber":"22"}]}}"#.utf8)
            }
            if path.contains("/comment/") { return Data(#"{"count":1,"comments":[{"p":"1.00,1,16777215,[qq]","m":"好","t":1}]}"#.utf8) }
            throw TVError.http(404)
        }
    }
    private func resolve(_ server: Server, _ title: String, address: String = "https://example.com") async throws -> AutomaticDanmakuResult {
        let root = FileManager.default.temporaryDirectory.appending(path: "danmaku-year-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = DanmakuResolver(cache: MediaCache(root: root), http: .init { try await server.send($0) }, dandanServer: address)
        return try await resolver.resolve(PlaybackHistoryContext(origin: URL(string: "https://example.com/s")!, sourceKey: "drive", sourceName: "Drive",
            videoID: "v", videoName: title, episodeID: "e", episodeName: "第22集", episodeFlag: "line"))
    }

    @Test func theYearIsReadApart() {
        #expect(CatalogDanmakuMatcher.trailingYear("新聊斋2026").map { [$0.title, $0.year] } == ["新聊斋", "2026"])
        #expect(CatalogDanmakuMatcher.trailingYear("新聊斋（2026）").map { [$0.title, $0.year] } == ["新聊斋", "2026"])
        for whole in ["新聊斋", "1917", "2012", "庆余年2", "代号12026"] { #expect(CatalogDanmakuMatcher.trailingYear(whole) == nil) }
    }

    @Test func aTitleWithItsYearFindsTheWorkWithoutIt() async throws {
        let server = Server([("新聊斋", "2026")])
        #expect(try await resolve(server, "新聊斋2026").state == "loaded")
        #expect(await server.keywords == ["新聊斋2026", "新聊斋"])
    }

    @Test func aWorkOfAnotherYearIsNotTaken() async throws {
        #expect(try await resolve(Server([("新聊斋", "2005")]), "新聊斋2026").comments.isEmpty)
    }

    @Test func aYearThatIsPartOfTheTitleIsAskedOnce() async throws {
        let server = Server([("请回答1988", "2015"), ("请回答", "1988")])
        #expect(try await resolve(server, "请回答1988").track.contains("请回答1988"))
        #expect(await server.keywords == ["请回答1988"])
    }

    @Test func aSearchTypedByHandDropsTheYearToo() async throws {
        let server = Server([("新聊斋", "2026")])
        let client = try CatalogDanmakuClient(address: "https://example.com", transport: .init { try await server.send($0) })
        #expect(try await client.search(typed: "新聊斋2026").map(\.title) == ["新聊斋"])
        #expect(try await client.search(typed: "没有这部").isEmpty)
        #expect(await server.keywords == ["新聊斋2026", "新聊斋", "没有这部"])
    }

    /// A list saved for the title is found again for its next episode.
    @Test func aSavedListOfThatYearStillFits() {
        let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/s")!, sourceKey: "drive", sourceName: "Drive",
            videoID: "v", videoName: "新聊斋2026", episodeID: "e", episodeName: "第22集", episodeFlag: "line")
        func saved(_ year: String?) -> DanmakuMapping {
            DanmakuMapping(provider: "dandan", title: "新聊斋", year: year, tracks: [DanmakuTrack(number: 22, title: "第22集", id: "22")])
        }
        #expect(saved("2026").track(for: context)?.id == "22")
        #expect(saved(nil).track(for: context) == nil && saved("2005").track(for: context) == nil)
    }

    /// The search field starts without the source's year, and keeps one that is the title's own (#10416).
    @Test func theSearchFieldLeavesOutTheReleaseYear() throws {
        let now = try #require(DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 27).date)
        func title(_ text: String, _ year: String? = nil) -> String { CatalogDanmakuMatcher.searchTitle(text, year: year, now: now) }
        #expect(title("新聊斋2026") == "新聊斋" && title("新聊斋（2025）") == "新聊斋" && title("新聊斋2005", "2005") == "新聊斋")
        for whole in ["请回答1988", "银翼杀手2049", "1917", "庆余年2"] { #expect(title(whole) == whole) }
        #expect(title("请回答1988", "2015") == "请回答1988" && title("某剧（第二季）") == "某剧（第二季）")
    }
}

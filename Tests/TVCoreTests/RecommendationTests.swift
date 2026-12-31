import Foundation
import Testing
@testable import TVCore

@Test func realIndexRecommendationsDoNotRequirePlaybackIDs() throws {
    let origin = URL(string: "https://example.com/config.json")!
    let url = try #require(Bundle.module.url(forResource: "recommendations", withExtension: "json", subdirectory: "Fixtures"))
    let raw = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: url))
    let entries = try #require(raw["list"]?.array)
    let items = entries.compactMap { $0.object.flatMap { Recommendation(json: $0, origin: origin, isIndex: true) } }
    #expect(items.count == 3)
    #expect(items[1].name == "兰香如故")
    #expect(items[1].destination == .search("兰香如故"))
    #expect(items[1].poster?.url.path.hasSuffix(".jpg") == true)
    #expect(items[1].poster?.headers["Referer"] == "https://api.douban.com/")
    #expect(items[1].poster?.headers["User-Agent"]?.hasPrefix("Mozilla/") == true)
    // Ranking cards must not fabricate an ID and try to call a detail endpoint.
    #expect(CatalogPage(json: raw, origin: origin).videos.isEmpty)
}

@Test func posterHeaderSuffixPreservesURLAndTransportHeaders() throws {
    let origin = URL(string: "https://example.com/config.json")!
    let poster = try #require(PosterResource(address: "/art/@2x.jpg@Referer=https://origin.example/@User-Agent=Example Agent@Cookie=id=1", origin: origin))
    #expect(poster.url.absoluteString == "https://example.com/art/@2x.jpg")
    #expect(poster.headers["Referer"] == "https://origin.example/")
    #expect(poster.headers["User-Agent"] == "Example Agent")
    #expect(poster.headers["Cookie"] == "id=1")
    let plain = try #require(PosterResource(address: "/image@2x.jpg", origin: origin))
    #expect(plain.url.path == "/image@2x.jpg")
    #expect(plain.headers.isEmpty)
    let json = try #require(PosterResource(address: #"/image.jpg@Headers={"Referer":"https://example.org/","User-Agent":"Custom"}"#, origin: origin))
    #expect(json.headers["Referer"] == "https://example.org/")
}

@Test func watchNowRowsDropOnlyExactRepeats() {
    // The picks and the first category holding the same titles, in another order: the category row goes (#8361).
    #expect(DuplicateRows.keepingFirst([["a", "b", "c"], ["c", "a", "b"], ["d"]]) == [0, 2])
    // A row with anything of its own stays, and so does one holding only part of an earlier row.
    #expect(DuplicateRows.keepingFirst([["a", "b"], ["a", "b", "c"], ["a"]]) == [0, 1, 2])
    // Empty rows are left to their own handling, and a repeat of a later row goes too.
    #expect(DuplicateRows.keepingFirst([[], ["a"], [], ["b"], ["a"]]) == [0, 1, 2, 3])
    #expect(DuplicateRows.keepingFirst([]) == [])
}

@Test func watchNowIndexRowsCompareSearchesAndFoldersSeparately() throws {
    let origin = URL(string: "https://example.com/config.json")!
    let pick = try #require(Recommendation(json: ["vod_name": .string("Dune")], origin: origin, isIndex: true))
    let chart = try #require(Recommendation(json: ["vod_id": .string("top"), "vod_name": .string("Top"),
                                                  "vod_tag": .string("folder")], origin: origin, isIndex: true))
    let film = Video(id: "1", name: "Dune")
    let folder = Video(id: "top", name: "Top", category: "folder")
    // The same search and folder in reverse order go. A different folder or a second film of the same name stays.
    let rows = [[folder, film], [Video(id: "new", name: "Top", category: "folder"), film],
                [folder, film, Video(id: "2", name: "Dune")], [film]]
    #expect(DuplicateRows.keepingCategories(picks: [pick, chart], categories: rows, isIndex: true) == [1, 2, 3])
}

@Test func watchNowIndexRowsKeepDifferentActionsWithTheSameID() {
    let folder = Video(id: "drive", name: "Drive", category: "folder")
    let login = Video(id: "drive", name: "Login", action: "LoginShow")
    let clean = Video(id: "drive", name: "Clean", action: "quarkClean")
    let rows = [[folder], [login], [clean], [login]]
    #expect(DuplicateRows.keepingCategories(picks: [], categories: rows, isIndex: true) == [0, 1, 2])
}

import Foundation
import Testing
@testable import TVCore

/// A Legado book source list is recognised as one (text and audio sources are kept, image and file ones not); other JSON is not.
@Test func novelSourceListIsRecognised() throws {
    let list = """
    [{"bookSourceUrl":"https://a.example","bookSourceName":"A","bookSourceGroup":"精品","searchUrl":"/s?q={{key}}","ruleSearch":{"bookList":"class.item"}},
     {"bookSourceUrl":"https://b.example","bookSourceName":"B","bookSourceType":2,"searchUrl":"/s","ruleSearch":{}},
     {"bookSourceUrl":"https://c.example","bookSourceName":"C","enabled":false,"exploreUrl":"玄幻::/c/1","ruleToc":{}},
     {"bookSourceUrl":"https://a.example","bookSourceName":"A again","searchUrl":"/s","ruleSearch":{}}]
    """
    let sources = try #require(NovelSource.list(from: Data(list.utf8)))
    #expect(sources.map(\.name) == ["A", "C"])
    #expect(sources[0].searchable && !sources[0].explorable && !sources[0].disabledByList)
    #expect(!sources[1].searchable && sources[1].explorable && sources[1].disabledByList)
    #expect(sources[0].group == "精品")
    // One source on its own counts too.
    #expect(NovelSource.list(from: Data(#"{"bookSourceUrl":"https://x","searchUrl":"/s"}"#.utf8))?.count == 1)
    // A TVBox subscription and a Venera index are not book source lists.
    #expect(NovelSource.list(from: Data(#"{"sites":[{"key":"a","api":"b"}]}"#.utf8)) == nil)
    #expect(NovelSource.list(from: Data(#"[{"name":"x","key":"x","fileName":"x.js"}]"#.utf8)) == nil)
}

/// Search joins the same title and author from several sources, and puts exact title matches first.
@Test func novelSearchMergesBooksAcrossSources() {
    var hits: [NovelSearchHit] = []
    NovelBooks.merge([NovelBook(sourceKey: "s1", url: "/1", name: "凡人修仙传之仙界篇", author: "忘语"),
                      NovelBook(sourceKey: "s1", url: "/2", name: "凡人修仙传", author: "忘语")], into: &hits, keyword: "凡人修仙传")
    NovelBooks.merge([NovelBook(sourceKey: "s2", url: "/x", name: "凡人修仙传 ", author: "忘语"),
                      NovelBook(sourceKey: "s2", url: "/y", name: "", author: "")], into: &hits, keyword: "凡人修仙传")
    #expect(hits.count == 2)
    #expect(hits[0].book.name == "凡人修仙传")
    #expect(hits[0].books.map(\.sourceKey) == ["s1", "s2"])
}

@Test func novelCoverCarriesItsHeaders() {
    let book = NovelBook(sourceKey: "s", url: "/b", name: "n", cover: #"https://img.example/c.jpg,{"headers":{"Referer":"https://example.com"}}"#)
    #expect(book.coverRequest?.url.absoluteString == "https://img.example/c.jpg")
    #expect(book.coverRequest?.headers["Referer"] == "https://example.com")
    #expect(NovelBook(sourceKey: "s", url: "/b", name: "n", cover: "//img.example/c.jpg").coverRequest?.url.scheme == "https")
}

/// A list's own name (#1099): lists saved before it had one still load, and rows use the name over the address's.
@Test func novelSourceListsKeepTheirOwnName() throws {
    let saved = Data(#"[{"address":"https://example.com/shu/yuan.json","count":3,"updated":0}]"#.utf8)
    var list = try #require(try JSONDecoder().decode([NovelSourceList].self, from: saved).first)
    #expect(list.name == nil)
    #expect(NovelSources.title(of: list) == "example.com · yuan")
    list.name = "王二小"
    let again = try JSONDecoder().decode(NovelSourceList.self, from: JSONEncoder().encode(list))
    #expect(NovelSources.title(of: again) == "王二小")
    // On raw.githubusercontent.com the repository names the list (#11528), so two repositories'
    // same-named files are not both "raw.githubusercontent.com · yuan".
    let raw = URL(string: "https://raw.githubusercontent.com/alice/books/main/yuan.json")!
    #expect(NovelSources.title(of: raw) == "alice/books · yuan")
}

@Test func damagedNovelSourceListsAreSetAside() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "noveldamaged-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let bad = Data("not json".utf8)
    try bad.write(to: root.appendingPathComponent("lists.json"))
    try bad.write(to: root.appendingPathComponent("switches.json"))
    let sources = NovelSources(root: root)
    #expect(sources.listed.isEmpty)
    #expect(sources.switches.isEmpty)
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(names.filter { $0.hasPrefix("lists.json.corrupt-") }.count == 1)
    #expect(names.filter { $0.hasPrefix("switches.json.corrupt-") }.count == 1)
    sources.setEnabled(true, for: ["x"])
    let after = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(after.filter { $0.hasPrefix("lists.json.corrupt-") }.count == 1)
}

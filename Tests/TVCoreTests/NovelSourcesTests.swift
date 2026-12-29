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

@Test func novelImportLinksCarryTheListAddress() {
    let link = URL(string: "legado://import/bookSource?src=https%3A%2F%2Fexample.com%2Fsources.json")!
    #expect(NovelSources.importAddress(link)?.absoluteString == "https://example.com/sources.json")
    #expect(NovelSources.importAddress(URL(string: "https://example.com/sources.json")!) == nil)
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

/// The text and the audiobook of one title are two cards, not one: merging them would offer the
/// first arrival's chapters for both. Audio copies from several sources still join each other.
@Test func novelSearchKeepsAudioAndTextApart() {
    var hits: [NovelSearchHit] = []
    NovelBooks.merge([NovelBook(sourceKey: "s1", url: "/text", name: "凡人修仙传", author: "忘语"),
                      NovelBook(sourceKey: "s2", url: "/audio", name: "凡人修仙传", author: "忘语", isAudio: true)],
                     into: &hits, keyword: "凡人修仙传")
    NovelBooks.merge([NovelBook(sourceKey: "s3", url: "/audio2", name: "凡人修仙传", author: "忘语", isAudio: true),
                      NovelBook(sourceKey: "s4", url: "/text2", name: "凡人修仙传", author: "忘语")],
                     into: &hits, keyword: "凡人修仙传")
    #expect(hits.count == 2)
    #expect(hits.first { !$0.book.isAudio }?.books.map(\.sourceKey) == ["s1", "s4"])
    #expect(hits.first { $0.book.isAudio }?.books.map(\.sourceKey) == ["s2", "s3"])
}

@Test func novelExactSearchMatchesWholeContinuousKeywordCaseInsensitively() {
    var hits: [NovelSearchHit] = []
    NovelBooks.merge([
        NovelBook(sourceKey: "s1", url: "/match", name: "The Quiet Sea", author: "A"),
        NovelBook(sourceKey: "s1", url: "/split", name: "The Quiet: Blue Sea", author: "B"),
        NovelBook(sourceKey: "s1", url: "/words", name: "Sea of Quiet", author: "C")
    ], into: &hits, keyword: "  QUIET SEA  ", mode: .exact)

    #expect(hits.map(\.book.url) == ["/match"])
}

@Test func novelFuzzySearchKeepsCurrentTitleResultsAndExactSearchAllowsBlankKeyword() {
    let matching = NovelBook(sourceKey: "s1", url: "/match", name: "Quiet Sea", author: "A")
    let unrelated = NovelBook(sourceKey: "s1", url: "/other", name: "Blue Sky", author: "B")
    var fuzzyHits: [NovelSearchHit] = []
    NovelBooks.merge([unrelated, matching], into: &fuzzyHits, keyword: "Quiet Sea")
    #expect(fuzzyHits.map(\.book.url) == ["/match", "/other"])

    let matcher = CatalogSearchMatcher(keyword: " \n ", dimension: .title, mode: .exact)
    #expect(matcher.matches(name: "Anything", author: "Anyone"))
}

/// A search over a few hundred sources: every answer is merged on the main thread, so it must stay quick as results pile up.
@Test func novelSearchMergesManyAnswersQuickly() {
    var hits: [NovelSearchHit] = []
    let started = Date()
    for source in 0..<300 {
        let books = (0..<20).map { NovelBook(sourceKey: "s\(source)", url: "/\(source)/\($0)", name: "第\((source * 7 + $0) % 1000)本 斗破苍穹", author: "天蚕土豆") }
        NovelBooks.merge(books, into: &hits, keyword: "斗破苍穹")
    }
    #expect(hits.count == 1000)
    #expect(hits.allSatisfy { Set($0.books.map(\.sourceKey)).count == $0.books.count })
    #expect(Date().timeIntervalSince(started) < 10)
}

@Test func novelCoverCarriesItsHeaders() {
    let book = NovelBook(sourceKey: "s", url: "/b", name: "n", cover: #"https://img.example/c.jpg,{"headers":{"Referer":"https://example.com"}}"#)
    #expect(book.coverRequest?.url.absoluteString == "https://img.example/c.jpg")
    #expect(book.coverRequest?.headers["Referer"] == "https://example.com")
    #expect(NovelBook(sourceKey: "s", url: "/b", name: "n", cover: "//img.example/c.jpg").coverRequest?.url.scheme == "https")
}

/// A Legado subscription source (订阅源) is not a book source list: it names the page it opens, and that page's
/// one-tap import links are the book source lists to offer, each named after the text before it.
@Test func novelSubscriptionSourceOpensItsPageOfLists() throws {
    let feed = """
    [{"articleStyle":0,"enableJs":true,"ruleArticles":"id.content@h3","ruleLink":"a@href","ruleTitle":"a@textNodes","singleUrl":true,
      "sortUrl":"首页::https://lists.example","sourceGroup":"书源","sourceName":"阅读APP源","sourceUrl":"https://lists.example"}]
    """
    #expect(NovelSourceIndex.pages(from: Data(feed.utf8)) == [URL(string: "https://lists.example")!])
    #expect(NovelSource.list(from: Data(feed.utf8)) == nil)
    // No sortUrl: the source's own address; a scripted one is skipped.
    #expect(NovelSourceIndex.pages(from: Data(#"{"sourceUrl":"https://b.example/x","ruleArticles":"a"}"#.utf8)) == [URL(string: "https://b.example/x")!])
    #expect(NovelSourceIndex.pages(from: Data(#"{"sourceUrl":"https://b.example","sortUrl":"@js:result"}"#.utf8)) == [])
    // Book sources and TVBox subscriptions are not subscription sources.
    #expect(NovelSourceIndex.pages(from: Data(#"[{"bookSourceUrl":"https://a","sourceUrl":"https://a","searchUrl":"/s"}]"#.utf8)) == nil)
    #expect(NovelSourceIndex.pages(from: Data(#"{"sites":[{"key":"a","api":"b"}]}"#.utf8)) == nil)

    let page = """
    <h2 id="id_0">书源</h2><p><details><summary>点击展开</summary></p>
    <ul><li><p>全量书源 </p><ul>
    <li><a href="https://lists.example/sources/b778.json">访问直链</a></li>
    <li><a href="legado://import/bookSource?src=https://lists.example/sources/b778.json">一键导入</a></li>
    <li>上一次同步状态: 同步成功, 共 3907 条</li></ul></li></ul><hr />
    <ul><li><p>XIU2精品书源 &amp; more 🔥</p><ul>
    <li><a href="legado://import/bookSource?src=https://lists.example/sources/71e5.json">一键导入</a></li></ul></li></ul>
    <ul><li><p>无名</p><ul><li><a href="yuedu://booksource/importonline?src=/sources/rel.json">x</a></li></ul></li></ul>
    <h2 id="id_1">订阅源</h2><ul><li><p>订阅</p><ul>
    <li><a href="legado://import/rssSource?src=https://lists.example/sources/c579.json">一键导入</a></li>
    <li><a href="legado://import/bookSource?src=https://lists.example/sources/b778.json">again</a></li></ul></li></ul>
    """
    let offers = NovelSourceIndex.offers(inPage: Data(page.utf8), origin: URL(string: "https://lists.example/")!)
    #expect(offers.map(\.name) == ["全量书源", "XIU2精品书源 & more 🔥", "无名"])
    #expect(offers.map(\.address.absoluteString) == ["https://lists.example/sources/b778.json", "https://lists.example/sources/71e5.json",
                                                     "https://lists.example/sources/rel.json"])
    #expect(NovelSourceIndex.offers(inPage: Data(#"{"sites":[]}"#.utf8), origin: URL(string: "https://x")!).isEmpty)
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
}

/// Explore kinds as the source lays them out (#5462): headings and `layout_wrapBefore` kinds start rows,
/// and a repeated entry — each filter dimension's 全部 at one address — gets an identity of its own.
@Test func novelExploreKindsGroupAndKey() {
    let kinds = [
        NovelExploreKind(title: "状态", url: ""),
        NovelExploreKind(title: "全部", url: "/books"),
        NovelExploreKind(title: "已完结", url: "/books?done=1"),
        NovelExploreKind(title: "字数", url: ""),
        NovelExploreKind(title: "全部", url: "/books"),
        NovelExploreKind(title: "长篇", url: "/books?long=1", wrap: true),
        NovelExploreKind(title: "短篇", url: "/books?short=1"),
        NovelExploreKind(title: "空组", url: ""),
    ]
    let groups = NovelExploreKind.groups(kinds)
    #expect(groups.map(\.heading) == ["状态", "字数", nil])
    #expect(groups.map { $0.kinds.map(\.title) } == [["全部", "已完结"], ["全部"], ["长篇", "短篇"]])
    let lists = kinds.filter { !$0.url.isEmpty }
    #expect(NovelExploreKind.keys(lists) == ["全部|/books", "已完结|/books?done=1", "全部|/books#1", "长篇|/books?long=1", "短篇|/books?short=1"])
    // No headings, no wraps: one unheaded row, as before.
    #expect(NovelExploreKind.groups(lists.filter { $0.wrap == nil }).count == 1)
}

/// A list with a line of its own heads the ones after it: 起点中文's genres, each repeating 签约榜, 畅销榜… under it.
@Test func novelExploreKindsBranch() {
    func kind(_ title: String, full: Bool = false) -> NovelExploreKind { NovelExploreKind(title: title, url: "/" + title, full: full ? true : nil) }
    let kinds = [kind("最近更新"), kind("完本"), kind("玄幻", full: true), kind("东方玄幻"), kind("签约榜"), kind("奇幻", full: true), kind("签约榜")]
    #expect(NovelExploreKind.branches(kinds) == [0..<1, 1..<2, 2..<5, 5..<7])
    #expect(NovelExploreKind.branches([kind("玄幻", full: true), kind("东方玄幻")]) == nil)
    #expect(NovelExploreKind.branches([kind("玄幻", full: true), kind("奇幻", full: true)]) == nil)
    #expect(NovelExploreKind.branches(kinds.map { kind($0.title) }) == nil)
}

/// The shelf's new-chapter badge never counts more than the chapters after the reading place, nor below zero.
@Test func novelNewChapterBadgeStaysWithinUnreadChapters() {
    #expect(NovelLibrary.ShelfBook.unreadNew(5, count: 85, chapterIndex: 10) == 5)
    #expect(NovelLibrary.ShelfBook.unreadNew(5, count: 85, chapterIndex: 82) == 2)
    #expect(NovelLibrary.ShelfBook.unreadNew(5, count: 85, chapterIndex: 84) == 0)
    #expect(NovelLibrary.ShelfBook.unreadNew(5, count: 40, chapterIndex: 60) == 0)
    #expect(NovelLibrary.ShelfBook.unreadNew(0, count: 85, chapterIndex: 0) == 0)
}

/// A book with new chapters leads the shelf until another is read: an imported file, which never has new chapters,
/// stayed behind every serial with unread ones however recently it was read (#7270).
@Test func novelShelfShowsTheBookReadLastFirst() throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func book(_ name: String, read minutes: Double, chapters: Int = 100) -> NovelLibrary.ShelfBook {
        NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "s", url: "https://s.test/" + name, name: name), chapterIndex: 9,
                               chapterCount: chapters, updated: start + minutes * 60)
    }
    func names(_ shelf: [NovelLibrary.ShelfBook]) -> [String] { NovelLibrary.shown(shelf).map(\.book.name) }
    let local = book("local", read: 30), other = book("other", read: 20)
    var serial = book("serial", read: 10), old = book("old", read: 0)
    #expect(names([local, other, serial, old]) == ["local", "other", "serial", "old"])

    // New chapters found after everything was read: first. Found before `local` was read: after it.
    serial.found(chapters: 103, at: start + 40 * 60)
    #expect(serial.newChapters == 3)
    #expect(names([local, other, serial, old]) == ["serial", "local", "other", "old"])
    serial.newSince = start + 25 * 60
    #expect(names([local, other, serial, old]) == ["local", "serial", "other", "old"])
    // Two with new chapters: the latest found first.
    old.found(chapters: 101, at: start + 50 * 60)
    #expect(names([local, other, serial, old]) == ["old", "local", "serial", "other"])
    // Read since, with some still unread: its place is when it was read.
    serial.updated = start + 60 * 60
    #expect(names([serial, local, other, old]) == ["serial", "old", "local", "other"])

    // The same count again finds nothing new, and the first count of a book isn't new chapters.
    let before = serial
    serial.found(chapters: 103, at: start + 90 * 60)
    #expect(serial == before)
    var fresh = book("fresh", read: 0, chapters: 0)
    fresh.found(chapters: 50)
    #expect(fresh.newChapters == 0 && fresh.newSince == nil && fresh.chapterCount == 50)

    // Saved and read back; a shelf saved before `newSince` keeps the reading order.
    let data = try JSONEncoder().encode(old)
    #expect(try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: data) == old)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["newSince"] = nil
    let saved = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(saved.newChapters == 1 && names([local, saved]) == ["local", "old"])
}

/// The Audiobooks page's sources (#10045): browsable audio sources only — a text source and a
/// searchable-only audio source stay out.
@Test func audioExplorableKeepsBrowsableAudioSources() {
    func source(_ key: String, type: Int, explore: Bool) -> NovelSource {
        NovelSource(object: ["bookSourceUrl": key, "bookSourceName": key, "bookSourceType": type,
                             "searchUrl": "https://example.com/search",
                             "exploreUrl": explore ? "https://example.com/explore" : ""])!
    }
    let sources = [source("audio", type: 1, explore: true), source("book", type: 0, explore: true),
                   source("audio-search-only", type: 1, explore: false)]
    #expect(NovelSource.audioExplorable(sources).map(\.key) == ["audio"])
}

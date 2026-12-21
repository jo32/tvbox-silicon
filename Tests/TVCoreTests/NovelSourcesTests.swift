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

    let matcher = NovelSearchMatcher(keyword: " \n ", dimension: .title, mode: .exact)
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

/// A Xiangse （香色闺阁） source file — alias wrapper, XPath rules with `||@js:` tails, a scripted
/// `requestInfo`, a `bookWorld` category — converts to a Legado source the novel engine can run.
@Test func xiangseSourceConverts() throws {
    let file = """
    {"示例站":{"sourceName":"示例站","sourceUrl":"https://books.example/","sourceType":"text","enable":1,"weight":"9999",
     "httpHeaders":{"User-Agent":"UA"},
     "searchBook":{"actionID":"searchBook","parserID":"DOM","responseFormatType":"html",
       "requestInfo":"@js:return {'url':config.host+'search?q='+encodeURIComponent(params.keyWord),'httpHeaders':config.httpHeaders};",
       "list":"//ul/li","bookName":"//a/text()||@js:return String(result||'').trim();","author":"//span/text()","detailUrl":"//a/@href"},
     "bookDetail":{"actionID":"bookDetail","parserID":"DOM","responseFormatType":"html","requestInfo":"%@result",
       "title":"//h1/text()","desc":"//div[@class='intro']/text()"},
     "chapterList":{"actionID":"chapterList","parserID":"DOM","responseFormatType":"html","requestInfo":"%@result",
       "list":"//div[@id='chapters']/a","title":"//text()","url":"//@href"},
     "chapterContent":{"actionID":"chapterContent","parserID":"DOM","responseFormatType":"html","requestInfo":"%@result",
       "content":"//div[@id='content']/text()"},
     "bookWorld":{"玄幻":{"actionID":"bookWorld","parserID":"DOM","responseFormatType":"html",
       "requestInfo":"@js:return config.host+'cat/'+params.pageIndex;",
       "list":"//ul/li","bookName":"//a/text()","detailUrl":"//a/@href"}}}}
    """
    let sources = try #require(NovelSource.list(from: Data(file.utf8)))
    #expect(sources.count == 1)
    #expect(sources[0].name == "示例站" && sources[0].searchable && sources[0].explorable && !sources[0].disabledByList)
    #expect(sources[0].group == "香色闺阁")
    let object = try #require(JSONSerialization.jsonObject(with: Data(sources[0].json.utf8)) as? [String: Any])
    #expect((object["searchUrl"] as? String)?.contains("__xsRequest") == true)
    #expect((object["jsLib"] as? String)?.contains("__xsReq_searchBook") == true)
    let ruleSearch = try #require(object["ruleSearch"] as? [String: Any])
    #expect(ruleSearch["bookList"] as? String == "//ul/li")
    #expect((ruleSearch["name"] as? String)?.contains("(function()") == true)
    #expect(((object["ruleToc"] as? [String: Any])?["chapterList"] as? String) == "//div[@id='chapters']/a")
    #expect(((object["ruleContent"] as? [String: Any])?["content"] as? String) == "//div[@id='content']/text()")
}

/// The same source as an `.xbs` file (XXTEA over the JSON) imports too.
@Test func xiangseXBSConverts() throws {
    let encoded = "MWr3cIdrakBrXsSciRCzVhU25SemAnT4I/DsV87qafNdAVKyp50erEj1OqCxZ775dai938qCWJGGISPj2WR+lWAqzFpc7Lvtaw9216DLBFHF3lm1IGXP+79u4P3lrrYyfYqkZ7CAlEFDSzHmhSLFZ+iSYnbJhQcqU2BtCUXuBe8T9WfxFyAxsWEa27tcWAieVgIjw4liiSRoJUZ/8DZDgF6lCcr5cHyXAxAZrti8MV/sOMkLm0RjujH8d8F0aTpzsYtNQPy4NjFatu3Dc61J6Vj8VfS55gYjUO1KPrCemOVycatcvEqAcV5qeR9MGpDDH6/Hp53h+lObVqDA5daAbx6L7eowsUIzm9GybSY5yGyf8rJrB1cHYstrOqUex0DaPaDDtVSBlWZ9OPRTlFYqWK4xE1HzayxluKY3eHMDJOZA2kKxhwi4z8CuNPFpY2325e78FZy7wv472aewd0wrY9gOKXQ+g7FM7sXQVOHTZR+zOdFsXeAW2D8BVGGJHzC3qqhEiEP8ek30/75Y++AUK+D7UF+lfnfzeSdPKKtJ9ACeDvG/Mf0fnlca5/N/VSv/oDp49hcDq8GfsuBR5OtYja3Ivo16dGBo7LLa9YEsJgYphvG4pxXFT/s7KWYPRsssfQLwNN99XCYlAdtPtdVfpkfMskGNb1ZIuLhOJMq+gLol61kEc9YSuGBYiMs1vhAfgYpQJjLzTM2kTT+yAy92lAdnQ1gbsPCG8VgrrfYKgQoVA8pXmqRqJfartbRNZHea1QZzPEn4HJ5ARhG1Imjb+VdLmr69jaWesM+1IfKhiNa38gH72VEk8hZ4LkIBn8cuhtsagCzpRxwcyegMXICSr6okmP3oui5e1+ejjD96KmHNeB64+7x2iGBzGZyoY9iRLAXnO9stzVydl76xnfJM2TKjQx9A4db/csmMFhzehJyJTBXlLF1NOISKzcgqhBjPNjLCJrJlXftDdGLrpyuIAgSwL70J6Ji7m8ZA/pscVz51Hx6NFbfT+L+ciuzKe793teFOQU4Sn2CTjwbapbK8eZFVWV0JIRD4W6s0Zqg5WX/GlD0qLHIVk76XAiKs9fAlYK6MaQkom/OHZSqF8rGF4xwDi+TS7rcNsU//AQXOnC/Py2IORZg0kES85Qyt/usfT6wCK85NUK9dXNx+YnAP/lBBkoX64G2oq1+ALVCCm9Mw9cV1uMC9XsCaNpzwYIGdnyGnCSwD1yMYPZiab9DoZHG00qWgqFe3UIv3URT79+uCdqzGMM9v7GjE0/eMh1964LLCNXruRMeOtYMHuhlGJM2hJ7wjUreXL5fAn/FNEuy2tbReDqdnMgL7m3pPeCyeR+Hov7EscYq0jXs9H7N1RGByvPzNLhykzo8GzUGh7LMJKeIAVdvD8uwu4/qcEbtveXZBg4+OZmzY9qrwAqWre0gr+FVoO6lStzZx5IYcWRcnt0QXRLqNKWY1WZGRL+1+zDS+RRFpsK0dZVIjG1Y+TNvABpB2ir5QUNdGTT5FvSiFIV8HCEIkoH4UuSHPgey9wfg0Tb9qOgDJqcuu+ZiHHiYpUx4RJpL8OH+PV5nXiKRa/eoSUIikafJz94UTUEG9t8jDBmhF2vXgzvIXpxHVP95ouMFcfBueKxlHxncOTd4="
    let data = try #require(Data(base64Encoded: encoded))
    #expect(NovelSource.list(from: data)?.map(\.name) == ["示例站"])
}

/// A Xiangse source that cannot convert (a JS parser) is refused with its reason, not imported broken;
/// a Legado subscription source, which also carries `sourceUrl`, is not mistaken for one.
@Test func xiangseUnsupportedSaysWhy() {
    let file = """
    {"示例站":{"sourceName":"示例站","sourceUrl":"https://books.example/","sourceType":"text",
     "searchBook":{"actionID":"searchBook","parserID":"JS","requestInfo":"%@result","list":"//ul/li"},
     "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
     "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}}}
    """
    #expect(NovelSource.list(from: Data(file.utf8)) == nil)
    #expect(XiangseSources.failures(from: Data(file.utf8)).first?.contains("JS parser") == true)
    #expect(XiangseSources.failures(from: Data(#"{"sourceUrl":"https://a","sourceName":"x","ruleArticles":"a"}"#.utf8)).isEmpty)
}

/// A Xiangse file where one entry converts and another doesn't: the good one imports and the failure
/// is named on the list, not dropped silently. Refreshing that list with another partial file keeps
/// the previous copy instead of replacing it with the incomplete conversion.
@Test func xiangsePartialImportNamesFailuresAndRefreshKeepsPrevious() throws {
    func file(good: String) -> Data {
        Data("""
        {"\(good)":{"sourceName":"\(good)","sourceUrl":"https://\(good).example/","sourceType":"text",
         "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
         "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}},
         "坏站":{"sourceName":"坏站","sourceUrl":"https://bad.example/","sourceType":"text",
         "searchBook":{"actionID":"searchBook","parserID":"JS","requestInfo":"%@result","list":"//ul/li"},
         "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a"},
         "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}}}
        """.utf8)
    }
    #expect(XiangseSources.failures(from: file(good: "好站")).count == 1)
    #expect(XiangseSources.failures(from: file(good: "好站")).first?.contains("坏站") == true)
    let root = FileManager.default.temporaryDirectory.appending(path: "novel-xiangse-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = NovelSources(root: root)
    let address = URL(string: "https://lists.example/xiangse.json")!
    let list = try store.add(address, data: file(good: "好站"))
    #expect(list.count == 1 && list.failures?.count == 1)
    #expect(store.sources(in: address).map(\.name) == ["好站"])
    let saved = try Data(contentsOf: store.file(address))
    #expect(throws: (any Error).self) { try store.add(address, data: file(good: "新站")) }
    #expect(store.sources(in: address).map(\.name) == ["好站"])
    #expect(store.lists.first?.count == 1)
    #expect(try Data(contentsOf: store.file(address)) == saved)
}

/// A malformed sibling of a converting Xiangse entry is named by alias or array index, never dropped
/// silently; a file of nothing but malformed Xiangse entries still says why, while other formats
/// (a subscription source, a Legado source whose `ruleToc` holds a `chapterList` string) are not
/// mistaken for Xiangse at all.
@Test func xiangseMalformedSiblingsAreNamed() {
    let good = """
    {"sourceName":"好站","sourceUrl":"https://good.example/","sourceType":"text",
     "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
     "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}}
    """
    let noURL = """
    {"sourceName":"坏站","sourceType":"text",
     "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
     "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}}
    """
    let wrapped = Data("{\"好站\":\(good),\"坏站\":\(noURL),\"杂项\":\"x\"}".utf8)
    #expect(NovelSource.list(from: wrapped)?.map(\.name) == ["好站"])
    let wrappedFailures = XiangseSources.failures(from: wrapped)
    #expect(wrappedFailures.count == 2)
    #expect(wrappedFailures.contains { $0.contains("坏站") && $0.contains("sourceUrl") })
    #expect(wrappedFailures.contains { $0.contains("杂项") })

    let array = Data("[\(good),\(noURL),\"junk\",42,{\"sourceName\":\"空站\"}]".utf8)
    #expect(NovelSource.list(from: array)?.map(\.name) == ["好站"])
    let arrayFailures = XiangseSources.failures(from: array)
    #expect(arrayFailures.count == 4)
    #expect(arrayFailures.contains { $0.contains("坏站") && $0.contains("sourceUrl") })
    #expect(arrayFailures.contains { $0.hasPrefix("[2]:") })
    #expect(arrayFailures.contains { $0.hasPrefix("[3]:") })
    #expect(arrayFailures.contains { $0.contains("空站") })

    let allBad = Data("{\"坏站\":\(noURL)}".utf8)
    #expect(NovelSource.list(from: allBad) == nil)
    #expect(XiangseSources.failures(from: allBad).first?.contains("sourceUrl") == true)
    #expect(XiangseSources.failures(from: Data(#"[{"sourceName":"订阅","sourceUrl":"https://a","ruleArticles":"a"}]"#.utf8)).isEmpty)
    #expect(XiangseSources.failures(from: Data(#"[{"bookSourceUrl":"https://a","bookSourceName":"A","searchUrl":"/s","ruleToc":{"chapterList":"//a","chapterName":"//text()","chapterUrl":"//@href"}}]"#.utf8)).isEmpty)
}

/// A chapter list or chapter text without usable rules is refused with the rule named, and a
/// `lastModifyTime` that is non-finite or would overflow milliseconds is left out, not trapped on.
@Test func xiangseRulesAndModifyTimeAreValidated() throws {
    func file(chapterList: String, chapterContent: String, modified: String = "\"1700000000\"") -> Data {
        Data("""
        {"示例站":{"sourceName":"示例站","sourceUrl":"https://books.example/","sourceType":"text","lastModifyTime":\(modified),
         "chapterList":\(chapterList),"chapterContent":\(chapterContent)}}
        """.utf8)
    }
    let list = #"{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"}"#
    let content = #"{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}"#
    #expect(XiangseSources.failures(from: file(chapterList: #"{"actionID":"chapterList","parserID":"DOM","title":"//text()","url":"//@href"}"#, chapterContent: content))
        .first?.contains("chapterList has no list rule") == true)
    #expect(XiangseSources.failures(from: file(chapterList: #"{"actionID":"chapterList","parserID":"DOM","list":"//a","url":"//@href"}"#, chapterContent: content))
        .first?.contains("chapterList has no title rule") == true)
    #expect(XiangseSources.failures(from: file(chapterList: #"{"actionID":"chapterList","parserID":"DOM","list":"//a","title":"//text()"}"#, chapterContent: content))
        .first?.contains("chapterList has no url rule") == true)
    #expect(XiangseSources.failures(from: file(chapterList: list, chapterContent: #"{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result"}"#))
        .first?.contains("chapterContent has no content rule") == true)
    #expect(XiangseSources.failures(from: file(chapterList: "\"//a\"", chapterContent: content))
        .first?.contains("chapterList is not an action object") == true)

    for modified in ["\"inf\"", "\"-inf\"", "\"nan\"", "\"1e30\"", "\"-5\"", "1e30"] {
        let sources = try #require(NovelSource.list(from: file(chapterList: list, chapterContent: content, modified: modified)))
        let object = try #require(JSONSerialization.jsonObject(with: Data(sources[0].json.utf8)) as? [String: Any])
        #expect(object["lastUpdateTime"] == nil)
    }
    let sources = try #require(NovelSource.list(from: file(chapterList: list, chapterContent: content)))
    let object = try #require(JSONSerialization.jsonObject(with: Data(sources[0].json.utf8)) as? [String: Any])
    #expect((object["lastUpdateTime"] as? NSNumber)?.int64Value == 1_700_000_000_000)
}

/// A partial replacement is refused before writing: the saved file and the saved list are byte for
/// byte what they were. A list synced from another device is the exception only for the very
/// partial file it already describes; a synced complete list keeps its previous state too.
@Test func xiangsePartialReplacementLeavesBytesUnchanged() throws {
    func file(good: String) -> Data {
        Data("""
        {"\(good)":{"sourceName":"\(good)","sourceUrl":"https://\(good).example/","sourceType":"text",
         "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
         "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}},
         "坏站":{"sourceName":"坏站","sourceType":"text",
         "chapterList":{"actionID":"chapterList","parserID":"DOM","requestInfo":"%@result","list":"//a","title":"//text()","url":"//@href"},
         "chapterContent":{"actionID":"chapterContent","parserID":"DOM","requestInfo":"%@result","content":"//div"}}}
        """.utf8)
    }
    let address = URL(string: "https://lists.example/xiangse.json")!
    func store(synced: NovelSourceList?) throws -> (NovelSources, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "novel-xiangse-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let synced {
            try JSONEncoder().encode([synced]).write(to: root.appendingPathComponent("lists.json"))
        }
        return (NovelSources(root: root), root)
    }

    let (saved, savedRoot) = try store(synced: nil)
    defer { try? FileManager.default.removeItem(at: savedRoot) }
    let added = try saved.add(address, data: file(good: "好站"))
    let savedFile = try Data(contentsOf: saved.file(address))
    let savedLists = try Data(contentsOf: savedRoot.appendingPathComponent("lists.json"))
    #expect(throws: (any Error).self) { try saved.add(address, data: file(good: "新站")) }
    #expect(try Data(contentsOf: saved.file(address)) == savedFile)
    #expect(try Data(contentsOf: savedRoot.appendingPathComponent("lists.json")) == savedLists)
    #expect(saved.lists == [added])
    #expect(saved.sources(in: address).map(\.name) == ["好站"])

    // Synced partial list, file never arrived: the same partial file fills it in, failures kept.
    let failures = XiangseSources.failures(from: file(good: "好站"))
    let (syncedPartial, partialRoot) = try store(synced: NovelSourceList(address: address, count: 1, updated: Date(), failures: failures))
    defer { try? FileManager.default.removeItem(at: partialRoot) }
    let filled = try syncedPartial.add(address, data: file(good: "好站"))
    #expect(filled.count == 1 && filled.failures == failures)
    #expect(syncedPartial.sources(in: address).map(\.name) == ["好站"])

    // Synced complete list, file never arrived: a partial download replaces nothing and writes nothing.
    let complete = NovelSourceList(address: address, count: 2, updated: Date())
    let (syncedComplete, completeRoot) = try store(synced: complete)
    defer { try? FileManager.default.removeItem(at: completeRoot) }
    let completeLists = try Data(contentsOf: completeRoot.appendingPathComponent("lists.json"))
    #expect(throws: (any Error).self) { try syncedComplete.add(address, data: file(good: "好站")) }
    #expect(!FileManager.default.fileExists(atPath: syncedComplete.file(address).path))
    #expect(try Data(contentsOf: completeRoot.appendingPathComponent("lists.json")) == completeLists)
    #expect(syncedComplete.lists == [complete])
}

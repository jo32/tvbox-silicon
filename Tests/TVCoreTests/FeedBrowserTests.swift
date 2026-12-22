import Foundation
import Testing
@testable import TVCore

private let archive = #"""
// @feed
const post = n => ({ id: String(n), title: `Post ${n}`, url: `/post/${n}` });
const page = (first, count) => Array.from({ length: count }, (_, i) => post(first + i));
export default {
    async init(ext) {},
    async home() {
        return JSON.stringify({
            title: 'Archive', home_page_url: 'https://news.example.com/', items: page(1, 3), pagecount: 1000000,
            class: [{ type_id: 'tech', type_name: 'Tech' }, { type_id: 'world', type_name: 'World' }],
            filters: { tech: [{ key: 'year', name: 'Year', value: [{ n: '2026', v: '2026' }, { n: '2025', v: '2025' }] }] },
        });
    },
    async category(tid, pg, filter, extend) {
        const label = [tid || 'latest', pg, extend.year || '-'].join('/');
        return JSON.stringify({ items: [{ ...post(Number(pg) * 100), title: label }], pagecount: 1000000 });
    },
    async search(wd, quick, pg) { return JSON.stringify({ items: [{ id: 's' + pg, title: `${wd} ${pg}` }], pagecount: 2 }); },
};
"""#

/// A script's categories, filters, pages and search are a video source's own calls and answers, run here on QuickJS.
@Test func feedScriptsPageCategoriesAndSearch() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feed-browser-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let address = URL(string: "https://scripts.example/archive.js")!
    let session = try await ScriptSession.start(api: address.absoluteString, key: "archive", ext: "", profile: folder.appendingPathComponent("profile"),
                                                label: "archive", source: archive)
    defer { session.close() }
    func answer(_ params: [String: String]) async throws -> [String: JSONValue] {
        let text = try #require(try await session.call(params)["result"]?.string)
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }
    let document = try FeedScript.document(try await answer([:]), base: address)
    #expect(document.pages == 1_000_000)
    let categories = FeedScript.categories(menu: document.menu, origin: address)
    #expect(categories.map(\.name) == ["Tech", "World"])
    #expect(categories[0].filters.first?.options.map(\.value) == ["", "2026", "2025"])

    func titles(_ request: FeedBrowser.Request, _ page: Int) async throws -> [String] {
        let page = try #require(try FeedScript.page(try await answer(FeedScript.parameters(request, page: page)), site: document.link!))
        #expect(page.pages > 1)
        return page.items.map(\.title)
    }
    #expect(try await titles(.latest, 40_000) == ["latest/40000/-"])
    #expect(try await titles(.category("tech", filters: ["year": "2025"]), 2) == ["tech/2/2025"])
    #expect(try await titles(.category("world", filters: ["year": ""]), 1) == ["world/1/-"])
    #expect(try await titles(.search("swift"), 2) == ["swift 2"])
    // A script without a search answers with no items; one that reports a problem says so.
    #expect(try FeedScript.page(["list": .array([])], site: address) == nil)
    #expect(throws: TVError.self) { try FeedScript.page(["msg": .string("Sign in")], site: address) }
    // Categories alone are a feed too.
    #expect(try FeedScript.document(["class": .array([.object(["type_id": .string("a")])])], base: address).items.isEmpty)
}

@MainActor private func library(_ pages: Int?, saved: ClosedRange<Int> = 1...3) -> (FeedLibrary, FeedSubscription, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FeedBrowserTests-\(UUID().uuidString)", isDirectory: true)
    let library = FeedLibrary(root: root)
    let feed = library.add(URL(string: "https://scripts.example/archive.js")!,
                           document: FeedDocument(title: "Archive", items: saved.map { .init(id: "\($0)", title: "Post \($0)") }, isScript: true, pages: pages))
    return (library, feed, root)
}

private func items(_ range: ClosedRange<Int>) -> [FeedDocument.Item] {
    range.map { .init(id: "\($0)", title: "Post \($0)", content: "<p>Text \($0)</p>") }
}

/// Older pages follow the saved articles without a limit; pages the saved ones cover are passed over, and an article
/// from any page opens and can be marked read.
@MainActor @Test func feedPagesFollowTheSavedArticles() async throws {
    let (library, feed, root) = library(1_000_000, saved: 1...9)
    defer { try? FileManager.default.removeItem(at: root) }
    let browser = FeedBrowser(library: library) { _, _, page in .init(items: items((page - 1) * 3 + 1...page * 3), pages: 1_000_000) }
    let shown = Set(library.articles(in: feed.address).map(\.id))
    browser.reset(to: feed)
    #expect(browser.hasMore)
    await browser.loadMore(excluding: shown)
    #expect(browser.articles.map(\.item.id) == ["10", "11", "12"])
    #expect(browser.articles.allSatisfy { $0.item.content == nil })
    for _ in 0..<200 { await browser.loadMore(excluding: shown) }
    #expect(browser.articles.count == 603)
    #expect(browser.hasMore)
    // Nothing of it is saved, and only the latest texts are held.
    #expect(library.articles(in: feed.address).count == 9)
    #expect(library.item("612", in: feed.address)?.paragraphs == ["Text 612"])
    #expect(library.item("10", in: feed.address) == nil)
    library.setRead(true, feed: feed.address, items: ["611", "612"])
    #expect(library.visit(items(610...612), in: feed.address).map(\.read) == [false, true, true])
}

/// A script that ignores the page number, or has no more, ends the list; a failed page can be tried again.
@MainActor @Test func feedPagesEndAndRetry() async {
    let (library, feed, root) = library(99)
    defer { try? FileManager.default.removeItem(at: root) }
    let repeating = FeedBrowser(library: library) { _, _, _ in .init(items: items(1...3), pages: 99) }
    repeating.reset(to: feed)
    await repeating.loadMore(excluding: Set(library.articles(in: feed.address).map(\.id)))
    #expect(repeating.articles.isEmpty)
    #expect(!repeating.hasMore)

    let failing = FeedBrowser(library: library) { _, _, page in throw TVError.unsupported("down") }
    failing.reset(to: feed)
    await failing.loadMore()
    #expect(failing.moreError == "down")
    #expect(failing.hasMore)
    await failing.load(.category("tech", filters: [:]), in: [feed])
    #expect(failing.error == "down")
    #expect(failing.loaded && !failing.busy)

    // A feed that is no script, or says nothing of pages, has one.
    failing.reset(to: FeedSubscription(address: feed.address, title: "RSS"))
    #expect(!failing.hasMore)
}

/// Search finds saved articles by title, author and summary, and asks every script; one that fails doesn't hide another's.
@MainActor @Test func feedSearchAsksSavedArticlesAndScripts() async {
    let (library, first, root) = library(nil)
    defer { try? FileManager.default.removeItem(at: root) }
    let second = library.add(URL(string: "https://scripts.example/other.py")!,
                             document: FeedDocument(title: "Other", items: [.init(id: "a", title: "Café news", author: "Desk", summary: "About tea")], isScript: true))
    let all: Set<URL> = [first.address, second.address]
    #expect(library.search("cafe", among: all, limit: 10).map(\.item.id) == ["a"])
    #expect(library.search("tea", among: all, limit: 10).count == 1)
    #expect(library.search("post", among: all, limit: 2).count == 2)
    #expect(library.search("cafe", among: [first.address], limit: 10).isEmpty)

    let failingFeed = first.address
    let browser = FeedBrowser(library: library) { _, feed, page in
        if feed.address == failingFeed { throw TVError.unsupported("down") }
        return .init(items: items(page * 10...page * 10), pages: 2)
    }
    await browser.load(.search("x"), in: [first, second, FeedSubscription(address: URL(string: "https://rss.example/feed")!, title: "RSS")])
    #expect(browser.error == nil)
    #expect(browser.articles.map(\.item.id) == ["10"])
    await browser.loadMore()
    #expect(browser.articles.map(\.item.id) == ["10", "20"])
    #expect(!browser.hasMore)
}

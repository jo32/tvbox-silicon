import Foundation
import Testing
@testable import TVCore

private let feedSpider = #"""
// Example News
// @feed
export default {
    async init(ext) {},
    async home() {
        return JSON.stringify({
            title: 'Example News', home_page_url: 'https://news.example.com/', description: 'All the news',
            items: [
                { id: 7, title: 'Seven &amp; more', url: '/post/7', summary: '<p>Short.</p>', image: '/7.jpg', date_published: '2026-12-22T08:00:00Z', authors: [{ name: 'Desk' }] },
                { url: 'https://news.example.com/post/6', title: 'Six', content_text: 'a < b\n\nSecond', date_published: 1797840000 },
                { url: 'https://news.example.com/post/6', title: 'Six again' },
                'not an item',
            ],
        });
    },
    async detail(id) { return JSON.stringify({ content_html: `<p>Text of ${id}.</p><p>End.</p>` }); },
};
"""#

/// The mark alone tells a feed script from a video source, and its comment form names the language.
@Test func feedScriptsAreRecognisedByTheirMark() throws {
    let plain = URL(string: "https://scripts.example/news")!
    #expect(FeedScript(Data(feedSpider.utf8), origin: plain)?.site.runtime == .javascript)
    #expect(FeedScript(Data("import json\r\n# @feed\r\nclass Spider: pass".utf8), origin: plain)?.site.runtime == .python)
    #expect(FeedScript(Data("/**\n * @feed\n */\nexport default {}".utf8), origin: URL(string: "https://scripts.example/news.js")!)?.site.runtime == .javascript)
    // No mark, or the word inside other text: a video source, as before.
    #expect(FeedScript(Data("export default { home() {}, detail() {} }".utf8), origin: plain) == nil)
    #expect(FeedScript(Data("// @feeds of the site\nconst a = '@feed';".utf8), origin: plain) == nil)
    #expect(FeedScript(Data("<rss><channel/></rss>".utf8), origin: plain) == nil)
    // A page that shows a feed script, such as the authors' guide on GitHub, isn't one.
    #expect(FeedScript(Data("\n<!DOCTYPE html><pre>\n# @feed\nimport json\n</pre>".utf8), origin: plain) == nil)
    #expect(FeedScript(Data("# Feed scripts\n\n```python\n# @feed\nimport json\n```".utf8), origin: plain) == nil)
}

/// A private script is opened to find the mark.
@Test func privateFeedScriptsAreRecognised() throws {
    let sealed = try PrivateScript.seal(feedSpider, language: .javascript, keyID: "dev")
    #expect(FeedScript(Data(sealed.utf8), origin: URL(string: "https://scripts.example/news.yxjs")!)?.site.runtime == .javascript)
    let video = try PrivateScript.seal("export default { home() {} }", language: .javascript, keyID: "dev")
    #expect(FeedScript(Data(video.utf8), origin: URL(string: "https://scripts.example/news.yxjs")!) == nil)
}

/// The script's own answers, run on QuickJS, as the RSS section keeps them.
@Test func feedScriptAnswersBecomeArticles() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feed-script-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let address = URL(string: "https://scripts.example/news.js")!
    let session = try await ScriptSession.start(api: address.absoluteString, key: "news", ext: "", profile: folder.appendingPathComponent("profile"),
                                                label: "news", source: feedSpider)
    defer { session.close() }
    func answer(_ params: [String: String]) async throws -> [String: JSONValue] {
        let envelope = try await session.call(params)
        let text = try #require(envelope["result"]?.string, "\(envelope)")
        return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }
    let document = try FeedScript.document(try await answer([:]), base: address)
    #expect(document.title == "Example News")
    #expect(document.isScript == true)
    #expect(document.items.map(\.id) == ["7", "https://news.example.com/post/6"])
    let first = document.items[0]
    #expect(first.title == "Seven & more")
    #expect(first.link?.absoluteString == "https://news.example.com/post/7")
    #expect(first.image?.absoluteString == "https://news.example.com/7.jpg")
    #expect(first.summary == "Short.")
    #expect(first.author == "Desk")
    #expect(first.content == nil)
    #expect(first.published == ISO8601DateFormatter().date(from: "2026-12-22T08:00:00Z"))
    #expect(document.items[1].paragraphs == ["a < b", "Second"])
    #expect(document.items[1].published == Date(timeIntervalSince1970: 1_797_840_000))
    #expect(FeedScript.content(try await answer(["ac": "detail", "ids": "7"])) == "<p>Text of 7.</p><p>End.</p>")
}

@Test func feedScriptWithoutItemsSaysWhy() {
    let base = URL(string: "https://scripts.example/news.js")!
    #expect(throws: TVError.self) { try FeedScript.document(["list": .array([])], base: base) }
    do { _ = try FeedScript.document(["msg": .string("Sign in first")], base: base); Issue.record("no error") }
    catch { #expect(error.localizedDescription.contains("Sign in first")) }
}

/// The text fetched for an opened article stays when the feed lists it again without one.
@Test func feedLibraryKeepsFetchedText() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("FeedScriptTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = FeedLibrary(root: root)
    let address = URL(string: "https://scripts.example/news.js")!
    let document = FeedDocument(title: "News", items: [.init(id: "7", title: "Seven", summary: "Short.")], isScript: true)
    #expect(library.add(address, document: document).isScript == true)
    library.keep("<p>Whole.</p>", of: "7", in: address)
    library.add(address, document: document)
    #expect(library.item("7", in: address)?.paragraphs == ["Whole."])
    #expect(FeedLibrary(root: root).subscription(address)?.isScript == true)
}

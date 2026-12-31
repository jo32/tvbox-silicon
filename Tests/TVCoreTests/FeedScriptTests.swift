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

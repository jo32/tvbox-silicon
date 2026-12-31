import Foundation
import Testing
@testable import TVCore

/// A Tachiyomi/Mihon extension source's answers, mapped onto the comic models: the host's
/// `info` filters and preferences, a paged list, details with chapters turned oldest first,
/// and a chapter's pages. Written against the `tachiyomi` call shapes, not run against a
/// live extension.
@Suite struct TachiyomiSourceTests {
    private func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func mapsDetailsOldestFirst() throws {
        let value = try json("""
        {"comic":{"id":"/manga/a","url":"/manga/a","title":"A","cover":"https://example.com/a.jpg"},
         "description":"About A","author":"Ann","artist":"Ann","status":"Ongoing",
         "genre":["Action","Drama"],"cover":"https://example.com/big.jpg",
         "chapters":[{"id":"/c/2","url":"/c/2","name":"Chapter 2","number":2,"scanlator":"Team","date":1766000000000},
                     {"id":"/c/1","url":"/c/1","name":"","number":1,"date":0}]}
        """)
        let details = try TachiyomiSource.details(value, id: "/manga/a", source: "pkg#1")
        #expect(details.comic.title == "A")
        #expect(details.comic.cover == "https://example.com/big.jpg")
        #expect(details.comic.tags == ["Action", "Drama"])
        // The artist is the author, so she is named once.
        #expect(details.tags.count == 3)
        #expect(details.chapters.map(\.id) == ["/c/1", "/c/2"])
        #expect(details.chapters[1].title.hasSuffix("Team"))
        #expect(!details.isSingle)
        // Upload dates by chapter (none for an unknown 0), and the newest one's day as the update time.
        #expect(details.chapterDates["/c/2"] == Date(timeIntervalSince1970: 1_766_000_000))
        #expect(details.chapterDates["/c/1"] == nil)
        #expect(details.updateTime == MangaDetails.dayText(Date(timeIntervalSince1970: 1_766_000_000)))
    }

    @Test func mapsPagesAndHeaders() throws {
        let value = try json("""
        {"pages":[{"url":"/p/1","imageUrl":"https://example.com/1.jpg"},
                  {"url":"/p/2","imageUrl":"https://example.com/2.jpg"}]}
        """)
        let read = TachiyomiSource.pages(value)
        #expect(read.images == ["https://example.com/1.jpg", "https://example.com/2.jpg"] && read.unresolved == 0)
        let headers = TachiyomiSource.headers(try json("{\"headers\":{\"Referer\":\"https://example.com/\"}}"))
        #expect(headers == ["Referer": "https://example.com/"])
    }

}

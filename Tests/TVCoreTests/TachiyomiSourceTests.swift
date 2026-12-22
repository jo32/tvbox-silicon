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

    private var infoValue: [String: Any] {
        get throws {
            try json("""
            {"id":"123","name":"A","lang":"en","baseUrl":"https://example.com",
             "packageName":"eu.kanade.tachiyomi.extension.en.a","supportsLatest":true,
             "filters":[
               {"type":"text","label":"Author","choices":[],"default":""},
               {"type":"select","label":"Sort","choices":[{"value":"0","text":"Popular"},{"value":"1","text":"New"}],"default":"1"},
               {"type":"group","label":"Genre","childType":"checkbox",
                "choices":[{"value":"0","text":"Action"},{"value":"1","text":"Drama"}],"default":"[\\"1\\"]"}],
             "settings":[
               {"key":"pref_a","title":"A switch","type":"switch","options":[],"default":"true"},
               {"key":"pref_b","title":"A choice","type":"select",
                "options":[{"value":"x","text":"X"},{"value":"y","text":"Y"}],"default":"y"}]}
            """)
        }
    }

    @Test func mapsInfo() throws {
        let info = try #require(TachiyomiSource.info(try infoValue))
        #expect(info.key == "eu.kanade.tachiyomi.extension.en.a#123")
        let sourceInfo = TachiyomiSource.sourceInfo(info, key: info.key, version: "1.0.0")
        #expect(sourceInfo.explore.count == 2)
        #expect(sourceInfo.hasImageConfig && sourceInfo.hasThumbnailConfig)
        #expect(sourceInfo.canSearch && sourceInfo.hasCategoryComics)
        // The text filter is not shown; the select and the checkbox group are.
        #expect(sourceInfo.searchOptions.count == 2)
        #expect(sourceInfo.searchOptions[0].defaultOptionValue == "1")
        #expect(sourceInfo.searchOptions[1].isMultiSelect)
        #expect(sourceInfo.searchOptions[1].defaultValues == ["1"])
        #expect(sourceInfo.settings.count == 2)
        #expect(sourceInfo.settings[0].type == "switch")
        #expect(sourceInfo.settings[1].options == ["x", "y"])
    }

    @Test func filterStatesKeepUnshownDefaults() throws {
        let info = try #require(TachiyomiSource.info(try infoValue))
        // Picks line up with the shown filters; the text filter keeps its starting state.
        #expect(TachiyomiSource.filterStates(info, picks: ["0", "[\"0\",\"1\"]"]) == "[\"\",\"0\",\"[\\\"0\\\",\\\"1\\\"]\"]")
        #expect(TachiyomiSource.filterStates(info, picks: [nil, nil]) == "[\"\",\"1\",\"[\\\"1\\\"]\"]")
        #expect(TachiyomiSource.isDefault(info, picks: ["1", "[\"1\"]"]))
        #expect(!TachiyomiSource.isDefault(info, picks: ["0", "[\"1\"]"]))
    }

    @Test func mapsPageWithMemoIdentity() throws {
        let value = try json("""
        {"comics":[{"id":"/manga/a","url":"/manga/a","title":"A","cover":"https://example.com/a.jpg","memo":"{\\"k\\":1}"},
                   {"id":"/manga/b","url":"/manga/b","title":"B","cover":""}],
         "hasNext":true}
        """)
        let page = TachiyomiSource.page(value, source: "pkg#1", requested: 2)
        #expect(page.comics.count == 2)
        #expect(page.comics[0].id == "/manga/a\n{\"k\":1}")
        #expect(page.comics[0].sourceKey == "pkg#1")
        #expect(page.next == .page(3))
        let parts = TachiyomiSource.identityParts(page.comics[0].id)
        #expect(parts.url == "/manga/a" && parts.memo == "{\"k\":1}")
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

    @Test func unresolvedPagesAreCounted() throws {
        // A page with no imageUrl yet is left out and counted, so the short list isn't kept as the chapter's pages.
        let value = try json("""
        {"pages":[{"url":"/p/1","imageUrl":"https://example.com/1.jpg"},
                  {"url":"/p/2","imageUrl":""},{"url":"/p/3"}]}
        """)
        let read = TachiyomiSource.pages(value)
        #expect(read.images == ["https://example.com/1.jpg"] && read.unresolved == 2)
    }

    @Test func rejectsInfoWithoutPackage() throws {
        #expect(TachiyomiSource.info(try json("{\"id\":\"1\",\"name\":\"A\"}")) == nil)
        let listed = TachiyomiSource.infos(try json("{\"sources\":[{\"id\":\"1\",\"packageName\":\"p\"}]}"))
        #expect(listed.count == 1)
        #expect(listed[0].key == "p#1")
    }
}

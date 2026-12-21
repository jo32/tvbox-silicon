import Foundation
import Testing
@testable import TVCore

/// A Komga server's answers, in the shapes its REST API documents, mapped onto the
/// comic models: libraries, a page of series, a series' books as chapters, page
/// addresses, and the account headers covers and pages load with.
private let server = KomgaSource.Server(address: URL(string: "https://komga.example.com:25600/komga")!,
                                        username: "reader", secret: "pw")

private func json(_ text: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(text.utf8))
}

@Test func komgaHeadersUseBasicOrAPIKey() {
    #expect(server.headers == ["Authorization": "Basic " + Data("reader:pw".utf8).base64EncodedString()])
    let keyed = KomgaSource.Server(address: server.address, username: "", secret: "key-1")
    #expect(keyed.headers == ["X-API-Key": "key-1"])
    let open = KomgaSource.Server(address: server.address, username: "", secret: "")
    #expect(open.headers.isEmpty)
    // A reverse proxy's path prefix stays in front of the API.
    #expect(server.url("/api/v1/libraries")?.absoluteString
            == "https://komga.example.com:25600/komga/api/v1/libraries")
}

@Test func komgaLibrariesAndSeriesPage() throws {
    let libraries = KomgaSource.libraries(from: try json("""
        [{"id":"lib-1","name":"Manga"},{"id":"lib-2","name":"Comics"},{"name":"No id"}]
        """))
    #expect(libraries.map(\.id) == ["lib-1", "lib-2"])
    #expect(libraries.map(\.name) == ["Manga", "Comics"])

    let page = KomgaSource.seriesPage(from: try json("""
        {"content":[
          {"id":"s1","name":"Folder Name","booksCount":12,
           "metadata":{"title":"Series One","summary":"About it.","status":"ONGOING","genres":["Action"]},
           "booksMetadata":{"authors":[{"name":"Ann Author","role":"writer"}]}},
          {"id":"s2","name":"Second","booksCount":1,"metadata":{}}],
         "totalPages":3,"number":0,"last":false}
        """), server: server, source: "komga-x", requested: 1)
    #expect(page.comics.map(\.id) == ["s1", "s2"])
    #expect(page.comics.first?.title == "Series One")
    #expect(page.comics.first?.subtitle == "Ann Author")
    #expect(page.comics.first?.tags == ["Action"])
    #expect(page.comics.first?.cover == "https://komga.example.com:25600/komga/api/v1/series/s1/thumbnail")
    #expect(page.comics.last?.title == "Second")
    #expect(page.next == .page(2))

    let end = KomgaSource.seriesPage(from: try json("""
        {"content":[],"totalPages":3,"number":2,"last":true}
        """), server: server, source: "komga-x", requested: 3)
    #expect(end.comics.isEmpty)
    #expect(end.next == nil)
}

@Test func komgaDetailsBooksAsChapters() throws {
    let details = try KomgaSource.details(
        series: try json("""
            {"id":"s1","name":"Series One","booksCount":2,
             "metadata":{"title":"Series One","summary":"About it.","status":"ONGOING","genres":["Action"]},
             "booksMetadata":{"authors":[{"name":"Ann Author","role":"writer"}]}}
            """),
        books: try json("""
            {"content":[
              {"id":"b1","seriesId":"s1","name":"Series One 01",
               "metadata":{"title":"Chapter 1","number":"1"},"media":{"pagesCount":20},
               "readProgress":{"page":5,"completed":false}},
              {"id":"b2","seriesId":"s1","name":"Series One 02",
               "metadata":{"number":"2"},"media":{"pagesCount":18}}],
             "totalPages":1,"number":0,"last":true}
            """),
        server: server, id: "s1", source: "komga-x")
    #expect(details.comic.title == "Series One")
    #expect(details.chapters.map(\.id) == ["b1", "b2"])
    #expect(details.chapters.map(\.title) == ["Chapter 1", "Series One 02"])
    #expect(details.tags.first?.values == ["Ann Author"])
}

@Test func komgaPageAddressesInOrder() throws {
    let pages = KomgaSource.pages(from: try json("""
        [{"number":2,"fileName":"002.jpg","mediaType":"image/jpeg","width":800,"height":1200},
         {"number":1,"fileName":"001.jpg","mediaType":"image/jpeg","width":800,"height":1200},
         {"number":3,"fileName":"003.png","mediaType":"image/png","width":800,"height":1200}]
        """), server: server, book: "b1")
    #expect(pages == ["https://komga.example.com:25600/komga/api/v1/books/b1/pages/1",
                      "https://komga.example.com:25600/komga/api/v1/books/b1/pages/2",
                      "https://komga.example.com:25600/komga/api/v1/books/b1/pages/3"])
}

@Test func komgaSourceInfoNamesLibraries() {
    let installed = MangaInstalledSource(key: "komga-x", name: "Home Komga", version: "",
                                         origin: server.address, installed: Date(),
                                         revision: "r", kind: "komga")
    let info = KomgaSource.sourceInfo(installed, libraries: [(id: "lib-1", name: "Manga")])
    #expect(info.canSearch)
    #expect(info.explore.count == 1)
    #expect(info.categoryParts.first?.categories == ["Manga"])
    #expect(info.categoryParts.first?.params == ["lib-1"])
    #expect(info.hasImageConfig && info.hasThumbnailConfig)
    // The same address always names the same source, so re-adding updates its account.
    #expect(KomgaSource.key(for: server.address) == KomgaSource.key(for: server.address))
    #expect(KomgaSource.key(for: server.address).hasPrefix("komga-"))
}

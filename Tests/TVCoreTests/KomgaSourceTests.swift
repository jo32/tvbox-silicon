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
    #expect(server.headers(for: server.address) == ["Authorization": "Basic " + Data("reader:pw".utf8).base64EncodedString()])
    let keyed = KomgaSource.Server(address: server.address, username: "", secret: "key-1")
    #expect(keyed.headers(for: server.address) == ["X-API-Key": "key-1"])
    let open = KomgaSource.Server(address: server.address, username: "", secret: "")
    #expect(open.headers(for: server.address).isEmpty)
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

@Test func komgaSeriesPaginationRespectsTotalDespiteInconsistentLastFlag() {
    let fakeServer = KomgaSource.Server(address: URL(string: "https://fixture.example")!, username: "", secret: "")
    func page(requested: Int, total: Int?, last: Bool?, content: Bool = true) -> MangaPage {
        var value: [String: Any] = ["content": content ? [["id": "fixture-series"]] : []]
        if let total { value["totalPages"] = total }
        if let last { value["last"] = last }
        return KomgaSource.seriesPage(from: value, server: fakeServer, source: "fixture", requested: requested)
    }
    #expect(page(requested: 1, total: 2, last: false).next == .page(2))
    #expect(page(requested: 2, total: 2, last: false).next == nil)
    #expect(page(requested: 1, total: 2, last: true).next == nil)
    #expect(page(requested: 1, total: 2, last: nil).next == .page(2))
    #expect(page(requested: 1, total: nil, last: false).next == .page(2))
    #expect(page(requested: 1, total: nil, last: nil).next == nil)
    #expect(page(requested: 1, total: 2, last: false, content: false).next == nil)
    #expect(page(requested: Int.max, total: nil, last: false).next == nil)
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

/// A series longer than one books page keeps every chapter: the walk follows
/// `last`/`totalPages` past the first thousand instead of stopping there.
@Test func komgaDetailsBooksPastFirstPage() throws {
    func booksPage(_ range: ClosedRange<Int>, totalPages: Int, number: Int, last: Bool) -> [String: Any] {
        ["content": range.map { ["id": "b\($0)", "seriesId": "s1", "name": "Series One \($0)",
                                  "metadata": ["title": "Chapter \($0)", "number": "\($0)"]] },
         "totalPages": totalPages, "number": number, "last": last]
    }
    let first = booksPage(1...1000, totalPages: 2, number: 0, last: false)
    let second = booksPage(1001...1005, totalPages: 2, number: 1, last: true)
    #expect(KomgaSource.nextBooksPage(after: first, requested: 0) == 1)
    #expect(KomgaSource.nextBooksPage(after: second, requested: 1) == nil)
    // `totalPages` bounds the walk even if `last` disagrees, and an empty page ends it.
    #expect(KomgaSource.nextBooksPage(after: booksPage(1...3, totalPages: 1, number: 0, last: false),
                                      requested: 0) == nil)
    #expect(KomgaSource.nextBooksPage(after: ["content": [[String: Any]](), "last": false],
                                      requested: 0) == nil)

    let details = try KomgaSource.details(
        series: try json("""
            {"id":"s1","name":"Series One","booksCount":1005,
             "metadata":{"title":"Series One"},"booksMetadata":{}}
            """),
        booksPages: [first, second],
        server: server, id: "s1", source: "komga-x")
    #expect(details.chapters.count == 1005)
    #expect(details.chapters.first?.id == "b1")
    #expect(details.chapters[1000].id == "b1001")
    #expect(details.chapters.last?.id == "b1005")
    #expect(details.chapters.last?.title == "Chapter 1005")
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

/// The account belongs to one profile and one server, an address without a scheme
/// means HTTPS, and the account headers travel only to that server's own origin —
/// covers, pages and redirects included.
@Test func komgaAccountIsolationAndOrigin() {
    // No scheme means HTTPS; an explicit http stays, for a server at home.
    #expect(KomgaSource.address(from: "komga.example.com")?.absoluteString == "https://komga.example.com")
    #expect(KomgaSource.address(from: "komga.example.com:25600/komga/")?.absoluteString
            == "https://komga.example.com:25600/komga")
    #expect(KomgaSource.address(from: "http://192.168.1.10:25600")?.absoluteString == "http://192.168.1.10:25600")
    // Another scheme, no host, or an account embedded in the address is refused.
    #expect(KomgaSource.address(from: "ftp://komga.example.com") == nil)
    #expect(KomgaSource.address(from: "https://reader:pw@komga.example.com") == nil)
    #expect(KomgaSource.address(from: "  ") == nil)

    // One account entry per profile and server; spellings of one server agree.
    let home = URL(string: "https://komga.example.com:443/")!
    let same = URL(string: "https://KOMGA.example.com")!
    let other = URL(string: "https://other.example.com")!
    #expect(KomgaSource.credentialKey(scope: "main", address: home)
            == KomgaSource.credentialKey(scope: "main", address: same))
    #expect(KomgaSource.credentialKey(scope: "main", address: home)
            != KomgaSource.credentialKey(scope: "profile-2", address: home))
    #expect(KomgaSource.credentialKey(scope: "main", address: home)
            != KomgaSource.credentialKey(scope: "main", address: other))
    // A profile's comic folder names the profile; the main one's is the main profile.
    #expect(MangaSources.profileScope(root: MangaLibrary.root) == Profile.mainID)
    let profileRoot = URL(fileURLWithPath: "/tmp/Profiles/profile-2/Manga", isDirectory: true)
    #expect(MangaSources.profileScope(root: profileRoot) == "profile-2")
    #expect(KomgaSource.credentialKey(profileRoot: profileRoot, address: home)
            == KomgaSource.credentialKey(scope: "profile-2", address: home))

    // Headers only on the server's own origin: not a subdomain, not another port,
    // not the same host stepped down to HTTP.
    let cover = URL(string: "https://komga.example.com:25600/komga/api/v1/series/s1/thumbnail")!
    #expect(!server.headers(for: cover).isEmpty)
    for elsewhere in ["https://cdn.example.com/cover.jpg",
                      "https://sub.komga.example.com:25600/cover.jpg",
                      "https://komga.example.com:8443/cover.jpg",
                      "http://komga.example.com:25600/cover.jpg"] {
        #expect(server.headers(for: URL(string: elsewhere)!).isEmpty, "\(elsewhere)")
    }
    // The default port is the same origin spelled out or not.
    #expect(KomgaSource.sameOrigin(URL(string: "https://komga.example.com/a")!,
                                   URL(string: "https://komga.example.com:443/b")!))

    // A redirect keeps the account on the same origin and drops it on any other.
    var proposed = URLRequest(url: URL(string: "https://cdn.example.com/cover.jpg")!)
    proposed.setValue("Basic abc", forHTTPHeaderField: "Authorization")
    proposed.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    let stripped = KomgaSource.redirected(proposed, from: cover)
    #expect(stripped.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(stripped.value(forHTTPHeaderField: "X-API-Key") == nil)
    var nearby = URLRequest(url: URL(string: "https://komga.example.com:25600/komga/other")!)
    nearby.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    #expect(KomgaSource.redirected(nearby, from: cover).value(forHTTPHeaderField: "X-API-Key") == "key-1")
    // The image loader's redirects strip the same way.
    #expect(MangaHTTP.sameOrigin(cover, server.address))
    #expect(!MangaHTTP.sameOrigin(URL(string: "http://komga.example.com:25600/cover.jpg")!, server.address))
}

/// The account lives outside the store scripts can read, image requests carry no
/// cookies either way, and dropping kept cover headers also invalidates the ones
/// still being asked for (the profile or account changed meanwhile).
@Test func komgaAccountStoreAndImageIsolation() async {
    let key = KomgaSource.credentialKey(scope: "test-\(UUID().uuidString)", address: server.address)
    KomgaAccounts.set(key, username: "reader", secret: "pw")
    #expect(KomgaAccounts.account(key) == ["reader", "pw"])
    #expect(KomgaAccounts.has(key))
    // Nothing a script could read back: the per-source store holds no copy.
    #expect(MangaSourceData.shared.value(key, "account") == nil)
    KomgaAccounts.remove(key)
    #expect(KomgaAccounts.account(key) == nil)
    #expect(!KomgaAccounts.has(key))

    // An account an earlier build left in the script-readable store is moved out
    // on first read, and the copy there is taken away.
    MangaSourceData.shared.set(key, "account", ["old", "secret"])
    #expect(KomgaAccounts.account(key) == ["old", "secret"])
    #expect(MangaSourceData.shared.value(key, "account") == nil)
    KomgaAccounts.remove(key)

    // An isolated image request sends no cookie of its own and takes none from
    // the jar; an ordinary one still carries what it named.
    var isolated = MangaHTTP.Request(url: server.address)
    isolated.headers = ["X-API-Key": "key-1", "Cookie": "session=abc"]
    isolated.isolatedCookies = true
    let isolatedRequest = isolated.urlRequest()
    #expect(isolatedRequest.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(isolatedRequest.value(forHTTPHeaderField: "X-API-Key") == "key-1")
    var ordinary = MangaHTTP.Request(url: server.address)
    ordinary.headers = ["Cookie": "session=abc"]
    #expect(ordinary.urlRequest().value(forHTTPHeaderField: "Cookie")?.contains("session=abc") == true)

    // Redirects: isolated drops cookies on any hop; another origin drops the
    // account and cookies alike, the same origin keeps the account.
    var proposed = URLRequest(url: URL(string: "https://komga.example.com:25600/komga/other")!)
    proposed.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    proposed.setValue("session=abc", forHTTPHeaderField: "Cookie")
    let sameOrigin = MangaHTTP.redirected(proposed, from: server.address, isolated: true)
    #expect(sameOrigin.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(sameOrigin.value(forHTTPHeaderField: "X-API-Key") == "key-1")
    var elsewhere = URLRequest(url: URL(string: "https://cdn.example.com/cover.jpg")!)
    elsewhere.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    elsewhere.setValue("session=abc", forHTTPHeaderField: "Cookie")
    let crossOrigin = MangaHTTP.redirected(elsewhere, from: server.address, isolated: false)
    #expect(crossOrigin.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(crossOrigin.value(forHTTPHeaderField: "X-API-Key") == nil)

    // Forgetting cover headers bumps the generation a pending prepare captured,
    // so its answer is discarded when it returns.
    let before = await MangaImages.shared.thumbnailGeneration
    await MangaImages.shared.forgetThumbnailRequests()
    #expect(await MangaImages.shared.thumbnailGeneration == before + 1)
}

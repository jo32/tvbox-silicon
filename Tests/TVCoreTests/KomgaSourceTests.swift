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

    // A redirect keeps the account on the same origin and drops it on any other,
    // under every spelling a credential goes by, while a plain header stays.
    var proposed = URLRequest(url: URL(string: "https://cdn.example.com/cover.jpg")!)
    proposed.setValue("Basic abc", forHTTPHeaderField: "Authorization")
    proposed.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    proposed.setValue("token-1", forHTTPHeaderField: "X-Auth-Token")
    proposed.setValue("key-2", forHTTPHeaderField: "X-Access-Key")
    proposed.setValue("session=abc", forHTTPHeaderField: "Cookie")
    proposed.setValue("https://komga.example.com/", forHTTPHeaderField: "Referer")
    let stripped = KomgaSource.redirected(proposed, from: cover)
    for name in ["Authorization", "X-API-Key", "X-Auth-Token", "X-Access-Key", "Cookie"] {
        #expect(stripped.value(forHTTPHeaderField: name) == nil, "\(name)")
    }
    #expect(stripped.value(forHTTPHeaderField: "Referer") == "https://komga.example.com/")
    var nearby = URLRequest(url: URL(string: "https://komga.example.com:25600/komga/other")!)
    nearby.setValue("key-1", forHTTPHeaderField: "X-API-Key")
    nearby.setValue("token-1", forHTTPHeaderField: "X-Auth-Token")
    let kept = KomgaSource.redirected(nearby, from: cover)
    #expect(kept.value(forHTTPHeaderField: "X-API-Key") == "key-1")
    #expect(kept.value(forHTTPHeaderField: "X-Auth-Token") == "token-1")
    // The image loader's redirects strip the same way.
    #expect(MangaHTTP.sameOrigin(cover, server.address))
    #expect(!MangaHTTP.sameOrigin(URL(string: "http://komga.example.com:25600/cover.jpg")!, server.address))
    let imageStripped = MangaHTTP.redirected(proposed, from: cover, isolated: false)
    for name in ["Authorization", "X-API-Key", "X-Auth-Token", "X-Access-Key", "Cookie"] {
        #expect(imageStripped.value(forHTTPHeaderField: name) == nil, "\(name)")
    }
    #expect(imageStripped.value(forHTTPHeaderField: "Referer") == "https://komga.example.com/")
}

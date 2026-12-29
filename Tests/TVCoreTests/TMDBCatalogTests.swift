import Foundation
import Testing
@testable import TVCore

private final class CatalogProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let value = Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let denied = value["feed"] == "kids"
        let body: String
        if url.path.hasSuffix("/catalog/collections") {
            body = #"{"people":[{"id":3,"name":"Person","profile":null,"works":[]}],"networks":[{"feed":"netflix","name":"Netflix","logo":null}],"companies":[]}"#
        } else {
            body = #"""
            {"items":[{"id":7,"mediaType":"tv","name":"\#(value["language"] ?? "")","originalName":"Series","year":null,"overview":"\#(url.path)","poster":null,"backdrop":null,"rating":null,"genreIDs":[16]},
                      {"id":7,"mediaType":"movie","name":"Film","originalName":"Film","year":2026,"overview":"","poster":"https://image.tmdb.org/t/p/w500/a.jpg","backdrop":null,"rating":8.5,"genreIDs":[]}],
             "page":\#(value["page"] ?? "1"),"totalPages":4}
            """#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: denied ? 429 : 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

struct TMDBCatalogTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test func pagePreservesLanguagePaginationAndTypedIdentities() async throws {
        let value = try await TMDBCatalog.page(.trending, page: 3, language: "ja-JP", session: session())
        #expect(value.page == 3)
        #expect(value.totalPages == 4)
        #expect(value.items.map(\.key) == ["tv:7", "movie:7"])
        #expect(value.items[0].name == "ja-JP")
        #expect(value.items[0].overview == "/v1/catalog")
        #expect(value.items[0].poster == nil)
        #expect(value.items[0].rating == nil)
        #expect(value.items[1].rating == 8.5)
    }

    @Test func failedListsThrowRatherThanBecomeEmptySuccesses() async throws {
        do {
            _ = try await TMDBCatalog.page(.kids, session: session())
            Issue.record("Expected the rate limit to surface")
        } catch let failure as TMDBMatch.Failure {
            #expect(failure.code == "http")
            #expect(failure.message == "HTTP 429")
        }
    }

    @Test func collectionsDecodePeopleAndBoundedBrandDestinations() async throws {
        let value = try await TMDBCatalog.collections(session: session())
        #expect(value.people.first?.id == 3)
        #expect(value.networks.first?.feed == .netflix)
        #expect(value.companies.isEmpty)
    }
}

/// #10754: a fresh list whose TMDB answer has no Chinese name for a title (it answers with the original
/// name) keeps the kept list's Chinese name, instead of the shelf flipping to English as it lands.
@Test func freshListKeepsKeptChineseNameWhenTMDBAnswersWithTheOriginal() {
    func item(_ id: Int, _ name: String, _ original: String, rating: Double? = nil) -> TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: .movie, name: name, originalName: original, year: 2001,
                         overview: "", poster: nil, backdrop: nil, rating: rating, genreIDs: [])
    }
    let kept = [item(671, "哈利·波特与魔法石", "Harry Potter and the Philosopher's Stone", rating: 7.9),
                item(672, "哈利·波特与密室", "Harry Potter and the Chamber of Secrets")]
    // The fresh answer: no Chinese name for 671, a (different) Chinese name for 672, and a new title.
    let fresh = [item(671, "Harry Potter and the Philosopher's Stone", "Harry Potter and the Philosopher's Stone", rating: 8.0),
                 item(672, "哈利波特：消失的密室", "Harry Potter and the Chamber of Secrets"),
                 item(673, "Harry Potter and the Prisoner of Azkaban", "Harry Potter and the Prisoner of Azkaban")]
    let merged = fresh.keepingKeptNames(from: kept)
    #expect(merged.map(\.name) == ["哈利·波特与魔法石", "哈利波特：消失的密室", "Harry Potter and the Prisoner of Azkaban"])
    // Everything but the held name is the fresh title's.
    #expect(merged[0].rating == 8.0)
    // A kept name with no Chinese in it, or no kept list at all, changes nothing.
    #expect(fresh.keepingKeptNames(from: [item(671, "Harry Potter 1", "Harry Potter and the Philosopher's Stone")])[0].name
            == "Harry Potter and the Philosopher's Stone")
    #expect(fresh.keepingKeptNames(from: []) == fresh)
    // The page form holds the same names and keeps the fresh paging.
    let page = TMDBCatalog.Page(items: fresh, page: 1, totalPages: 3)
        .keepingKeptNames(from: TMDBCatalog.Page(items: kept, page: 1, totalPages: 2))
    #expect(page.items.map(\.name) == merged.map(\.name))
    #expect(page.totalPages == 3)
}

/// #8057: a brand added on the Worker after this build is skipped, and the rest of the collections still show.
@Test func collectionsSkipBrandsThisBuildDoesNotKnow() throws {
    let json = """
    {"people": [], "networks": [{"feed": "netflix", "name": "Netflix", "logo": null}, {"feed": "someFutureNetwork", "name": "New", "logo": null}],
     "companies": [{"feed": "waltDisney", "name": "Disney", "logo": null}]}
    """
    let value = try JSONDecoder().decode(TMDBCatalog.Collections.self, from: Data(json.utf8))
    #expect(value.networks.map(\.feed) == [.netflix])
    #expect(value.companies.map(\.feed) == [.waltDisney])
}

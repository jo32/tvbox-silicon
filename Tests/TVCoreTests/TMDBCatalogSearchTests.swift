import Foundation
import Testing
@testable import TVCore

private final class CatalogSearchProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let fields = Dictionary(params.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, new in new })
        // Echo the request through a real decoded title to verify serialization.
        let title: [String: Any] = ["id": 1, "mediaType": "movie", "name": fields["q"] ?? "", "originalName": fields["mode"] ?? "",
                                    "overview": String(data: try! JSONSerialization.data(withJSONObject: fields), encoding: .utf8)!, "genreIDs": []]
        var body: [String: Any] = ["items": [title], "people": [["id": 31, "name": "Person", "works": []]],
                                   "keywords": [["id": 12, "name": "space"]], "page": Int(fields["page"] ?? "1")!, "totalPages": 5]
        if fields["mode"] == "profile" {
            body = ["id": Int(fields["id"] ?? "0")!, "name": fields["language"] ?? "", "biography": "Biography", "birthplace": "", "department": "Acting",
                    "works": [["item": title, "date": "2025-03-19", "roles": ["Lead", "Producer"], "departments": ["Acting", "Production"]]]]
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: fields["q"] == "fail" ? 429 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
struct TMDBCatalogSearchTests {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CatalogSearchProtocol.self]
        return URLSession(configuration: config)
    }
    @Test func searchEncodesChineseAndReservedCharactersWithoutQueryInjection() async throws {
        let page = try await TMDBCatalog.search(query: "电影 & kind=person?", kind: .tv, page: 3, language: "zh-CN", session: session())
        #expect(page.items[0].name == "电影 & kind=person?")
        let fields = try JSONDecoder().decode([String: String].self, from: Data(page.items[0].overview.utf8))
        #expect(fields["kind"] == "tv"); #expect(fields["mode"] == "search")
        #expect(fields["language"] == "zh-CN"); #expect(page.page == 3)
        #expect(page.people[0].profile == nil); #expect(page.keywords[0].id == 12)
    }
    @Test func errorsAreNotDisplayedAsEmptyResults() async {
        do { _ = try await TMDBCatalog.search(query: "fail", session: session()); Issue.record("Expected HTTP failure") }
        catch let error as TMDBMatch.Failure { #expect(error.code == "http"); #expect(error.message == "HTTP 429") }
        catch { Issue.record("Unexpected error: \(error)") }
    }
}

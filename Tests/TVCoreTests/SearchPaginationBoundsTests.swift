import Foundation
import Testing
@testable import TVCore

private final class SearchPaginationBoundsProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pg" }?.value
        // Page 2 has no new videos; any accidental request for the sentinel has
        // new metadata, which would otherwise reach the overflowing page + 1.
        let id = page == "2" ? "original" : "unexpected"
        let body = #"{"pagecount":9223372036854775807,"list":[{"vod_id":"\#(id)","vod_name":"Fixture"}]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
@Test func exhaustedSearchSourceCannotAskForItsSentinelPage() async throws {
    let origin = URL(string: "https://fixture-\(UUID().uuidString).invalid/config")!
    let subscription = try Subscription.parse(Data(#"{"sites":[{"key":"fixture","type":4,"api":"/search"}]}"#.utf8), origin: origin)
    let site = try #require(subscription.sites.first)
    let sessionConfig = URLSessionConfiguration.ephemeral
    sessionConfig.protocolClasses = [SearchPaginationBoundsProtocol.self]
    let session = URLSession(configuration: sessionConfig)
    defer { session.invalidateAndCancel() }
    let model = SearchModel(http: HTTPClient(session: session), store: nil)
    model.keyword = "fixture"
    model.results = [
        SearchSourceResult(site: site, page: CatalogPage(videos: [Video(id: "original", name: "Fixture")], pageCount: Int.max), error: nil)
    ]

    #expect(model.canLoadMore(site.id))
    model.loadMore(site.id, config: subscription)
    await model.moreTask?.value
    #expect(model.batches.isEmpty)
    #expect(model.videos(for: site.id).map(\.id) == ["original"])
    #expect(!model.canLoadMore(site.id) && !model.canLoadMore(nil))

    model.loadMore(nil, config: subscription)
    #expect(model.moreTask == nil)
    #expect(!model.loadingMore)
    model.stop()
}

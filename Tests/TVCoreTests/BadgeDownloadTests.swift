import Foundation
import Testing
@testable import TVCore

// #10219: badges stayed plain tags when the metadata relay refused their pictures.
@Suite(.serialized) struct BadgeDownloadTests {
    private let picture = URL(string: "https://streambridge-studio-markers.vercel.app/badges/a.png")!

    @Test func aRefusingRelayLeavesTheHost() async throws {
        try #require(MetadataProxy.route(picture) != picture)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefusingRelay.self]
        let data = await BadgeDownload.data(picture, session: URLSession(configuration: configuration))
        #expect(data == Data("host".utf8))
    }
}

private final class RefusingRelay: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, host = url.host() == "streambridge-studio-markers.vercel.app"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: host ? 200 : 403, httpVersion: nil,
                                                              headerFields: [MetadataProxy.mark: "1"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((host ? "host" : "no").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

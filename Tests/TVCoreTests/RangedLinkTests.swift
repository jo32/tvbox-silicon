import Foundation
import Testing
@testable import TVCore

/// A server that ignores Range and answers every request with the whole file, as some WebDAV and NAS servers do.
private final class NoRangeProtocol: URLProtocol, @unchecked Sendable {
    static let body = Data((0..<100_000).map { UInt8($0 % 251) })
    private static let lock = NSLock()
    private static var requests = 0
    static var requestCount: Int { lock.withLock { requests } }
    static func reset() { lock.withLock { requests = 0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.requests += 1 }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(Self.body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func anArchiveOnAServerWithoutRangesIsReadFromTheWholeFileItSent() async throws {
    NoRangeProtocol.reset()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [NoRangeProtocol.self]
    let source = CloudStreams.Source(url: URL(string: "https://nas.example/comic.cbz")!, headers: [:], length: 0, name: "comic.cbz")
    let link = RangedLink(source, session: URLSession(configuration: configuration)) { source }
    let body = NoRangeProtocol.body
    #expect(try await link.length() == Int64(body.count))
    // The directory at the end and a page in the middle, sliced from the one download.
    #expect(try await link.read(Int64(body.count - 22), 22) == body.subdata(in: body.count - 22..<body.count))
    #expect(try await link.read(40_000, 1_000) == body.subdata(in: 40_000..<41_000))
    #expect(try await link.read(0, 4) == body.subdata(in: 0..<4))
    #expect(try await link.read(Int64(body.count), 10).isEmpty)
    #expect(NoRangeProtocol.requestCount == 1)
}

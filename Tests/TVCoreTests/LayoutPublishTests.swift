import Foundation
import Testing
@testable import TVCore

/// One lost picture used to end publishing, and the next try said no more than that the server couldn't be reached.
@Suite(.serialized) struct LayoutPublishTests {
    final class Flaky: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var failures = 0, puts = 0, posts = 0
        static let lock = NSLock()
        override class func canInit(with request: URLRequest) -> Bool { request.url?.path.hasPrefix("/v1/me/layouts") == true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let said: String? = Self.lock.withLock {
                if request.httpMethod == "PUT" { Self.puts += 1; if Self.failures > 0 { Self.failures -= 1; return nil }; return #"{"ok":true}"# }
                Self.posts += 1
                return Self.posts == 1 ? #"{"id":"l-1","missing":["\#(LayoutPublishTests.name)"]}"# : #"{"id":"l-1","layout":{"id":"l-1","title":"Mine","summary":"","words":{},"pages":["player"],"tags":[],"colors":[],"source":"a","files":"https://example.com/","size":1,"shots":[],"version":1,"copies":true,"featured":false,"uses":0,"likes":0,"created":1,"updated":1}}"#
            }
            guard let said else { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(said.utf8)); client?.urlProtocolDidFinishLoading(self)
        }
    }
    static let shot = Data([0xFF, 0xD8, 0xFF]), name = PluginChecksum.sha256(shot) + ".jpg"
    private func publish(failing: Int) async throws -> LayoutStore.Layout {
        URLProtocol.registerClass(Flaky.self); defer { URLProtocol.unregisterClass(Flaky.self) }
        Flaky.failures = failing; Flaky.puts = 0; Flaky.posts = 0
        var listing = LayoutStore.Listing(); listing.title = "Mine"; listing.shots = [(.player, Self.shot)]
        return try await LayoutStore.publish(LayoutProject(player: PlayerLayoutLibrary.template), local: "one", listing, token: "t", pause: .milliseconds(1))
    }
    @Test func aLostPictureIsSentAgain() async throws {
        #expect(try await publish(failing: 2).id == "l-1")
        #expect(Flaky.puts == 3)
        await #expect(throws: LayoutStore.Failure.refused("connection")) { try await publish(failing: 9) }
    }
}

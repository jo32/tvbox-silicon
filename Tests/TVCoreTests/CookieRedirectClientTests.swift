import Foundation
import Testing
@testable import TVCore

/// The shared cookie jar and redirect walker used by Baidu, 115, Quark and UC. A stub answers the
/// hop shape that used to surface as `NSURLErrorDomain -1007`: a 302 sets a cookie, and the next
/// request must carry it.
@Suite(.serialized) struct CookieRedirectClientTests {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectStub.self]
        return URLSession(configuration: configuration, delegate: NoRedirectDelegate.shared, delegateQueue: nil)
    }

    @Test func aCookieSetByTheRedirectReachesTheNextHop() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session())
        let (data, response) = try await client.send(URL(string: "https://drive.test/start")!)
        #expect(response.statusCode == 200)
        #expect(response.url?.path() == "/next")
        #expect(String(decoding: data, as: UTF8.self).contains("seed=1"))
        #expect(client.cookieHeader == "seed=1")
        #expect(RedirectStub.cookies == ["", "seed=1"])
    }

    @Test func aLoopIsReportedInsteadOfTooManyRedirects() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session())
        await #expect(throws: CookieRedirectError.self) {
            _ = try await client.send(URL(string: "https://drive.test/loop")!)
        }
        #expect(RedirectStub.calls == ["https://drive.test/loop", "https://drive.test/loop2"])
    }

    @Test func a302TurnsAPostIntoAGet() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session())
        _ = try await client.send(URL(string: "https://drive.test/post")!, method: "POST", body: Data("a=b".utf8),
                                  contentType: "application/x-www-form-urlencoded")
        #expect(RedirectStub.methods == ["POST", "GET"])
        #expect(RedirectStub.bodies == ["a=b", ""])
    }

    @Test func aLongChainStopsAtTheHopLimit() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session())
        await #expect(throws: CookieRedirectError.self) {
            _ = try await client.send(URL(string: "https://drive.test/many/1")!)
        }
        #expect(RedirectStub.calls.count == CookieRedirectClient.maxHops)
    }

    @Test func aStaleCallerCookieIsReplacedByTheJar() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session(), cookie: "saved=1")
        _ = try await client.send(URL(string: "https://drive.test/start")!, headers: ["Cookie": "stale=1"])
        #expect(RedirectStub.cookies == ["saved=1", "saved=1; seed=1"])
    }

    @Test func anAuthorizationHeaderSurvivesTheRedirect() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session())
        _ = try await client.send(URL(string: "https://drive.test/auth-start")!, headers: ["Authorization": "Bearer token"])
        #expect(RedirectStub.auths == ["Bearer token", "Bearer token"])
    }

    @Test func aNewSignInReplacesTheWholeJar() async throws {
        RedirectStub.reset()
        var client = CookieRedirectClient(session: session(), cookie: "old=1")
        client.reset(cookie: "fresh=1")
        _ = try await client.send(URL(string: "https://drive.test/start")!)
        #expect(RedirectStub.cookies == ["fresh=1", "fresh=1; seed=1"])
        #expect(client["seed"] == "1")
    }
}

/// A tiny redirect server: `/start` sets `seed` and points to `/next`, `/loop` and `/loop2` bounce
/// into each other, `/post` changes a POST into a GET, and `/many/N` never repeats an address.
final class RedirectStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [(url: String, cookie: String, method: String, body: String, auth: String)] = []
    static var calls: [String] { lock.withLock { log.map(\.url) } }
    static var cookies: [String] { lock.withLock { log.map(\.cookie) } }
    static var methods: [String] { lock.withLock { log.map(\.method) } }
    static var bodies: [String] { lock.withLock { log.map(\.body) } }
    static var auths: [String] { lock.withLock { log.map(\.auth) } }
    static func reset() { lock.withLock { log = [] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "drive.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let client else { return }
        Self.lock.withLock {
            Self.log.append((url.absoluteString, request.value(forHTTPHeaderField: "Cookie") ?? "",
                             request.httpMethod ?? "GET", String(decoding: request.httpBody ?? Data(), as: UTF8.self),
                             request.value(forHTTPHeaderField: "Authorization") ?? ""))
        }
        let status: Int
        let location: String?
        let headers: [String: String]
        let body: Data
        switch url.path() {
        case "/start":
            status = 302; location = "/next"; headers = ["Set-Cookie": "seed=1; Path=/"]; body = Data()
        case "/next":
            status = 200; location = nil; headers = [:]
            body = Data("{\"cookie\":\"\(request.value(forHTTPHeaderField: "Cookie") ?? "")\"}".utf8)
        case "/loop":
            status = 302; location = "/loop2"; headers = [:]; body = Data()
        case "/loop2":
            status = 302; location = "/loop"; headers = [:]; body = Data()
        case "/post":
            status = 302; location = "/post-done"; headers = [:]; body = Data()
        case "/auth-start":
            status = 302; location = "/auth-next"; headers = [:]; body = Data()
        case "/auth-next":
            status = 200; location = nil; headers = [:]; body = Data()
        case "/post-done":
            status = 200; location = nil; headers = [:]; body = Data((request.httpMethod ?? "").utf8)
        default:
            if url.path().hasPrefix("/many/"), let number = Int(url.path().dropFirst("/many/".count)) {
                status = 302; location = "/many/\(number + 1)"; headers = [:]; body = Data()
            } else {
                status = 404; location = nil; headers = [:]; body = Data()
            }
        }
        var fields = headers
        if let location { fields["Location"] = location }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

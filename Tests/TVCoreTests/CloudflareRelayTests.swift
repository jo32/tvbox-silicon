import Foundation
import Network
import Testing
@testable import TVCore

/// Serialized: the installed solver is shared by the whole process.
@Suite(.serialized) struct CloudflareRelayTests {
    private let page = Data("<title>Just a moment...</title><script src=\"/cdn-cgi/challenge-platform/h/g/orchestrate/chl_page/v1\"></script>".utf8)

    @Test func recognisesTheCheckByHeaderOrByItsScript() {
        #expect(CloudflareRelay.isChallenge(status: 403, headers: ["CF-Mitigated": "challenge"], body: Data()))
        #expect(CloudflareRelay.isChallenge(status: 503, headers: ["Server": "cloudflare"], body: page))
        // Another server's 403, a Cloudflare error without the check, and a page that loaded are not the check.
        #expect(!CloudflareRelay.isChallenge(status: 403, headers: ["Server": "nginx"], body: page))
        #expect(!CloudflareRelay.isChallenge(status: 403, headers: ["Server": "cloudflare"], body: Data("Access denied".utf8)))
        #expect(!CloudflareRelay.isChallenge(status: 200, headers: ["cf-mitigated": "challenge"], body: page))
    }

    @Test func clearancesCoverSubdomainsOutliveTheRelayAndExpire() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let relay = CloudflareRelay(file: file)
        // Whole seconds: the file keeps seconds since 1970, and a Date() with a fraction can come back one bit different,
        // so the clearance read back by a new launch wouldn't be == the one remembered.
        let hour = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded(.down))
        let site = CloudflareClearance(domain: "example.com", cookies: ["cf_clearance": "a"], userAgent: "UA", expires: hour)
        let www = CloudflareClearance(domain: "www.example.com", cookies: ["cf_clearance": "b"], userAgent: "UA", expires: hour)
        let old = CloudflareClearance(domain: "old.test", cookies: ["cf_clearance": "c"], userAgent: "UA", expires: Date().addingTimeInterval(-1))
        await relay.remember(site)
        await relay.remember(www)
        await relay.remember(old)
        #expect(await relay.clearance(for: "example.com") == site)
        #expect(await relay.clearance(for: "api.example.com") == site)
        #expect(await relay.clearance(for: "www.example.com") == www)  // the closest domain wins
        #expect(await relay.clearance(for: "badexample.com") == nil)
        #expect(await relay.clearance(for: "old.test") == nil)
        // A new launch reads them back.
        #expect(await CloudflareRelay(file: file).clearance(for: "api.example.com") == site)
    }

    /// The viewer left the page whose search asked (#7105): once every request waiting on a site's check is stopped,
    /// the check stops too, rather than its window coming forward later; one still waiting keeps it going. A stopped
    /// check isn't a refused one, so the next request may ask again.
    @Test func aCheckStopsWhenNothingWaitsForItAnyMore() async throws {
        let solver = HangingSolver()
        CloudflareRelay.install(solver)
        defer { CloudflareRelay.install(nil) }
        let relay = CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json"))
        let url = URL(string: "https://example.com/")!
        let first = Task { await relay.solve(host: "example.com", url: url) }
        try await until { solver.counts.started == 1 }
        let second = Task { await relay.solve(host: "example.com", url: url) }
        try await Task.sleep(for: .milliseconds(200))
        first.cancel()
        try await Task.sleep(for: .milliseconds(300))
        #expect(solver.counts.stopped == 0)  // the second request still waits on it
        second.cancel()
        try await until { solver.counts.stopped == 1 }
        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(solver.counts.started == 1)  // one check for both
        // Not refused: the next request starts a check again.
        let third = Task { await relay.solve(host: "example.com", url: url) }
        try await until { solver.counts.started == 2 }
        third.cancel()
        try await until { solver.counts.stopped == 2 }
    }

    /// Through the loopback relay, as Python asks it: a request is answered while its client waits, and a client that
    /// hangs up mid-check (the app stopped the Python call) takes its share of the check with it (#7105).
    @Test func theRelayAnswersAWaitingClientAndDropsOneThatHungUp() async throws {
        let solver = HangingSolver()
        CloudflareRelay.install(solver)
        defer { CloudflareRelay.install(nil) }
        let site = try await SiteStub.start()
        defer { site.stop() }
        let relay = CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json"))
        guard case .object(let settings) = await relay.settings(), case .number(let port) = settings["port"],
              case .string(let token) = settings["token"] else { Issue.record("no relay"); return }
        func ask(_ path: String) -> URLRequest {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(Int(port))/\(token)/fetch")!)
            request.httpMethod = "POST"
            let body: [String: Any] = ["method": "GET", "url": "http://127.0.0.1:\(site.port)\(path)", "headers": [[String]]()]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return request
        }
        let session = URLSession(configuration: .ephemeral)
        let (data, _) = try await session.data(for: ask("/page"))
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(answer?["status"] as? Int == 200)
        #expect((answer?["body"] as? String).flatMap { Data(base64Encoded: $0) } == Data("ok".utf8))
        #expect(solver.counts.started == 0)
        let waiting = Task { try await session.data(for: ask("/check")) }
        try await until { solver.counts.started == 1 }
        waiting.cancel()
        try await until { solver.counts.stopped == 1 }
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(condition())
    }

    /// A comic request carrying an earned clearance (#7926): the earned ticket and its User-Agent replace the
    /// source's own, other cookies the source named stay, and the ticket lands in the jar for later pages.
    @Test func aClearanceReplacesTheSourcesTicketAndAgentOnAComicRequest() {
        let jar = MangaCookieJar(vault: SecretVault(store: MemorySecretStore(), account: "comic-cookies-test", legacyFile: nil))
        var request = MangaHTTP.Request(url: URL(string: "https://www.comicbox.xyz/comic/1")!)
        request.headers = ["User-Agent": "Chrome", "Cookie": "cf_clearance=stale; session=keep"]
        let clearance = CloudflareClearance(domain: "comicbox.xyz", cookies: ["cf_clearance": "earned"],
                                            userAgent: "Safari", expires: Date().addingTimeInterval(3600))
        MangaHTTP.applyClearance(clearance, to: &request, jar: jar)
        #expect(request.headers["User-Agent"] == "Safari")
        #expect(request.headers["Cookie"] == "session=keep")
        #expect(jar.cookies(for: request.url).map(\.value) == ["earned"])
        // The check is recognised on a comic answer the same way as on a relayed one.
        let check = HTTPURLResponse(url: request.url, statusCode: 403, httpVersion: nil,
                                    headerFields: ["cf-mitigated": "challenge"])!
        #expect(MangaHTTP.isChallenge(check, Data()))
        let page = HTTPURLResponse(url: request.url, statusCode: 200, httpVersion: nil, headerFields: [:])!
        #expect(!MangaHTTP.isChallenge(page, Data("ok".utf8)))
        // A page that loaded under a path holding "challenge" is not the check either, whatever
        // header rides along: the relay's statuses (403/429/503) gate the comic side too, so a
        // loaded page never sends the viewer through a check that forgets the earned clearance.
        let loaded = HTTPURLResponse(url: URL(string: "https://www.comicbox.xyz/challenge/1")!, statusCode: 200,
                                     httpVersion: nil, headerFields: ["cf-mitigated": "challenge"])!
        #expect(!MangaHTTP.isChallenge(loaded, Data("ok".utf8)))
        let redirected = HTTPURLResponse(url: URL(string: "https://www.comicbox.xyz/cdn-cgi/challenge-platform/x")!,
                                         statusCode: 503, httpVersion: nil, headerFields: [:])!
        #expect(MangaHTTP.isChallenge(redirected, Data()))
        let opened = HTTPURLResponse(url: redirected.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!
        #expect(MangaHTTP.isChallenge(opened, Data()))
    }

    /// A global search's check stays out of sight (#8126), and its failure doesn't refuse the site: opening the
    /// source by hand afterwards asks again, in sight. That check failing does refuse it, as before.
    @Test func aSearchCheckStaysOutOfSightAndDoesNotRefuseTheSite() async {
        let solver = RefusingSolver()
        CloudflareRelay.install(solver)
        defer { CloudflareRelay.install(nil) }
        let relay = CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("cloudflare-\(UUID().uuidString).json"))
        let url = URL(string: "https://example.com/")!
        await relay.searchBegan()
        #expect(await relay.solve(host: "example.com", url: url) == nil)
        await relay.searchEnded()
        #expect(await relay.solve(host: "example.com", url: url) == nil)
        #expect(solver.presents == [false, true])
        #expect(await relay.solve(host: "example.com", url: url) == nil)
        #expect(solver.presents == [false, true])  // refused: not asked again yet
    }

    /// The listener iOS took back can still say it is ready: Python was given an address that refuses (#9470), as
    /// the repackaged-stream server was.
    @Test func pythonIsNotGivenAPortThatRefuses() async throws {
        CloudflareRelay.install(HangingSolver())
        defer { CloudflareRelay.install(nil) }
        let dead = RelayDeadPort()
        let relay = CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("dead-\(UUID().uuidString).json"),
                                    refuses: { url in dead.port == url.port })
        func port() async -> Int? {
            guard case .object(let settings) = await relay.settings(), case .number(let number)? = settings["port"] else { return nil }
            return Int(number)
        }
        let first = try #require(await port())
        #expect(await port() == first)
        dead.port = first
        async let one = port()
        async let two = port()
        let (a, b) = await (one, two)
        #expect(a != nil && a != first && a == b)
        #expect(await port() == a)
    }

    @Test func withoutASolverPythonIsGivenNoRelay() async {
        CloudflareRelay.install(nil)
        #expect(await CloudflareRelay(file: FileManager.default.temporaryDirectory.appendingPathComponent("none.json")).settings() == .null)
    }
}

/// A check that waits for the viewer until it is stopped.
private final class HangingSolver: CloudflareSolving, @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0, stopped = 0
    var counts: (started: Int, stopped: Int) { lock.withLock { (started, stopped) } }
    func solve(url: URL, userAgent: String, present: Bool) async -> CloudflareClearance? {
        lock.withLock { started += 1 }
        try? await Task.sleep(for: .seconds(30))
        if Task.isCancelled { lock.withLock { stopped += 1 } }
        return nil
    }
}

/// A check that never passes, recording whether each was allowed to come forward.
private final class RefusingSolver: CloudflareSolving, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    var presents: [Bool] { lock.withLock { recorded } }
    func solve(url: URL, userAgent: String, present: Bool) async -> CloudflareClearance? {
        lock.withLock { recorded.append(present) }
        return nil
    }
}

/// A site on loopback: `/check` answers with Cloudflare's check, anything else with "ok".
private final class SiteStub: @unchecked Sendable {
    let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }
    private init(_ listener: NWListener) { self.listener = listener }

    static func start() async throws -> SiteStub {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "site-stub")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let check = head.hasPrefix("GET /check ")
                let body = check ? "<title>Just a moment...</title>" : "ok"
                let status = check ? "403 Forbidden\r\ncf-mitigated: challenge" : "200 OK"
                let reply = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let stub = SiteStub(listener)
        listener.start(queue: queue)
        for _ in 0..<100 where listener.port == nil { try await Task.sleep(for: .milliseconds(20)) }
        return stub
    }

    func stop() { listener.cancel() }
}

private final class RelayDeadPort: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    var port: Int? { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

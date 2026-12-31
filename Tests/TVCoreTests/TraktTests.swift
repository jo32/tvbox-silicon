import Foundation
import Testing
@testable import TVCore

// Trakt (#2957): the device-code sign-in, token refresh, and what the player's scrobbles send.

/// A Trakt server in memory: answers each request with `handler` (status -1 throws, as being offline does) and keeps them.
private final class FakeTrakt: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (URLRequest) -> (Int, Data)
    private var seen: [URLRequest] = []

    init(_ handler: @escaping (URLRequest) -> (Int, Data)) { self.handler = handler }

    func answer(_ handler: @escaping (URLRequest) -> (Int, Data)) { lock.withLock { self.handler = handler } }
    var requests: [URLRequest] { lock.withLock { seen } }
    var paths: [String] { requests.map { $0.url!.path } }

    var transport: TraktAccount.Transport {
        { request in
            let (status, data) = self.lock.withLock { () -> (Int, Data) in
                self.seen.append(request)
                return self.handler(request)
            }
            if status < 0 { throw URLError(.notConnectedToInternet) }
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private let credentials = Trakt.Credentials(clientID: "client")!
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
private func body(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
}
private func tokenJSON(_ access: String, _ refresh: String) -> Data {
    json(["access_token": access, "refresh_token": refresh, "expires_in": 86400, "token_type": "bearer", "created_at": 1])
}
private func makeAccount(_ server: FakeTrakt, tokens: TraktTokens? = nil, now: Date = start) -> (TraktAccount, MemoryTraktTokenStore) {
    let store = MemoryTraktTokenStore(tokens)
    let account = TraktAccount(credentials: credentials, store: store, transport: server.transport, now: { now })
    return (account, store)
}
private func deviceCode(expiresIn: Int = 600, interval: Int = 5) -> TraktDeviceCode {
    try! JSONDecoder().decode(TraktDeviceCode.self, from: json([
        "device_code": "dev", "user_code": "ABCD1234", "verification_url": "https://trakt.tv/activate",
        "expires_in": expiresIn, "interval": interval,
    ]))
}

@Test func deviceFlowFollowsTraktsAnswers() {
    var flow = TraktDeviceFlow(code: deviceCode(), started: start)
    #expect(flow.interval == 5 && flow.deadline == start.addingTimeInterval(600))
    flow.handle(status: 400, now: start.addingTimeInterval(5))
    #expect(flow.state == .waiting)
    // Too fast: five seconds more between polls from now on.
    flow.handle(status: 429, now: start.addingTimeInterval(10))
    #expect(flow.state == .waiting && flow.interval == 10)
    // Offline or a server hiccup is not the end.
    flow.handle(status: 0, now: start.addingTimeInterval(20))
    flow.handle(status: 503, now: start.addingTimeInterval(30))
    #expect(flow.state == .waiting)
    flow.handle(status: 200, now: start.addingTimeInterval(40))
    #expect(flow.state == .approved)
    // Settled: later answers change nothing.
    flow.handle(status: 410, now: start.addingTimeInterval(50))
    #expect(flow.state == .approved)

    for (status, state) in [(410, TraktDeviceFlow.State.expired), (418, .denied), (404, .invalid), (409, .invalid)] {
        var other = TraktDeviceFlow(code: deviceCode(), started: start)
        other.handle(status: status, now: start)
        #expect(other.state == state)
    }
    // Still pending past the code's life: expired.
    var late = TraktDeviceFlow(code: deviceCode(expiresIn: 60), started: start)
    late.handle(status: 400, now: start.addingTimeInterval(61))
    #expect(late.state == .expired)
}

@Test func anExpiringTokenIsRefreshedBeforeTheCall() async throws {
    let server = FakeTrakt { request in
        request.url!.path == "/oauth/token" ? (200, tokenJSON("new", "r2")) : (201, Data())
    }
    let old = TraktTokens(accessToken: "old", refreshToken: "r1", expiresAt: start.addingTimeInterval(60), username: "me")
    let (account, store) = makeAccount(server, tokens: old)
    let answer = try await account.send("scrobble/start", json: Data())
    #expect(answer.status == 201)
    #expect(server.paths == ["/oauth/token", "/scrobble/start"])
    let refresh = server.requests[0]
    #expect(refresh.url?.host == "auth.trakt.tv")
    #expect(body(refresh) as? [String: String] == ["refresh_token": "r1", "grant_type": "refresh_token", "client_id": "client"])
    #expect(server.requests[1].url?.host == "api.trakt.tv")
    #expect(server.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer new")
    // The new pair is kept, with the name.
    #expect(store.load()?.refreshToken == "r2" && store.load()?.username == "me")
}

@Test func a401RefreshesOnceAndTriesAgain() async throws {
    let server = FakeTrakt { request in
        switch (request.url!.path, request.value(forHTTPHeaderField: "Authorization")) {
        case ("/oauth/token", _): (200, tokenJSON("new", "r2"))
        case (_, "Bearer old"): (401, Data())
        default: (201, Data())
        }
    }
    let (account, _) = makeAccount(server, tokens: TraktTokens(accessToken: "old", refreshToken: "r1", expiresAt: start.addingTimeInterval(9999)))
    let answer = try await account.send("scrobble/stop", json: Data())
    #expect(answer.status == 201 && server.paths == ["/scrobble/stop", "/oauth/token", "/scrobble/stop"])
}

/// #10775: Trakt's own totals were all 0 for an account with a history.
@Test func zeroTotalsAreCountedFromTheHistory() async throws {
    let server = FakeTrakt { _ in (200, Data()) }
    let (account, _) = makeAccount(server, tokens: TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: start.addingTimeInterval(9_000_000), username: "u"))
    func row(_ id: Int, _ season: Int?, _ number: Int) -> [String: Any] {
        var row: [String: Any] = ["id": id, "watched_at": "2026-12-27T06:18:00.000Z", "type": season == nil ? "movie" : "episode"]
        row[season == nil ? "movie" : "show"] = ["title": "T", "ids": ["tmdb": 5]] as [String: Any]
        if let season { row["episode"] = ["season": season, "number": number] }
        return row
    }
    server.answer { request in
        let url = request.url!
        if url.path.hasSuffix("/settings") { return (200, json(["user": ["username": "u"]])) }
        if url.path.hasSuffix("/stats") { return (200, json(["movies": ["watched": 0], "shows": ["watched": 0], "episodes": ["watched": 0]])) }
        // Shorter pages than asked for, and the first episode watched twice.
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value
        return (200, json(page == "1" ? [row(1, 3, 3), row(2, 3, 2)] : page == "2" ? [row(3, 3, 3), row(4, nil, 0)] : []))
    }
    let overview = try await account.overview()
    #expect(overview.movies == 1 && overview.shows == 1 && overview.episodes == 2)
}

@Test func aRefusedRefreshSignsOut() async {
    let server = FakeTrakt { request in request.url!.path == "/oauth/token" ? (401, Data()) : (201, Data()) }
    let (account, store) = makeAccount(server, tokens: TraktTokens(accessToken: "old", refreshToken: "r1", expiresAt: start))
    await #expect(throws: TraktAccount.Failure.signedOut) { try await account.send("scrobble/start", json: Data()) }
    #expect(store.load() == nil)
    // Offline during a refresh keeps the account.
    let offline = FakeTrakt { _ in (-1, Data()) }
    let (kept, keptStore) = makeAccount(offline, tokens: TraktTokens(accessToken: "old", refreshToken: "r1", expiresAt: start))
    await #expect(throws: (any Error).self) { try await kept.send("scrobble/start", json: Data()) }
    #expect(keptStore.load() != nil)
}

@Test func scrobbleBodiesNameTheVideoByTMDB() throws {
    let movie = try #require(JSONSerialization.jsonObject(with: TraktScrobble.body(.movie(tmdb: 603), progress: 12.3456)) as? [String: Any])
    #expect((movie["movie"] as? [String: Any])?["ids"] as? [String: Int] == ["tmdb": 603])
    #expect(movie["progress"] as? Double == 12.35 && movie["show"] == nil)

    let episode = try #require(JSONSerialization.jsonObject(with: TraktScrobble.body(.episode(show: 1399, season: 1, number: 3), progress: 140)) as? [String: Any])
    #expect((episode["show"] as? [String: Any])?["ids"] as? [String: Int] == ["tmdb": 1399])
    #expect(episode["episode"] as? [String: Int] == ["season": 1, "number": 3])
    #expect(episode["progress"] as? Double == 100)

    #expect(TraktScrobble.progress(position: 30, duration: 120) == 25)
    #expect(TraktScrobble.progress(position: 30, duration: .nan) == nil)
    #expect(TraktScrobble.progress(position: 30, duration: 0) == nil)
}

private func makeScrobbler(_ server: FakeTrakt, incognito: Incognito, queue: URL, signedIn: Bool = true, now: Date = start) -> TraktScrobbler {
    let tokens = signedIn ? TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: start.addingTimeInterval(86400 * 30)) : nil
    let (account, _) = makeAccount(server, tokens: tokens, now: now)
    return TraktScrobbler(account: account, incognito: incognito, queueURL: queue, resolve: { _ in .movie(tmdb: 603) }, now: { now })
}
private func freshIncognito(on: Bool = false) throws -> Incognito {
    let incognito = Incognito(defaults: try #require(UserDefaults(suiteName: "trakt-\(UUID().uuidString)")))
    incognito.isOn = on
    return incognito
}
private let playback = TraktPlayback(matchKey: "src|1", episodeName: "正片")

@Test func incognitoSendsNothing() async throws {
    let server = FakeTrakt { _ in (201, Data()) }
    let queue = FileManager.default.temporaryDirectory.appending(path: "trakt-\(UUID().uuidString).json")
    let incognito = try freshIncognito(on: true)
    let scrobbler = makeScrobbler(server, incognito: incognito, queue: queue)
    await scrobbler.process(.init(action: .start, playback: playback, progress: 10))
    await scrobbler.process(.init(action: .stop, playback: playback, progress: 90))
    #expect(server.requests.isEmpty)
    incognito.isOn = false
    await scrobbler.process(.init(action: .start, playback: playback, progress: 10))
    #expect(server.paths == ["/scrobble/start"])
    #expect(body(server.requests[0])["progress"] as? Double == 10)
}

// MARK: The account's page

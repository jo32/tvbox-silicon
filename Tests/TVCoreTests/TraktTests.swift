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

@Test func traktNeedsOnlyAClientID() {
    #expect(Trakt.Credentials(clientID: "") == nil)
    #expect(Trakt.Credentials(info: nil) == nil)
    // A build setting that never expanded is no ID.
    #expect(Trakt.Credentials(info: ["YingxiaTraktClientID": "$(TRAKT_CLIENT_ID)"]) == nil)
    #expect(Trakt.Credentials(info: ["YingxiaTraktClientID": " id "])?.clientID == "id")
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

@Test func signingInSavesTheTokensAndTheName() async throws {
    let server = FakeTrakt { request in
        switch request.url!.path {
        case "/oauth/device/code": (200, json(["device_code": "dev", "user_code": "ABCD1234", "verification_url": "https://trakt.tv/activate",
                                               "expires_in": 600, "interval": 5]))
        case "/oauth/device/token": (400, Data())
        case "/users/settings": (200, json(["user": ["username": "yingxia-fan"]]))
        default: (404, Data())
        }
    }
    let (account, store) = makeAccount(server)
    var flow = try await account.startSignIn()
    #expect(flow.code.userCode == "ABCD1234" && flow.code.verificationURL.absoluteString == "https://trakt.tv/activate")
    let first = server.requests[0]
    #expect(first.url?.host == "auth.trakt.tv")
    #expect(body(first) as? [String: String] == ["client_id": "client"])
    #expect(first.value(forHTTPHeaderField: "trakt-api-key") == "client" && first.value(forHTTPHeaderField: "trakt-api-version") == "2")

    flow = await account.poll(flow)
    #expect(flow.state == .waiting && store.load() == nil)
    let poll = server.requests[1]
    #expect(poll.url?.host == "auth.trakt.tv")
    #expect(body(poll) as? [String: String] == ["code": "dev", "client_id": "client"])

    server.answer { request in
        switch request.url!.path {
        case "/oauth/device/token": (200, tokenJSON("access", "refresh"))
        case "/users/settings": (200, json(["user": ["username": "yingxia-fan"]]))
        default: (404, Data())
        }
    }
    flow = await account.poll(flow)
    #expect(flow.state == .approved)
    let saved = try #require(store.load())
    #expect(saved.accessToken == "access" && saved.refreshToken == "refresh" && saved.username == "yingxia-fan")
    #expect(saved.expiresAt == start.addingTimeInterval(86400))
    #expect(server.requests.last?.url?.host == "api.trakt.tv")
    #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer access")
    #expect(await account.isSignedIn)
}

@Test func signOutForgetsAndRevokes() async throws {
    let server = FakeTrakt { _ in (200, Data()) }
    let (account, store) = makeAccount(server, tokens: TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: start.addingTimeInterval(9999)))
    await account.signOut()
    #expect(store.load() == nil)
    #expect(!(await account.isSignedIn))
    #expect(server.paths == ["/oauth/revoke"])
    let request = try #require(server.requests.first)
    #expect(request.url?.host == "auth.trakt.tv")
    #expect(body(request) as? [String: String] == ["token": "a", "client_id": "client"])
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

@Test func scrobbleItemsComeFromTheTMDBMatch() {
    let movie = TMDBMatch.Match(mediaType: .movie, id: 603, season: nil, numbering: .season, offset: nil, confidence: 1, unmatched: "")
    #expect(TraktScrobble.item(match: movie, details: nil, episodeName: "正片") == .movie(tmdb: 603))
    let show = TMDBMatch.Match(mediaType: .tv, id: 1399, season: 2, numbering: .season, offset: nil, confidence: 1, unmatched: "")
    #expect(TraktScrobble.item(match: show, details: nil, episodeName: "第05集") == .episode(show: 1399, season: 2, number: 5))
    // An episode without a number can't be named.
    #expect(TraktScrobble.item(match: show, details: nil, episodeName: "花絮") == nil)
    #expect(TraktScrobble.Item(spec: "episode:1399:1:3") == .episode(show: 1399, season: 1, number: 3))
    #expect(TraktScrobble.Item(spec: "movie:603") == .movie(tmdb: 603))
    #expect(TraktScrobble.Item(spec: "movie:x") == nil && TraktScrobble.Item(spec: "show:1") == nil)
}

@Test func playerEventsBecomeOneScrobbleEach() {
    var session = TraktScrobbleSession()
    // Nothing to pause or stop before it played.
    #expect(session.next(.paused, progress: 0) == nil)
    #expect(session.next(.closed, progress: 0) == nil)
    #expect(session.next(.playing, progress: 0) == .start)
    // Playing again after buffering is no new start.
    #expect(session.next(.playing, progress: 5) == nil)
    #expect(session.next(.paused, progress: 40) == .pause)
    #expect(session.next(.paused, progress: 40) == nil)
    #expect(session.next(.playing, progress: 40) == .start)
    // The pause as the video ends says nothing; the end does.
    #expect(session.next(.paused, progress: 100) == nil)
    #expect(session.next(.ended, progress: 100) == .stop)
    #expect(session.next(.closed, progress: 100) == nil)
    // Played again from the start (looping).
    #expect(session.next(.playing, progress: 0) == .start)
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

@Test func signedOutSendsNothing() async throws {
    let server = FakeTrakt { _ in (201, Data()) }
    let queue = FileManager.default.temporaryDirectory.appending(path: "trakt-\(UUID().uuidString).json")
    let scrobbler = makeScrobbler(server, incognito: try freshIncognito(), queue: queue, signedIn: false)
    await scrobbler.process(.init(action: .start, playback: playback, progress: 10))
    #expect(server.requests.isEmpty)
}

@Test func aFailedStopIsTriedOnceMoreWithTheNextScrobble() async throws {
    let server = FakeTrakt { _ in (-1, Data()) }
    let queue = FileManager.default.temporaryDirectory.appending(path: "trakt-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: queue) }
    let scrobbler = makeScrobbler(server, incognito: try freshIncognito(), queue: queue)
    // Offline: the start is let go, the stop waits on disk.
    await scrobbler.process(.init(action: .start, playback: playback, progress: 10))
    await scrobbler.process(.init(action: .stop, playback: playback, progress: 95))
    #expect(await scrobbler.queued().map(\.action) == [.stop])
    #expect(FileManager.default.fileExists(atPath: queue.path))

    // Still failing: tried once more, then dropped; the new pause takes its place.
    await scrobbler.process(.init(action: .pause, playback: playback, progress: 20))
    #expect(server.paths.suffix(2) == ["/scrobble/stop", "/scrobble/pause"])
    #expect(await scrobbler.queued().map(\.action) == [.pause])

    server.answer { _ in (201, Data()) }
    await scrobbler.process(.init(action: .start, playback: playback, progress: 20))
    #expect(server.paths.suffix(2) == ["/scrobble/pause", "/scrobble/start"])
    #expect(await scrobbler.queued().isEmpty)
}

@Test func whatTraktTurnsDownIsNotQueued() async throws {
    let queue = FileManager.default.temporaryDirectory.appending(path: "trakt-\(UUID().uuidString).json")
    for (status, queued) in [(404, false), (409, false), (422, false), (429, true), (503, true)] {
        let server = FakeTrakt { _ in (status, Data()) }
        let scrobbler = makeScrobbler(server, incognito: try freshIncognito(), queue: queue)
        let outcome = await scrobbler.send(.stop, .movie(tmdb: 603), progress: 90)
        #expect((outcome == .retry) == queued, "status \(status)")
    }
}

// MARK: The account's page

private func watch(_ id: Int, _ date: String, movie: Int? = nil, show: Int? = nil, episode: Int = 1) -> [String: Any] {
    let work: [String: Any] = ["title": "Title \(movie ?? show ?? 0)", "year": 2024, "ids": ["trakt": 9, "tmdb": movie ?? show ?? 0],
                               "images": ["poster": ["walter-r2.trakt.tv/images/p.jpg.webp"]]]
    var row: [String: Any] = ["id": id, "watched_at": date, "action": "scrobble", "type": movie == nil ? "episode" : "movie"]
    row[movie == nil ? "show" : "movie"] = work
    if movie == nil { row["episode"] = ["season": 2, "number": episode, "title": "E"] }
    return row
}

@Test func traktHistoryIsReadPageByPage() async throws {
    let server = FakeTrakt { _ in (200, json([watch(3, "2026-12-28T01:00:00.000Z", show: 7, episode: 4), watch(2, "2026-12-27T20:00:00Z", movie: 603),
                                              ["id": 1, "type": "episode"]])) }
    let (account, _) = makeAccount(server, tokens: TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture))
    let answer = try await account.history(page: 2)
    #expect(answer.isLast)
    #expect(answer.watches.map(\.id) == [3, 2])
    #expect(answer.watches[0].season == 2 && answer.watches[0].number == 4 && answer.watches[0].tmdb == 7 && !answer.watches[0].isMovie)
    #expect(answer.watches[1].isMovie && answer.watches[1].poster?.absoluteString == "https://walter-r2.trakt.tv/images/p.jpg.webp")
    let url = try #require(server.requests.first?.url)
    #expect(url.path == "/sync/history")
    #expect(url.query()?.contains("page=2") == true && url.query()?.contains("extended=images") == true)
}

@Test func traktHistoryIsGroupedByDayAndByTitle() throws {
    let rows = [watch(4, "2026-12-28T10:00:00Z", show: 7, episode: 2), watch(3, "2026-12-28T09:00:00Z", show: 7), watch(2, "2026-12-27T09:00:00Z", movie: 7)]
    let history = rows.compactMap(TraktWatch.init)
    // A movie and a series may share a number.
    #expect(TraktWatch.latest(history).map(\.id) == [4, 2])
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    #expect(TraktWatch.days(history, calendar: calendar).map { $0.watches.map(\.id) } == [[4, 3], [2]])
}

@Test func traktTotalsLeaveOutWhatIsntAnswered() async throws {
    let server = FakeTrakt { request in
        request.url!.path == "/users/settings"
            ? (200, json(["user": ["username": "me", "images": ["avatar": ["full": "https://trakt.tv/a.jpg"]]]])) : (500, Data())
    }
    let (account, _) = makeAccount(server, tokens: TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture))
    #expect(try await account.overview() == TraktOverview(avatar: URL(string: "https://trakt.tv/a.jpg")))
    server.answer { _ in (200, json(["movies": ["watched": 12, "plays": 14], "shows": ["watched": 3], "episodes": ["watched": 40]])) }
    let overview = try await account.overview()
    #expect(overview.movies == 12 && overview.shows == 3 && overview.episodes == 40)
}

/// The totals are asked under the account's own name, as Trakt documents them: `users/me/stats` answered
/// all zeros for the reporter of #10775, so a zero answer there must not be what the page shows. Settings
/// without a name keep the `me` path.
@Test func traktTotalsAreAskedUnderTheAccountsName() async throws {
    let server = FakeTrakt { request in
        switch request.url!.path {
        case "/users/settings": (200, json(["user": ["username": "yingxia-fan"]]))
        case "/users/yingxia-fan/stats": (200, json(["movies": ["watched": 12], "shows": ["watched": 3], "episodes": ["watched": 40]]))
        default: (200, json(["movies": ["watched": 0], "shows": ["watched": 0], "episodes": ["watched": 0]]))
        }
    }
    let (account, _) = makeAccount(server, tokens: TraktTokens(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture))
    let overview = try await account.overview()
    #expect(overview.movies == 12 && overview.shows == 3 && overview.episodes == 40)
    #expect(server.paths == ["/users/settings", "/users/yingxia-fan/stats"])
    server.answer { request in
        request.url!.path == "/users/settings" ? (200, json(["user": [:]])) : (200, json(["movies": ["watched": 1]]))
    }
    #expect(try await account.overview().movies == 1)
    #expect(server.paths.last == "/users/me/stats")
}

/// The page reads the history again only once Trakt took a stop: not at a start, and not when it couldn't be reached.
@Test func traktTellsThePageOnceSomethingWasWatched() async throws {
    let server = FakeTrakt { _ in (201, Data()) }
    let scrobbler = makeScrobbler(server, incognito: try freshIncognito(), queue: FileManager.default.temporaryDirectory.appending(path: "trakt-\(UUID().uuidString).json"))
    let told = NSLock(), count = Counter()
    // Other tests stop videos too: only what this scrobbler says counts.
    let observer = NotificationCenter.default.addObserver(forName: .traktHistoryChanged, object: scrobbler, queue: nil) { _ in told.withLock { count.value += 1 } }
    defer { NotificationCenter.default.removeObserver(observer) }
    #expect(await scrobbler.send(.start, .movie(tmdb: 603), progress: 1) == .done)
    #expect(told.withLock { count.value } == 0)
    #expect(await scrobbler.send(.stop, .movie(tmdb: 603), progress: 96) == .done)
    #expect(told.withLock { count.value } == 1)
    server.answer { _ in (503, Data()) }
    #expect(await scrobbler.send(.stop, .movie(tmdb: 603), progress: 96) == .retry)
    #expect(told.withLock { count.value } == 1)
}
private final class Counter: @unchecked Sendable { var value = 0 }

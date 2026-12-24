import Foundation
import Testing
@testable import TVCore

/// Plex sign-in with a link code, and watch progress on Plex, Emby and Jellyfin servers (#3658), against a stub that
/// answers as plex.tv, a Plex server and an Emby server do. Nothing here reaches plex.tv.
@Suite(.serialized) struct MediaServerSyncTests {
    let plexTV = URL(string: "http://plextv.test")!
    let pin = PlexLink.PIN(id: 77, code: "AB12", expiresAt: Date(timeIntervalSince1970: 1_000_900))

    // MARK: The link code

    @Test func aCodeIsAskedForWithTheAppsIdentity() async throws {
        SyncStub.reset()
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        let pin = try await link.requestPIN(now: Date(timeIntervalSince1970: 1_000_000))
        #expect(pin == PlexLink.PIN(id: 77, code: "AB12", expiresAt: Date(timeIntervalSince1970: 1_000_900)))
        #expect(SyncStub.calls == ["POST plextv.test/api/v2/pins?strong=false"])
        let headers = SyncStub.headers.last ?? [:]
        #expect(headers["X-Plex-Product"] == "Yingxia" && headers["X-Plex-Client-Identifier"] == Plex.clientID)
        #expect(headers["X-Plex-Token"] == nil)
    }

    @Test func theWaitAsksEveryTwoSecondsUntilTheCodeCarriesAToken() async throws {
        SyncStub.reset(); SyncStub.linkAfter = 3
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        let sleeps = Sleeps()
        let token = try await link.waitForToken(pin, now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { await sleeps.add($0) })
        #expect(token == "account-token")
        #expect(await sleeps.all == [.seconds(2), .seconds(2)])
        #expect(SyncStub.calls == Array(repeating: "GET plextv.test/api/v2/pins/77?code=AB12", count: 3))
    }

    @Test func aCodeThatExpiresOrIsForgottenEndsTheWait() async throws {
        SyncStub.reset(); SyncStub.linkAfter = 1000
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        // Past its expiry: no token comes.
        let clock = Clock(start: Date(timeIntervalSince1970: 1_000_000))
        await #expect(throws: PlexLink.Failure.expired) {
            try await link.waitForToken(pin, now: { clock.now }, sleep: { _ in clock.advance(300) })
        }
        // Asked at 0, 5 and 10 minutes: at ten the app stops waiting.
        #expect(SyncStub.calls.count == 3)
        // plex.tv no longer knows the code.
        SyncStub.reset()
        let gone = PlexLink.PIN(id: 404, code: "ZZZZ", expiresAt: .distantFuture)
        await #expect(throws: PlexLink.Failure.expired) {
            try await link.waitForToken(gone, now: { Date() }, sleep: { _ in })
        }
    }

    @Test func cancellingTheWaitStopsAsking() async throws {
        SyncStub.reset(); SyncStub.linkAfter = 1000
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        let pin = self.pin
        let task = Task { try await link.waitForToken(pin, now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { try await Task.sleep(for: .milliseconds(20 * $0.components.seconds)) }) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let asked = SyncStub.calls.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(SyncStub.calls.count == asked && asked >= 1)
    }

    @Test func thePollStepsThroughItsAnswers() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var poll = PlexPINPoll(pin: pin, started: start, timeout: 600)
        #expect(poll.next(.pending, now: start) == .wait)
        #expect(poll.next(.token(""), now: start) == .wait)
        // A failure now and then is asked about again; five in a row end it.
        for _ in 0..<4 { #expect(poll.next(.failed("offline"), now: start) == .wait) }
        #expect(poll.next(.pending, now: start) == .wait)
        for _ in 0..<4 { #expect(poll.next(.failed("offline"), now: start) == .wait) }
        #expect(poll.next(.failed("offline"), now: start) == .failed("offline"))
        var fresh = PlexPINPoll(pin: pin, started: start, timeout: 600)
        #expect(fresh.next(.token("t"), now: start.addingTimeInterval(599)) == .linked("t"))
        // The app stops waiting after ten minutes, before the code's own expiry (15 minutes here).
        #expect(fresh.next(.pending, now: start.addingTimeInterval(600)) == .expired)
        #expect(fresh.next(.gone, now: start) == .expired)
    }

    // MARK: Servers and their addresses

    @Test func theAccountsServersListOwnedFirstWithTheirTokens() async throws {
        SyncStub.reset()
        let servers = try await PlexLink(session: SyncStub.session, base: plexTV).servers(token: "account-token")
        #expect(SyncStub.calls == ["GET plextv.test/api/v2/resources?includeHttps=1&includeRelay=1"])
        #expect(SyncStub.headers.last?["X-Plex-Token"] == "account-token")
        // The player and the server without addresses aren't listed; the shared server follows the owned one.
        #expect(servers.map(\.name) == ["Home", "Friend"])
        #expect(servers[0].accessToken == "home-token" && servers[0].owned && servers[1].accessToken == "friend-token")
        #expect(servers[0].connections.count == 5)
    }

    @Test func addressesRankLocalSecureFirstAndTheRelayLast() {
        let relay = PlexLink.Connection(uri: "https://relay.plex.direct:8443", local: false, relay: true)
        let remoteHTTP = PlexLink.Connection(uri: "http://203.0.113.5:32400", local: false)
        let remoteTLS = PlexLink.Connection(uri: "https://203-0-113-5.abc.plex.direct:32400", local: false)
        let lanHTTP = PlexLink.Connection(uri: "http://192.168.1.10:32400/", local: true)
        let lanTLS6 = PlexLink.Connection(uri: "https://fd00--1.abc.plex.direct:32400", local: true, ipv6: true)
        let lanTLS = PlexLink.Connection(uri: "https://192-168-1-10.abc.plex.direct:32400", local: true)
        let all = [relay, remoteHTTP, remoteTLS, lanHTTP, lanTLS6, lanTLS]
        #expect(PlexLink.ranked(all, httpsRequired: false) == [lanTLS, lanTLS6, lanHTTP, remoteTLS, remoteHTTP, relay])
        #expect(PlexLink.ranked(all, httpsRequired: true) == [lanTLS, lanTLS6, remoteTLS, relay])
        #expect(lanHTTP.uri == "http://192.168.1.10:32400" && lanHTTP.kind == .local && relay.kind == .relay)
    }

    @Test func theBestAddressThatAnswersIsPicked() async throws {
        SyncStub.reset()
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        let servers = try await link.servers(token: "account-token")
        // The plex.direct name doesn't resolve here (as behind a router that blocks it): the LAN address answers.
        let home = try await link.connection(for: servers[0], wait: 2)
        #expect(home.uri == "http://lan.test:32400")
        let saved = PlexLink.saved(servers[0], at: home, id: "keep")
        #expect(saved.id == "keep" && saved.isPlex && saved.address == "http://lan.test:32400" && saved.password == "home-token")
        // Only the relay answers for the shared server.
        #expect(try await link.connection(for: servers[1], wait: 2).relay)
        // Nothing answers.
        let dark = PlexLink.Server(id: "x", name: "Dark", owned: true, accessToken: "t",
                                   connections: [PlexLink.Connection(uri: "http://down.test:32400", local: true)])
        await #expect(throws: PlexLink.Failure.unreachable("Dark")) { try await link.connection(for: dark, wait: 2) }
    }

    // MARK: Progress reports

    @Test func reportsStartEveryTenSecondsOnPauseAndOnStop() {
        var session = MediaServerReportSession()
        let t0 = Date(timeIntervalSince1970: 0)
        // Nothing before it plays, nor for a pause then.
        #expect(session.next(.paused, position: 0, duration: 100, now: t0) == nil)
        #expect(session.next(.tick, position: 0, duration: 100, now: t0) == nil)
        #expect(session.next(.playing, position: 3, duration: 100, now: t0)?.event == .start)
        #expect(session.next(.playing, position: 3, duration: 100, now: t0) == nil)
        #expect(session.next(.tick, position: 12, duration: 100, now: t0.addingTimeInterval(9)) == nil)
        #expect(session.next(.tick, position: 13, duration: 100, now: t0.addingTimeInterval(10)) == MediaServerReport(event: .progress, position: 13, duration: 100))
        #expect(session.next(.paused, position: 15, duration: 100, now: t0.addingTimeInterval(12))?.event == .pause)
        #expect(session.next(.paused, position: 15, duration: 100, now: t0.addingTimeInterval(13)) == nil)
        #expect(session.next(.tick, position: 15, duration: 100, now: t0.addingTimeInterval(30)) == nil)
        #expect(session.next(.playing, position: 15, duration: 100, now: t0.addingTimeInterval(31))?.event == .resume)
        // Past 90%: the report marks it watched, once.
        #expect(session.next(.tick, position: 91, duration: 100, now: t0.addingTimeInterval(41)) == MediaServerReport(event: .progress, position: 91, duration: 100, watched: true))
        #expect(session.next(.tick, position: 95, duration: 100, now: t0.addingTimeInterval(51))?.watched == false)
        // The pause as it ends says nothing; the end says stop, at the end.
        #expect(session.next(.paused, position: 99.5, duration: 100, now: t0.addingTimeInterval(60)) == nil)
        #expect(session.next(.ended, position: 99.5, duration: 100, now: t0.addingTimeInterval(60)) == MediaServerReport(event: .stop, position: 100, duration: 100))
        #expect(session.next(.closed, position: 100, duration: 100, now: t0.addingTimeInterval(61)) == nil)
        // A live stream has no length to report against.
        var live = MediaServerReportSession()
        #expect(live.next(.playing, position: 3, duration: .nan, now: t0) == nil)
    }

    @Test func plexHearsATimelineAndAScrobbleAtNinetyPercent() {
        let playing = Plex.requests(id: "23", MediaServerReport(event: .progress, position: 12.5, duration: 1320))
        #expect(playing.map(\.0) == ["/:/timeline"])
        #expect(playing[0].1.map { "\($0)=\($1)" } == ["ratingKey=23", "key=/library/metadata/23", "state=playing", "time=12500", "duration=1320000"])
        #expect(Plex.requests(id: "23", MediaServerReport(event: .pause, position: 1, duration: 2))[0].1[2] == ("state", "paused"))
        let done = Plex.requests(id: "23", MediaServerReport(event: .stop, position: 1200, duration: 1320, watched: true))
        #expect(done.map(\.0) == ["/:/timeline", "/:/scrobble"])
        #expect(done[0].1[2] == ("state", "stopped"))
        #expect(done[1].1.map { "\($0)=\($1)" } == ["identifier=com.plexapp.plugins.library", "key=23"])
    }

    @Test func embyHearsSessionsPlayingProgressAndStopped() {
        func body(_ event: MediaServerReport.Event) -> (String, String) {
            let (path, data) = Emby.request(id: "e1", MediaServerReport(event: event, position: 61.25, duration: 1000))
            return (path, String(decoding: data, as: UTF8.self))
        }
        #expect(body(.start) == ("/Sessions/Playing", #"{"CanSeek":true,"IsPaused":false,"ItemId":"e1","PlayMethod":"DirectPlay","PositionTicks":612500000}"#))
        #expect(body(.progress) == ("/Sessions/Playing/Progress", #"{"CanSeek":true,"EventName":"TimeUpdate","IsPaused":false,"ItemId":"e1","PlayMethod":"DirectPlay","PositionTicks":612500000}"#))
        #expect(body(.pause).1.contains(#""EventName":"Pause","IsPaused":true"#))
        #expect(body(.resume).1.contains(#""EventName":"Unpause","IsPaused":false"#))
        #expect(body(.stop) == ("/Sessions/Playing/Stopped", #"{"ItemId":"e1","PositionTicks":612500000}"#))
    }

    @Test func reportsReachTheServersInOrder() async throws {
        SyncStub.reset()
        let plex = Plex(session: SyncStub.session)
        let server = AListServer(id: "p", name: "Plex", address: "http://pms.test:32400", password: "home-token", kind: .plex)
        try await plex.report(server, id: "23", MediaServerReport(event: .stop, position: 95, duration: 100, watched: true))
        #expect(SyncStub.calls == ["GET pms.test/:/timeline?ratingKey=23&key=/library/metadata/23&state=stopped&time=95000&duration=100000",
                                   "GET pms.test/:/scrobble?identifier=com.plexapp.plugins.library&key=23"])
        #expect(SyncStub.headers.allSatisfy { $0["X-Plex-Token"] == "home-token" })

        SyncStub.reset()
        let emby = Emby(session: SyncStub.session)
        let jellyfin = AListServer(id: "j", name: "Jellyfin", address: "http://emby.test:8096", username: "me", password: "pw", kind: .emby)
        try await emby.report(jellyfin, id: "e1", MediaServerReport(event: .start, position: 0, duration: 100))
        try await emby.report(jellyfin, id: "e1", MediaServerReport(event: .stop, position: 50, duration: 100))
        #expect(SyncStub.calls == ["POST emby.test/Users/AuthenticateByName", "POST emby.test/Sessions/Playing", "POST emby.test/Sessions/Playing/Stopped"])
        #expect(SyncStub.bodies.last.map { String(decoding: $0, as: UTF8.self) } == #"{"ItemId":"e1","PositionTicks":500000000}"#)
        #expect(SyncStub.headers.last?["X-Emby-Token"] == "emby-token")
    }

    @Test func theReporterSendsInOrderAndNothingInIncognito() async throws {
        let sent = Sent()
        let incognito = Incognito(defaults: UserDefaults(suiteName: "MediaServerSyncTests")!)
        incognito.isOn = false
        let reporter = MediaServerReporter(incognito: incognito) { item, report in await sent.add("\(item.id) \(report.event.rawValue)") }
        let item = MediaServerItem(server: AListServer(name: "P", address: "http://pms.test", kind: .plex), id: "9")
        reporter.report(MediaServerReport(event: .start, position: 0, duration: 10), for: item)
        reporter.report(MediaServerReport(event: .stop, position: 5, duration: 10), for: item)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await sent.all == ["9 start", "9 stop"])
        incognito.isOn = true
        reporter.report(MediaServerReport(event: .start, position: 0, duration: 10), for: item)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await sent.all.count == 2)
        incognito.isOn = false
    }

    // MARK: Where an item starts

    @Test func theServersPositionIsReadAsEachServerKeepsIt() throws {
        let plex = Plex.state(["viewOffset": 754_000, "duration": 1_320_000, "lastViewedAt": 1_700_000_000, "viewCount": 1])
        #expect(plex == MediaServerState(position: 754, duration: 1320, watched: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(Plex.state(["viewCount": 2]).watched && Plex.state([:]) == MediaServerState(position: 0))
        let emby = Emby.state(["RunTimeTicks": 13_200_000_000, "UserData": ["PlaybackPositionTicks": 7_540_000_000, "Played": false,
                                                                          "LastPlayedDate": "2023-11-14T22:13:20.1234567Z"]])
        #expect(emby.position == 754 && emby.duration == 1320 && !emby.watched)
        let whole = Date(timeIntervalSince1970: 1_700_000_000)
        let played = try #require(emby.updatedAt)
        #expect(abs(played.timeIntervalSince(whole) - 0.1234567) < 0.000001)
        #expect(Emby.date("2023-11-14T22:13:20.0000000+00:00") == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(Emby.date("2023-11-14T22:13:20Z") == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func embyFractionsKeepTheClockSlackBoundaryAndTimeZone() throws {
        let whole = Date(timeIntervalSince1970: 1_700_000_000)
        let utc = try #require(Emby.date("2023-11-14T22:13:20.7500000Z"))
        #expect(utc.timeIntervalSince(whole) == 0.75)
        #expect(Emby.date("2023-11-15T06:13:20.7500000+08:00") == utc)
        #expect(Emby.date("2023-11-14T17:13:20.7500000-05:00") == utc)
        #expect(Emby.date("2023-11-15T06:13:20+08:00") == whole)
        #expect(Emby.date("2023-11-14T22:13:20.Z") == nil)
        #expect(Emby.date("2023-11-14T22:13:20.abcZ") == nil)
        #expect(Emby.date("2023-11-14T22:13:20.7500000") == nil)

        let emby = Emby.state(["RunTimeTicks": 13_000_000_000, "UserData": [
            "PlaybackPositionTicks": 6_000_000_000, "LastPlayedDate": "2023-11-14T22:13:20.7500000Z"
        ]])
        // The server is 60.75 s newer; stripping the fraction would leave the older local position.
        #expect(MediaServerResume.position(local: 120, localDate: whole.addingTimeInterval(-60), server: emby) == 600)
        // Exactly 60 seconds is still inside the same slack, so the device's position wins.
        #expect(MediaServerResume.position(local: 120, localDate: utc.addingTimeInterval(-60), server: emby) == 120)
    }

    @Test func theNewerPositionWinsAndTheServersCountsWhenThereIsNoneHere() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let server = MediaServerState(position: 600, duration: 1300, updatedAt: now)
        // Nothing here: the server's.
        #expect(MediaServerResume.position(local: nil, localDate: nil, server: server) == 600)
        // No answer from the server: this device's.
        #expect(MediaServerResume.position(local: 120, localDate: now, server: nil) == 120)
        // Played here more recently, or within the clocks' slack: this device's.
        #expect(MediaServerResume.position(local: 120, localDate: now.addingTimeInterval(5), server: server) == 120)
        #expect(MediaServerResume.position(local: 120, localDate: now.addingTimeInterval(-30), server: server) == 120)
        // Played elsewhere since: the server's.
        #expect(MediaServerResume.position(local: 120, localDate: now.addingTimeInterval(-3600), server: server) == 600)
        // Finished here long ago, part-watched elsewhere since: the server's; the other way round, from the start.
        #expect(MediaServerResume.position(local: 0, localDate: now.addingTimeInterval(-3600), server: server) == 600)
        let watched = MediaServerState(position: 0, duration: 1300, watched: true, updatedAt: now)
        #expect(MediaServerResume.position(local: 120, localDate: now.addingTimeInterval(-3600), server: watched) == nil)
        // A position with no date (a download's) stays.
        #expect(MediaServerResume.position(local: 120, localDate: nil, server: server) == 120)
        // The server's first seconds, or its last 5%, are a start.
        #expect(MediaServerResume.position(local: nil, localDate: nil, server: MediaServerState(position: 3, updatedAt: now)) == nil)
        #expect(MediaServerResume.position(local: nil, localDate: nil, server: MediaServerState(position: 1290, duration: 1300, updatedAt: now)) == nil)
    }

    @Test func theItemPlayingIsKnownByItsAddress() throws {
        let plex = AListServer(id: "sync-p", name: "Plex", address: "http://pms.test:32400", password: "t", kind: .plex)
        let stream = URL(string: "http://pms.test:32400/library/parts/1/file.mp4?X-Plex-Token=t")!
        #expect(MediaServerPlayback.item(for: stream) == nil)
        MediaServerPlayback.remember(stream, MediaServerItem(server: plex, id: "23"))
        #expect(MediaServerPlayback.item(for: stream)?.id == "23")
        #expect(MediaServerItem(drive: .alist(plex), id: "5")?.id == "5")
        #expect(MediaServerItem(drive: .alist(AListServer(name: "A", address: "http://a.test")), id: "5") == nil)
        #expect(MediaServerItem(drive: .quark, id: "5") == nil)
    }

    @Test func listsMarkWhatTheServerSaysWasWatched() {
        let plex = AListServer(name: "Plex", address: "http://pms.test:32400", password: "t", kind: .plex)
        #expect(Plex.file(["ratingKey": "1", "type": "movie", "title": "A", "viewCount": 1], server: plex)?.watched == true)
        #expect(Plex.file(["ratingKey": "1", "type": "movie", "title": "A"], server: plex)?.watched == nil)
        #expect(Plex.file(["ratingKey": "2", "type": "show", "title": "S", "leafCount": 3, "viewedLeafCount": 3], server: plex)?.watched == true)
        #expect(Plex.file(["ratingKey": "2", "type": "season", "title": "S", "leafCount": 3, "viewedLeafCount": 2], server: plex)?.watched == nil)
        let emby = AListServer(name: "Emby", address: "http://emby.test", kind: .emby)
        #expect(Emby.file(["Id": "1", "Name": "A", "Type": "Movie", "MediaType": "Video", "UserData": ["Played": true]], server: emby)?.watched == true)
        #expect(Emby.file(["Id": "1", "Name": "A", "Type": "Movie", "MediaType": "Video", "UserData": ["Played": false]], server: emby)?.watched == nil)
    }
}

private actor Sleeps {
    var all: [Duration] = []
    func add(_ duration: Duration) { all.append(duration) }
}

private actor Sent {
    var all: [String] = []
    func add(_ line: String) { all.append(line) }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(start: Date) { date = start }
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

/// plex.tv, a Plex server (`pms.test`, `lan.test`), a relay, and an Emby server (`emby.test`). `x.plex.direct` and
/// `down.test` don't answer.
final class SyncStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [String] = []
    nonisolated(unsafe) private static var sentHeaders: [[String: String]] = []
    nonisolated(unsafe) private static var sentBodies: [Data] = []
    nonisolated(unsafe) private static var polls = 0
    nonisolated(unsafe) static var linkAfter = 3
    static var calls: [String] { lock.withLock { log } }
    static var headers: [[String: String]] { lock.withLock { sentHeaders } }
    static var bodies: [Data] { lock.withLock { sentBodies } }
    static func reset() { lock.withLock { log = []; sentHeaders = []; sentBodies = []; polls = 0; linkAfter = 3 } }
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SyncStub.self]
        return URLSession(configuration: configuration)
    }()
    static let hosts: Set<String> = ["plextv.test", "pms.test", "lan.test", "relay.test", "emby.test", "down.test", "x.plex.direct"]

    override class func canInit(with request: URLRequest) -> Bool { hosts.contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        let host = url.host() ?? ""
        if host == "down.test" || host == "x.plex.direct" {
            client.urlProtocol(self, didFailWithError: URLError(.cannotFindHost)); return
        }
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
        }
        let (status, answer): (Int, Any) = Self.lock.withLock {
            let line = "\(request.httpMethod ?? "-") \(host)\(url.path)\(url.query.map { "?" + ($0.removingPercentEncoding ?? $0) } ?? "")"
            if url.path != "/identity" {
                Self.log.append(line); Self.sentHeaders.append(request.allHTTPHeaderFields ?? [:]); Self.sentBodies.append(body)
            }
            switch (host, url.path) {
            case ("plextv.test", "/api/v2/pins"):
                return (201, ["id": 77, "code": "AB12", "expiresIn": 900, "authToken": NSNull()])
            case ("plextv.test", "/api/v2/pins/77"):
                Self.polls += 1
                return (200, ["id": 77, "code": "AB12", "authToken": Self.polls >= Self.linkAfter ? "account-token" as Any : NSNull()])
            case ("plextv.test", "/api/v2/resources"):
                guard request.value(forHTTPHeaderField: "X-Plex-Token") == "account-token" else { return (401, [:]) }
                func connection(_ uri: String, local: Bool, relay: Bool = false) -> [String: Any] {
                    ["uri": uri, "local": local, "relay": relay, "IPv6": false, "protocol": uri.hasPrefix("https") ? "https" : "http"]
                }
                return (200, [
                    ["name": "Living Room TV", "provides": "player", "clientIdentifier": "tv", "accessToken": "x", "connections": []],
                    ["name": "Friend", "provides": "server", "clientIdentifier": "friend", "owned": false, "accessToken": "friend-token",
                     "connections": [connection("https://relay.test:8443", local: false, relay: true), connection("http://down.test:32400", local: false)]],
                    ["name": "Empty", "provides": "server", "clientIdentifier": "empty", "owned": true, "accessToken": "e", "connections": []],
                    ["name": "Home", "provides": "server,player", "clientIdentifier": "home", "owned": true, "accessToken": "home-token",
                     "connections": [connection("https://relay.test:8443", local: false, relay: true),
                                     connection("http://pms.test:32400", local: false),
                                     connection("https://x.plex.direct:32400", local: true),
                                     connection("http://lan.test:32400", local: true),
                                     connection("http://down.test:32400", local: true)]],
                ])
            case (_, "/identity"):
                return (200, ["MediaContainer": ["machineIdentifier": host]])
            case ("pms.test", "/:/timeline"), ("pms.test", "/:/scrobble"):
                return (200, Data())
            case ("emby.test", "/Users/AuthenticateByName"):
                return (200, ["AccessToken": "emby-token", "User": ["Id": "u1"]])
            case ("emby.test", let path) where path.hasPrefix("/Sessions/Playing"):
                return (204, Data())
            default: return (404, ["error": "Not found"])
            }
        }
        let data = (answer as? Data) ?? (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!,
                           cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: data)
        client.urlProtocolDidFinishLoading(self)
    }
}

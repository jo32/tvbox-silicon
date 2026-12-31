import Foundation
import Testing
@testable import TVCore

/// Plex sign-in with a link code, and watch progress on Plex, Emby and Jellyfin servers (#3658), against a stub that
/// answers as plex.tv, a Plex server and an Emby server do. Nothing here reaches plex.tv.
@Suite(.serialized) struct MediaServerSyncTests {
    let plexTV = URL(string: "http://plextv.test")!
    let pin = PlexLink.PIN(id: 77, code: "AB12", expiresAt: Date(timeIntervalSince1970: 1_000_900))

    // MARK: The link code

    @Test func theWaitAsksEveryTwoSecondsUntilTheCodeCarriesAToken() async throws {
        SyncStub.reset(); SyncStub.linkAfter = 3
        let link = PlexLink(session: SyncStub.session, base: plexTV)
        let sleeps = Sleeps()
        let token = try await link.waitForToken(pin, now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { await sleeps.add($0) })
        #expect(token == "account-token")
        #expect(await sleeps.all == [.seconds(2), .seconds(2)])
        #expect(SyncStub.calls == Array(repeating: "GET plextv.test/api/v2/pins/77?code=AB12", count: 3))
    }

    // MARK: Servers and their addresses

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

    // MARK: Where an item starts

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

}

private actor Sleeps {
    var all: [Duration] = []
    func add(_ duration: Duration) { all.append(duration) }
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

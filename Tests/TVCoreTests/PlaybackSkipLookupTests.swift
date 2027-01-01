import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import TVCore

private let otherDBHost = "playback.theotherdb.org"
private let theIntroDBHost = "api.theintrodb.org"
private let introDBHost = "api.introdb.app"

/// Requests stay suspended until the test releases them: no real HTTP or timing-based races.
private actor SkipLookupTransport {
    private var pending: [String: CheckedContinuation<(Data, URLResponse), any Error>] = [:]
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var cancelWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private let holdOnCancellation: Set<String>
    private(set) var requests: [URLRequest] = []
    private(set) var cancelled: Set<String> = []

    init(holdOnCancellation: Set<String> = []) { self.holdOnCancellation = holdOnCancellation }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let host = request.url!.host!
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending[host] = continuation
                requests.append(request)
                let ready = startWaiters.filter { requests.count >= $0.0 }
                startWaiters.removeAll { requests.count >= $0.0 }
                for (_, waiter) in ready { waiter.resume() }
            }
        } onCancel: {
            Task { await self.cancel(host) }
        }
    }

    func waitForRequests(_ count: Int) async {
        if requests.count >= count { return }
        await withCheckedContinuation { startWaiters.append((count, $0)) }
    }

    func waitForCancellations(_ count: Int) async {
        if cancelled.count >= count { return }
        await withCheckedContinuation { cancelWaiters.append((count, $0)) }
    }

    private func cancel(_ host: String) {
        cancelled.insert(host)
        if !holdOnCancellation.contains(host) { pending.removeValue(forKey: host)?.resume(throwing: CancellationError()) }
        let ready = cancelWaiters.filter { cancelled.count >= $0.0 }
        cancelWaiters.removeAll { cancelled.count >= $0.0 }
        for (_, waiter) in ready { waiter.resume() }
    }

    func respond(_ host: String, _ json: String, status: Int = 200) {
        let response = HTTPURLResponse(url: URL(string: "https://" + host)!, statusCode: status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        pending.removeValue(forKey: host)?.resume(returning: (Data(json.utf8), response))
    }

}

/// Tests release the deadline explicitly, and can hold its cleanup after cancellation too.
private actor SkipLookupDeadline {
    private var pending: CheckedContinuation<Void, any Error>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var cancelWaiter: CheckedContinuation<Void, Never>?
    private var started = false
    private let holdOnCancellation: Bool
    private(set) var cancelled = false

    init(holdOnCancellation: Bool = false) { self.holdOnCancellation = holdOnCancellation }

    func wait() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                started = true
                startWaiter?.resume(); startWaiter = nil
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func waitForStart() async {
        if !started { await withCheckedContinuation { startWaiter = $0 } }
    }

    func fire() { pending?.resume(); pending = nil }

    private func cancel() {
        cancelled = true
        if !holdOnCancellation { pending?.resume(throwing: CancellationError()); pending = nil }
        cancelWaiter?.resume(); cancelWaiter = nil
    }
}

private func skipLookupMedia(duration: Double = 1_000) -> PlaybackSkipLookup.Media {
    .init(tmdbID: 226045, imdbID: "tt0903747", season: 1, episode: 1, duration: duration)
}

private func skipQuery(_ request: URLRequest) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .compactMap { item in item.value.map { (item.name, $0) } })
}

@Suite(.timeLimit(.minutes(1)))
struct PlaybackSkipLookupTests {
    @Test(arguments: [false, true])
    func kindsWinIndependentlyAndFinishBeforeSlowThirdProvider(introFirst: Bool) async {
        // The third provider deliberately ignores cancellation until explicitly released below.
        let transport = SkipLookupTransport(holdOnCancellation: [introDBHost])
        let stream = PlaybackSkipLookup.lookup(skipLookupMedia(), transport: { try await transport.send($0) })
        var iterator = stream.makeAsyncIterator()
        await transport.waitForRequests(3) // proves all providers start before any one completes
        let firstJSON = introFirst
            ? #"{"items":[{"version_runtime":1000,"marker":[{"marker_type":"intro","time_start":0,"time_end":27}]}]}"#
            : #"{"items":[{"version_runtime":1000,"marker":[{"marker_type":"credits","time_start":900,"time_end":1000}]}]}"#
        await transport.respond(otherDBHost, firstJSON)
        let first = introFirst ? PlaybackSkip(start: 0, end: 27, kind: .intro) : PlaybackSkip(start: 900, end: 1_000, kind: .outro)
        #expect(await iterator.next() == [first])

        // This answer also supplies a competing value for the already won kind.
        await transport.respond(theIntroDBHost, #"{"intro":[{"start_ms":10000,"end_ms":20000}],"credits":[{"start_ms":910000,"end_ms":null}]}"#)
        let expected = introFirst
            ? [first, PlaybackSkip(start: 910, end: 1_000, kind: .outro)]
            : [PlaybackSkip(start: 10, end: 20, kind: .intro), first]
        #expect(await iterator.next() == expected)
        // End must arrive before the third response, even while its cleanup is still suspended.
        #expect(await iterator.next() == nil)
        await transport.waitForCancellations(1)
        #expect(await transport.cancelled == [introDBHost])
        await transport.respond(introDBHost, #"{"intro":{"start_ms":1000,"end_ms":3000},"outro":{"start_ms":990000,"end_ms":1000000}}"#)
    }

    @Test func invalidOrFailedResponsesCannotWinOrCancelOtherProviders() async {
        let transport = SkipLookupTransport()
        var iterator = PlaybackSkipLookup.lookup(skipLookupMedia(), transport: { try await transport.send($0) }).makeAsyncIterator()
        await transport.waitForRequests(3)
        await transport.respond(otherDBHost, #"{"items":[{"version_runtime":1000,"marker":[{"marker_type":"intro","time_start":0,"time_end":999999999},{"marker_type":"credits","time_start":900,"time_end":1000}]}]}"#)
        let outro = PlaybackSkip(start: 900, end: 1_000, kind: .outro)
        #expect(await iterator.next() == [outro])
        #expect(await transport.cancelled.isEmpty)
        await transport.respond(theIntroDBHost, #"{"intro":[{"start_ms":1000,"end_ms":3000}]}"#, status: 503)
        await transport.respond(introDBHost, #"{"intro":{"start_ms":5000,"end_ms":8000},"outro":null}"#)
        #expect(await iterator.next() == [PlaybackSkip(start: 5, end: 8, kind: .intro), outro])
        #expect(await iterator.next() == nil)
    }

    @Test(arguments: [false, true])
    func deadlineCancelsSuspendedProvidersWithPartialOrNoResults(hasIntro: Bool) async {
        let hosts: Set<String> = [otherDBHost, theIntroDBHost, introDBHost]
        let transport = SkipLookupTransport(holdOnCancellation: hosts)
        let deadline = SkipLookupDeadline()
        var iterator = PlaybackSkipLookup.lookup(skipLookupMedia(), transport: { try await transport.send($0) },
                                               waitForDeadline: { try await deadline.wait() }).makeAsyncIterator()
        await transport.waitForRequests(3)
        await deadline.waitForStart()
        if hasIntro {
            await transport.respond(otherDBHost, #"{"items":[{"version_runtime":1000,"marker":[{"marker_type":"intro","time_start":0,"time_end":27}]}]}"#)
            #expect(await iterator.next() == [PlaybackSkip(start: 0, end: 27, kind: .intro)])
        }

        await deadline.fire()
        // End arrives while the remaining requests still refuse to finish their cancellation cleanup.
        #expect(await iterator.next() == nil)
        let expected = hasIntro ? hosts.subtracting([otherDBHost]) : hosts
        await transport.waitForCancellations(expected.count)
        #expect(await transport.cancelled == expected)
        for host in expected {
            await transport.respond(host, #"{"intro":{"start_ms":1000,"end_ms":3000},"outro":{"start_ms":900000,"end_ms":1000000}}"#)
        }
        #expect(await iterator.next() == nil)
    }

    @Test func onlineMarkersAreOffUntilTheViewerTurnsThemOn() {
        #expect(PlaybackSkipLookup.enabledKey == "player.onlineSkipMarkers")
        #expect(UserDefaults.standard.object(forKey: PlaybackSkipLookup.enabledKey) == nil ? !PlaybackSkipLookup.enabled : true)
    }

    @Test func tvRequestsMatchEveryProviderContract() throws {
        let media = skipLookupMedia(duration: 3_500)
        let other = try #require(PlaybackSkipLookup.request(for: .theOtherDB, media: media))
        #expect(other.url?.absoluteString == "https://playback.theotherdb.org/api/metadata")
        #expect(other.httpMethod == "POST")
        #expect(other.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(other.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try JSONDecoder().decode(JSONValue.self, from: #require(other.httpBody))
        #expect(body == .object(["platform_type": .string("tmdb_id_tv"), "platform_value": .string("226045"),
                                 "season_number": .number(1), "episode_number": .number(1),
                                 "includes": .array([.string("marker")]), "page": .number(1), "page_size": .number(30)]))
        let theIntro = try #require(PlaybackSkipLookup.request(for: .theIntroDB, media: media))
        #expect(theIntro.url?.host == theIntroDBHost)
        #expect(theIntro.url?.path == "/v4/media")
        #expect(theIntro.httpMethod == "GET")
        #expect(skipQuery(theIntro) == ["tmdb_id": "226045", "season": "1", "episode": "1", "duration_ms": "3500000"])
        let intro = try #require(PlaybackSkipLookup.request(for: .introDB, media: media))
        #expect(intro.url?.host == introDBHost)
        #expect(intro.url?.path == "/segments")
        #expect(skipQuery(intro) == ["imdb_id": "tt0903747", "season": "1", "episode": "1"])
        #expect(intro.value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// A long series counted on across seasons (#11599): the absolute number lands in the season
    /// whose running total reaches it, and a missing season's count makes it a guess again.
    @Test func absoluteEpisodeFindsItsSeasonFromTheCounts() {
        func summary(_ number: Int, _ count: Int) -> TMDBMatch.SeasonSummary {
            .init(number: number, name: "Season \(number)", episodeCount: count, year: nil, poster: nil)
        }
        let seasons = [summary(0, 5), summary(1, 61), summary(2, 24), summary(3, 1100)]
        #expect(PlaybackSkipLookup.Media.absoluteSeasonEpisode(61, seasons: seasons)?.season == 1)
        #expect(PlaybackSkipLookup.Media.absoluteSeasonEpisode(62, seasons: seasons)?.episode == 1)
        let long = PlaybackSkipLookup.Media.absoluteSeasonEpisode(1121, seasons: seasons)
        #expect(long?.season == 3 && long?.episode == 1036)
        #expect(PlaybackSkipLookup.Media.absoluteSeasonEpisode(1186, seasons: seasons) == nil)
        #expect(PlaybackSkipLookup.Media.absoluteSeasonEpisode(1121, seasons: [summary(1, 61), summary(3, 1100)]) == nil)
        #expect(PlaybackSkipLookup.Media.absoluteSeasonEpisode(0, seasons: seasons) == nil)
    }

}

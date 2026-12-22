import Foundation
import os
import Testing
@testable import TVCore

/// The response times beside a playlist's channels (#3843): asked once per address, kept a while, a few at a time.
struct ChannelProbeTests {
    private let address = URL(string: "https://iptv.example/live/1.m3u8")!

    /// A clock the test moves by hand.
    private final class Clock: Sendable {
        private let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    /// Counts the requests and answers each with `status`, after `delay`.
    private final class Server: Sendable {
        let status: Int
        let delay: Duration
        private let state = OSAllocatedUnfairLock(initialState: (requests: [URLRequest](), inFlight: 0, most: 0))
        init(status: Int = 200, delay: Duration = .zero) { self.status = status; self.delay = delay }
        var requests: [URLRequest] { state.withLock { $0.requests } }
        var most: Int { state.withLock { $0.most } }
        func answer(_ request: URLRequest) async throws -> Int {
            state.withLock { $0.requests.append(request); $0.inFlight += 1; $0.most = max($0.most, $0.inFlight) }
            defer { state.withLock { $0.inFlight -= 1 } }
            if delay > .zero { try await Task.sleep(for: delay) }
            return status
        }
    }

    @Test func asksOnceWhileTheAnswerIsFresh() async {
        let clock = Clock(), server = Server()
        let probe = ChannelProbe(lifetime: 300, now: { clock.now }, fetch: server.answer)
        guard case .answered(let first) = await probe.probe(address, headers: ["User-Agent": "okhttp"]) else {
            Issue.record("no answer"); return
        }
        #expect(first >= 1)
        clock.advance(299)
        #expect(await probe.cached(address) != nil)
        _ = await probe.probe(address)
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.value(forHTTPHeaderField: "User-Agent") == "okhttp")
        clock.advance(2)
        #expect(await probe.cached(address) == nil)
        _ = await probe.probe(address)
        #expect(server.requests.count == 2)
    }

    /// The player reads the same answers without awaiting the actor (#8326), on the probe's own clock, and an answer
    /// older than the lifetime is dropped once another comes in, not kept for the life of the app.
    @Test func expiredAnswersAreDroppedAndTheSyncReadUsesTheSameClock() async {
        let clock = Clock(), server = Server()
        let probe = ChannelProbe(lifetime: 300, now: { clock.now }, fetch: server.answer)
        let other = URL(string: "https://iptv.example/live/2.m3u8")!
        _ = await probe.probe(address)
        #expect(probe.cachedSpeed(address) == .fast)
        clock.advance(299)
        #expect(probe.cachedSpeed(address) != nil)
        clock.advance(2)
        // Stale on the probe's clock, for the player as for the playlist.
        #expect(probe.cachedSpeed(address) == nil)
        #expect(await probe.cached(address) == nil)
        #expect(probe.answers.count == 1)
        // The next answer drops the stale one: one address is kept, not two.
        _ = await probe.probe(other)
        #expect(probe.answers.count == 1)
        #expect(probe.cachedSpeed(other) != nil)
        // Fresh answers stay side by side.
        clock.advance(10)
        _ = await probe.probe(address)
        #expect(probe.answers.count == 2)
        #expect(server.requests.count == 3)
    }

    @Test func anErrorStatusIsNoResponse() async {
        let probe = ChannelProbe(fetch: Server(status: 404).answer)
        #expect(await probe.probe(address) == .failed)
        let failing = ChannelProbe(fetch: { _ in throw URLError(.timedOut) })
        #expect(await failing.probe(address) == .failed)
    }

    @Test func onlyWebAddressesAreAsked() async {
        let server = Server()
        let probe = ChannelProbe(fetch: server.answer)
        #expect(await probe.probe(URL(string: "rtmp://example/live/1")!) == nil)
        #expect(await probe.probe(URL(string: "bilibili://room/1")!) == nil)
        #expect(server.requests.isEmpty)
    }

    @Test func aFewAtATime() async {
        let server = Server(delay: .milliseconds(150))
        let probe = ChannelProbe(limit: 2, fetch: server.answer)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<6 {
                group.addTask { _ = await probe.probe(URL(string: "http://iptv.example/\(index).m3u8")!) }
            }
        }
        #expect(server.requests.count == 6)
        #expect(server.most <= 2)
    }

    @Test func aRowThatLeftGivesUpItsTurn() async {
        let server = Server(delay: .milliseconds(400))
        let probe = ChannelProbe(limit: 1, fetch: server.answer)
        let busy = Task { await probe.probe(URL(string: "http://iptv.example/busy.m3u8")!) }
        try? await Task.sleep(for: .milliseconds(50))
        let waiting = Task { await probe.probe(address) }
        try? await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        #expect(await waiting.value == nil)
        _ = await busy.value
        #expect(server.requests.count == 1)
        #expect(await probe.cached(address) == nil)
    }

    @Test func speeds() {
        #expect(ChannelProbe.speed(.answered(milliseconds: 120)) == .fast)
        #expect(ChannelProbe.speed(.answered(milliseconds: 800)) == .fair)
        #expect(ChannelProbe.speed(.answered(milliseconds: 3000)) == .slow)
        #expect(ChannelProbe.speed(.failed) == .failed)
    }
}

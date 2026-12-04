import Foundation
import os
import Testing
@testable import TVCore

/// The on-air badges of the Favorites page's live channels: a room follows its platform's resolution, a playlist's
/// web stream its reachability; each answer is kept a while and only a few probes run at a time.
@Suite(.serialized) struct LiveStatusProbeTests {
    /// A subscription with one live platform, so `douyu-live://room/<id>` is a room this copy knows.
    private static func withDouyuPlatform<R>(_ body: () async throws -> R) async throws -> R {
        let saved = CloudSources.current
        defer { CloudSources.current = saved }
        CloudSources.current = try Subscription.parse(Data(#"""
        {"yingxia":{"version":1},"sites":[], "lives":[{"name":"Douyu Live","url":"douyu-live://rooms"}],
         "yingxiaLive":[{"id":"douyu","scheme":"douyu-live","api":"https://s.example/live-douyu.js","name":"Douyu"}]}
        """#.utf8), origin: URL(string: "https://s.example/sub.json")!)
        return try await body()
    }

    private let room = Channel(name: "A room", url: URL(string: "douyu-live://room/9999")!)
    private let stream = Channel(name: "A stream", url: URL(string: "https://iptv.example/live/1.m3u8")!)

    /// A clock the test moves by hand.
    private final class Clock: Sendable {
        private let time = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    /// Counts the resolutions and answers each as the room's state, after `delay`.
    private final class Rooms: Sendable {
        let error: (any Error)?
        let delay: Duration
        private let state = OSAllocatedUnfairLock(initialState: (asked: [String](), inFlight: 0, most: 0))
        init(error: (any Error)? = nil, delay: Duration = .zero) { self.error = error; self.delay = delay }
        var asked: [String] { state.withLock { $0.asked } }
        var most: Int { state.withLock { $0.most } }
        @Sendable func resolve(_ channel: Channel) async throws {
            state.withLock { $0.asked.append(channel.url.absoluteString); $0.inFlight += 1; $0.most = max($0.most, $0.inFlight) }
            defer { state.withLock { $0.inFlight -= 1 } }
            if delay > .zero { try await Task.sleep(for: delay) }
            if let error { throw error }
        }
    }

    @Test func aRoomFollowsItsResolution() async throws {
        try await Self.withDouyuPlatform {
            #expect(await LiveStatusProbe(resolve: Rooms().resolve).probe(room) == .live)
            let closed = Rooms(error: TVError.unsupported("no stream"))
            #expect(await LiveStatusProbe(resolve: closed.resolve).probe(room) == .offline)
        }
    }

    @Test func aWebStreamFollowsItsReachability() async {
        let answering = ChannelProbe(fetch: { _ in 200 })
        #expect(await LiveStatusProbe(streams: answering).probe(stream) == .live)
        let refusing = ChannelProbe(fetch: { _ in 404 })
        #expect(await LiveStatusProbe(streams: refusing).probe(stream) == .offline)
    }

    @Test func onlyRoomsAndWebStreamsAreAsked() async throws {
        try await Self.withDouyuPlatform {
            let rooms = Rooms()
            let probe = LiveStatusProbe(resolve: rooms.resolve)
            // A room of a platform this copy doesn't know can't be resolved, so it shows no badge.
            #expect(await probe.probe(Channel(name: "x", url: URL(string: "huya-live://room/1")!)) == nil)
            #expect(await probe.probe(Channel(name: "x", url: URL(string: "rtmp://example/live/1")!)) == nil)
            #expect(rooms.asked.isEmpty)
        }
    }

    @Test func asksOnceWhileTheAnswerIsFresh() async throws {
        try await Self.withDouyuPlatform {
            let clock = Clock(), rooms = Rooms()
            let probe = LiveStatusProbe(lifetime: 300, now: { clock.now }, resolve: rooms.resolve)
            #expect(await probe.probe(room) == .live)
            clock.advance(299)
            #expect(await probe.cached(room) == .live)
            #expect(await probe.probe(room) == .live)
            #expect(rooms.asked.count == 1)
            clock.advance(2)
            #expect(await probe.cached(room) == nil)
            #expect(await probe.probe(room) == .live)
            #expect(rooms.asked.count == 2)
        }
    }

    @Test func aFewAtATime() async throws {
        try await Self.withDouyuPlatform {
            let rooms = Rooms(delay: .milliseconds(150))
            let probe = LiveStatusProbe(limit: 2, resolve: rooms.resolve)
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<6 {
                    group.addTask {
                        _ = await probe.probe(Channel(name: "r", url: URL(string: "douyu-live://room/\(index)")!))
                    }
                }
            }
            #expect(rooms.asked.count == 6)
            #expect(rooms.most <= 2)
        }
    }

    @Test func aCardThatLeftGivesUpItsTurn() async throws {
        try await Self.withDouyuPlatform {
            let rooms = Rooms(delay: .milliseconds(400))
            let probe = LiveStatusProbe(limit: 1, resolve: rooms.resolve)
            let busy = Task { await probe.probe(Channel(name: "busy", url: URL(string: "douyu-live://room/1")!)) }
            try? await Task.sleep(for: .milliseconds(50))
            let waiting = Task { await probe.probe(room) }
            try? await Task.sleep(for: .milliseconds(50))
            waiting.cancel()
            #expect(await waiting.value == nil)
            _ = await busy.value
            #expect(rooms.asked.count == 1)
            #expect(await probe.cached(room) == nil)
        }
    }
}

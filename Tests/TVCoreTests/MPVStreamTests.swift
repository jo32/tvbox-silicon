import AVFoundation
import Foundation
import Testing
@testable import TVCore

/// mpv or AetherEngine picked plays HLS streams too (#7119): the engine reads the episode's HLS adapter on the loopback,
/// which fetches the playlist, its segments and keys with the source's headers. mpv's FFmpeg has no TLS and never sees
/// the source's address: here only the adapter can reach it (`HLSUpstream`, a host that resolves nowhere else).
@Suite(.serialized) struct MPVStreamTests {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var restarts = 0, length: Double?, failure: String?
        func note(_ event: MPVPlayer.Event) {
            lock.withLock {
                switch event {
                case .playbackRestart: restarts += 1
                case .property("duration", let value): length = value
                case .endFile(_, let error?): failure = error
                default: break
                }
            }
        }
        var snapshot: (restarts: Int, duration: Double?, failure: String?) { lock.withLock { (restarts, length, failure) } }
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures")))
    }

    /// Waits up to 20 s for `count` first frames (the load's, then each seek's).
    private func frames(_ count: Int, _ events: Events) async throws {
        for _ in 0..<200 where events.snapshot.restarts < count && events.snapshot.failure == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test(.timeLimit(.minutes(1))) func mpvPlaysAnHLSStreamThroughTheAdapter() async throws {
        let id = HLSUpstream.add([
            "/hevc/index.m3u8": .body(try fixture("remux-hevc-ts.m3u8"), "application/vnd.apple.mpegurl"),
            "/hevc/remux-hevc-ts-0.ts": .body(try fixture("remux-hevc-ts-0.ts"), "video/mp2t"),
            "/hevc/remux-hevc-ts-1.ts": .body(try fixture("remux-hevc-ts-1.ts"), "video/mp2t"),
        ])
        let proxy = HLSProxy(headers: [:])
        let local = try await proxy.start(url: URL(string: "http://hlsproxy.test/\(id)/hevc/index.m3u8")!, patience: .opening)
        #expect(proxy.serves(local))
        let player = MPVPlayer(layer: AVSampleBufferDisplayLayer())
        let events = Events()
        player.onEvent = { events.note($0) }
        try player.start(logLevel: "error")
        player.setProperty("mute", "yes")
        player.observe("duration")
        player.load(local, start: 1)
        try await frames(1, events)
        #expect(events.snapshot.failure == nil)
        #expect(events.snapshot.restarts >= 1)
        #expect(abs((events.snapshot.duration ?? 0) - 4) < 0.5)
        #expect(player.string("video-format") == "hevc")
        // A seek into the second segment, which only the adapter can fetch.
        player.seek(2.5, relative: false)
        try await frames(2, events)
        #expect(events.snapshot.restarts >= 2)
        #expect(await player.read { $0.double("time-pos") ?? 0 } >= 2.4)
        #expect(HLSUpstream.sent(id) > 0)
        player.stop()
        // A read after the stop waits its turn behind the core's end and finds nothing (5e342a3e6a8e).
        #expect(await player.read { $0.double("time-pos") } == nil)
        await proxy.stop()
    }
}

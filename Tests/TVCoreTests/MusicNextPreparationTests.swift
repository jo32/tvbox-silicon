import Foundation
import Testing
@testable import TVCore

@Suite(.timeLimit(.minutes(1))) @MainActor struct MusicNextPreparationTests {
    @Test func nextReusesTheLookupAlreadyInFlight() async throws {
        let preparation = MusicNextPreparation()
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        preparation.prepare(for: "next") {
            started.continuation.yield(())
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
            return Self.selection("next")
        }
        try #require(preparation.contains("next"))
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        preparation.prepare(for: "next") { Issue.record("Duplicate next-song lookup"); return Self.selection("duplicate") }
        let taken = Task { await preparation.take(for: "next") }
        release.continuation.finish()
        let value = await taken.value
        #expect(value?.trackID == "next")
        #expect(!preparation.contains("next"))
    }

    @Test func cancelledOldLookupCannotReplaceANewQueue() async throws {
        let preparation = MusicNextPreparation()
        let started = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        preparation.prepare(for: "old") {
            started.continuation.yield(())
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
            return Self.selection("old")
        }
        try #require(preparation.contains("old"))
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        preparation.cancel()
        preparation.prepare(for: "new") { Self.selection("new") }
        release.continuation.finish()
        let value = await preparation.take(for: "new")
        #expect(value?.trackID == "new")
        #expect(await preparation.take(for: "old") == nil)
    }

    @Test func expiredAddressIsNotPromoted() async {
        let preparation = MusicNextPreparation()
        preparation.prepare(for: "next") { Self.selection("next", expires: Date().addingTimeInterval(10)) }
        #expect(await preparation.take(for: "next") == nil)
    }

    nonisolated static func selection(_ id: String, expires: Date? = nil) -> MusicPreparedSelection {
        let track = MusicTrack(platform: .qq, songID: id, title: id, artists: ["Test"], duration: 240)
        let probe = MusicProbeResult(format: MusicAudioFormat(codec: .flac), duration: 240, completeness: .complete, evidence: [.header])
        let selection = MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: .qq, songID: id, provider: .lx),
            stream: ResolvedMusicStream(url: URL(string: "https://example.com/\(id).flac")!, expiresAt: expires),
            probe: probe, degraded: false, attempts: [], untried: [])
        return MusicPreparedSelection(trackID: id, selection: selection, cache: MusicStreamCache())
    }
}

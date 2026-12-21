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

    @Test func qualityChangeReplacesTheSameSongsLookup() async {
        let preparation = MusicNextPreparation()
        preparation.prepare(for: "next", quality: .high) { Self.selection("next") }
        preparation.prepare(for: "next", quality: .standard) { Self.selection("next") }
        #expect(preparation.quality == .standard)
        #expect(await preparation.take(for: "next") != nil)
        #expect(preparation.quality == nil)
    }

    @Test func failedPreparationFallsBackWithoutASelection() async {
        let preparation = MusicNextPreparation()
        preparation.prepare(for: "next") { throw MusicProviderError.noResource }
        #expect(await preparation.take(for: "next") == nil)
    }

    @Test func expiredAddressIsNotPromoted() async {
        let preparation = MusicNextPreparation()
        preparation.prepare(for: "next") { Self.selection("next", expires: Date().addingTimeInterval(10)) }
        #expect(await preparation.take(for: "next") == nil)
    }

    @Test func aPreparedSongSurvivesAnOrdinarySongLength() {
        let found = Self.selection("next")
        #expect(found.usable(for: "next", now: found.preparedAt.addingTimeInterval(240)))
        #expect(!found.usable(for: "next", now: found.preparedAt.addingTimeInterval(901)))
    }

    @Test func speculativeFailuresRetryWithABoundedBudget() async {
        let preparation = MusicNextPreparation(), began = Date()
        for attempt in 0..<3 {
            preparation.prepare(for: "next", now: began.addingTimeInterval(Double(attempt) * 30)) {
                throw MusicProviderError.noResource
            }
            while preparation.contains("next") { await Task.yield() }
            // A tick immediately after the failure must not ask again.
            preparation.prepare(for: "next", now: began) { Issue.record("Retry ignored its backoff"); return Self.selection("next") }
            #expect(!preparation.contains("next"))
        }
        preparation.prepare(for: "next", now: began.addingTimeInterval(120)) {
            Issue.record("A failed speculation retried more than three times")
            return Self.selection("next")
        }
        #expect(!preparation.contains("next"))
        // Another successor has its own budget.
        preparation.prepare(for: "other") { Self.selection("other") }
        #expect(await preparation.take(for: "other") != nil)
    }

    @Test func cancellingNextAlsoCancelsItsPendingNetworkWork() async throws {
        let preparation = MusicNextPreparation()
        let started = AsyncStream<Void>.makeStream(), cancelled = AsyncStream<Void>.makeStream()
        preparation.prepare(for: "next") {
            started.continuation.yield(())
            do { try await Task.sleep(for: .seconds(30)) }
            catch { cancelled.continuation.yield(()); throw error }
            return Self.selection("next")
        }
        try #require(preparation.contains("next"))
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        let taken = Task { await preparation.take(for: "next") }
        // Let take attach its cancellation handler before cancelling the foreground request.
        await Task.yield()
        taken.cancel()
        #expect(await taken.value == nil)
        var cancelledIterator = cancelled.stream.makeAsyncIterator()
        _ = await cancelledIterator.next()
        preparation.cancel()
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

import Foundation
import Testing
@testable import TVCore

@Suite("Playback sync")
struct PlaybackSyncTests {
    // MARK: Offset maths

    // MARK: Ruler

    // MARK: Lines

    private let lines = (0..<20).map { SyncLine(start: Double($0) * 5, end: Double($0) * 5 + 3, text: "line \($0)") }

    // MARK: Per-show memory

    private func defaults(_ name: String = #function) throws -> UserDefaults {
        let suite = "PlaybackSyncTests." + name
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func aShowKeepsItsOffsetsForTheNextEpisode() throws {
        let defaults = try defaults()
        #expect(PlaybackSyncStore.load(scope: "show-a", defaults) == PlaybackSyncStore.Entry())
        PlaybackSyncStore.save(.init(subtitles: -1.2, sound: 0.3), scope: "show-a", defaults)
        #expect(PlaybackSyncStore.load(scope: "show-a", defaults) == .init(subtitles: -1.2, sound: 0.3))
        // Another show is untouched.
        #expect(PlaybackSyncStore.load(scope: "show-b", defaults) == PlaybackSyncStore.Entry())
        // No scope (a pasted address): nothing is kept.
        PlaybackSyncStore.save(.init(subtitles: 2), scope: nil, defaults)
        #expect(PlaybackSyncStore.load(scope: nil, defaults) == PlaybackSyncStore.Entry())
    }

    // MARK: AVPlayer's lines ahead of time

    @Test func earlySubtitlesShowAheadOfTheirTime() {
        // AVPlayer hands lines over 3 s early; the subtitles go 2 s earlier.
        var schedule = SubtitleSchedule(delay: -2)
        schedule.ahead = 3
        schedule.enqueue(["第一句"], at: 13)
        #expect(schedule.lines(at: 10.5) == nil)
        #expect(schedule.lines(at: 11) == ["第一句"])
    }

}

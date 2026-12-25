import Foundation
import Testing
@testable import TVCore

/// Counting what history already holds (#8311).
struct HistoryStatsTests {
    private func entry(position: Double, duration: Double, updatedAt: Date, watchedEpisodes: [String]? = nil) -> PlaybackHistoryEntry {
        var entry = PlaybackHistoryEntry(
            context: PlaybackHistoryContext(origin: URL(string: "https://example.com")!, sourceKey: "s", sourceName: "S",
                                            videoID: UUID().uuidString, videoName: "Title", poster: nil,
                                            episodeID: "1", episodeName: "1", episodeFlag: ""),
            position: position, duration: duration, updatedAt: updatedAt)
        entry.watchedEpisodes = watchedEpisodes
        return entry
    }

    @Test func countsTitlesFinishedEpisodesAndDays() {
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        let stats = HistoryStats(entries: [
            entry(position: 100, duration: 100, updatedAt: day, watchedEpisodes: ["a", "b", "c"]),
            entry(position: 10, duration: 100, updatedAt: day),
            entry(position: 50, duration: 50, updatedAt: day.addingTimeInterval(86_400)),
        ], calendar: Calendar(identifier: .gregorian))
        #expect(stats.titles == 3)
        #expect(stats.finished == 2)
        #expect(stats.episodes == 4)
        #expect(stats.activeDays == 2)
    }

    @Test func emptyHistoryCountsNothing() {
        #expect(HistoryStats(entries: []) == HistoryStats(entries: []))
        #expect(HistoryStats(entries: []).titles == 0)
    }
}

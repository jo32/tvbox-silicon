import Foundation
import Testing
@testable import TVCore

@Test func unavailableHistoryEpisodeReportsOnlyItsNameWhenTimeCannotBeRepresented() {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.invalid/catalog")!,
        sourceKey: "source", sourceName: "Source", videoID: "series", videoName: "Sample",
        episodeID: "1", episodeName: "Episode One", episodeFlag: "line")
    let nameOnly = context.episodeUnavailableMessage(stoppedAt: nil)
    for position in [Double.infinity, -.infinity, .nan, .greatestFiniteMagnitude, Double(Int.max), -1, 0, 0.99] {
        #expect(context.episodeUnavailableMessage(stoppedAt: position) == nameOnly)
    }
    // Fractional playback positions still display truncated whole seconds.
    #expect(context.episodeUnavailableMessage(stoppedAt: 1770.9) == context.episodeUnavailableMessage(stoppedAt: 1770))
    #expect(context.episodeUnavailableMessage(stoppedAt: 1770) != nameOnly)
    #expect(context.episodeUnavailableMessage(stoppedAt: 3600.9) == context.episodeUnavailableMessage(stoppedAt: 3600))
}

@Test func aFiniteOversizedHistoryPositionAcceptedByNormalizationCannotCrashTheMissingEpisodeMessage() throws {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.invalid/catalog")!,
        sourceKey: "source", sourceName: "Source", videoID: "sample", videoName: "Sample",
        episodeID: "1", episodeName: "Episode One", episodeFlag: "line")
    let saved = PlaybackHistoryEntry(context: context, position: 1e100, duration: 0,
        updatedAt: Date(timeIntervalSince1970: 100))
    // Exercise the actual persisted shape without touching any user's files or preferences.
    let decoded = try JSONDecoder().decode([PlaybackHistoryEntry].self, from: JSONEncoder().encode([saved]))
    let restored = try #require(PlaybackHistory.normalized(decoded).first)
    #expect(restored == saved)
    #expect(restored.context.episodeUnavailableMessage(stoppedAt: restored.position) == context.episodeUnavailableMessage(stoppedAt: nil))
}

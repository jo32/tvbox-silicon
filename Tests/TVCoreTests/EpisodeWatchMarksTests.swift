import Foundation
import Testing
@testable import TVCore

private func context(_ id: String, _ name: String, flag: String = "line") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/config.json")!, sourceKey: "s", sourceName: "Source",
        videoID: "v", videoName: "Series", episodeID: id, episodeName: name, episodeFlag: flag)
}

private func line(_ flag: String = "line", numbers: [Int]) -> [Episode] {
    numbers.enumerated().map { Episode(id: "\(flag)-\($0.offset)", name: "第\($0.element)集", address: "a\($0.offset)", flag: flag) }
}

@Test func onlyEpisodesActuallyFinishedAreWatchedAndTheLastShowsHowFarItGot() {
    let episodes = line(numbers: [1, 2, 3, 4]) + line("backup", numbers: [1, 2, 3, 4])
    var entry = PlaybackHistoryEntry(context: context("line-2", "第3集"), position: 600, duration: 2400, updatedAt: Date())
    entry.watchedEpisodes = [PlaybackHistoryEntry.episodeKey(flag: "line", name: "第1集")]
    let marks = EpisodeWatchMarks(entry: entry, in: episodes)
    #expect(marks.state("line-0") == .watched)
    // Skipped on the way to episode 3: never watched, so no mark (#7547).
    #expect(marks.state("line-1") == .unwatched)
    #expect(marks.state("line-2") == .partial(0.25))
    #expect(marks.state("line-3") == .unwatched)
    // Other lines have no marks.
    #expect(marks.state("backup-0") == .unwatched)
}

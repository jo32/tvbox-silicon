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

@Test func aFinishedEpisodeIsWatchedAndAWholeTitleMarkedWatchedMarksItsLine() {
    let episodes = line(numbers: [1, 2, 3])
    let finished = PlaybackHistoryEntry(context: context("line-1", "第2集"), position: 2400, duration: 2400, updatedAt: Date())
    let marks = EpisodeWatchMarks(entry: finished, in: episodes)
    #expect(marks.state("line-1") == .watched)
    #expect(marks.state("line-2") == .unwatched)
    var whole = finished
    whole.watched = true
    #expect(EpisodeWatchMarks(entry: whole, in: episodes).state("line-2") == .watched)
}

@Test func aLineListedNewestFirstMarksOnlyTheEpisodesFinished() {
    let episodes = line(numbers: [4, 3, 2, 1])
    var entry = PlaybackHistoryEntry(context: context("line-1", "第3集"), position: 10, duration: 2400, updatedAt: Date())
    entry.watchedEpisodes = [PlaybackHistoryEntry.episodeKey(flag: "line", name: "第1集")]
    let marks = EpisodeWatchMarks(entry: entry, in: episodes)
    #expect(marks.state("line-0") == .unwatched)
    // Episode 2 was skipped, however the line is listed.
    #expect(marks.state("line-2") == .unwatched)
    #expect(marks.state("line-3") == .watched)
    // Barely started: no line yet.
    #expect(marks.state("line-1") == .unwatched)
}

@Test func theEpisodePlayingIsTheCurrentOneAndNoHistoryMeansNoMarks() {
    let episodes = line(numbers: [1, 2, 3])
    #expect(EpisodeWatchMarks(entry: nil, in: episodes).isEmpty)
    let entry = PlaybackHistoryEntry(context: context("line-0", "第1集"), position: 1200, duration: 2400, updatedAt: Date())
    let marks = EpisodeWatchMarks(entry: entry, in: episodes, playing: context("line-2", "第3集"))
    // Jumping from episode 1 to episode 3 marks neither of the two as watched.
    #expect(marks.state("line-0") == .unwatched)
    #expect(marks.state("line-1") == .unwatched)
    #expect(marks.state("line-2") == .unwatched)
    // A saved episode the list no longer has marks nothing.
    let gone = PlaybackHistoryEntry(context: context("x", "第9集"), position: 1200, duration: 2400, updatedAt: Date())
    #expect(EpisodeWatchMarks(entry: gone, in: episodes) == .none)
}

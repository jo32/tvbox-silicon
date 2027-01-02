import Foundation
import Testing
@testable import TVCore

private func episodeContext(id: String = "old-index", name: String = "第 1 集", flag: String = "line") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/config.json")!, sourceKey: "s", sourceName: "Source",
        videoID: "v", videoName: "Series", episodeID: id, episodeName: name, episodeFlag: flag)
}

@Test func playlistFollowsSourceOrderingWithoutCrossingLinesOrWrapping() {
    let first = Episode(id: "0", name: "第 1 集", address: "one", flag: "line")
    let second = Episode(id: "1", name: "第 2 集", address: "two", flag: "line")
    let alternative = Episode(id: "2", name: "第 1 集", address: "alternate", flag: "backup")
    let playlist = EpisodePlaylist([first, alternative, second])
    #expect(playlist.flags == ["line", "backup"])
    #expect(playlist.next(after: episodeContext()) == second)
    #expect(playlist.next(after: episodeContext(id: "1", name: "第 2 集")) == nil)
    #expect(playlist.next(after: episodeContext(id: "2", flag: "backup")) == nil)
}

@Test func playlistRejectsMissingOrAmbiguousCurrentEpisodes() {
    let playlist = EpisodePlaylist([
        Episode(id: "1", name: "第 1 集", address: "a", flag: "line"),
        Episode(id: "2", name: "第 1 集", address: "b", flag: "line"),
        Episode(id: "3", name: "第 2 集", address: "c", flag: "line")])
    #expect(playlist.next(after: episodeContext()) == nil)
    #expect(playlist.next(after: episodeContext(name: "missing")) == nil)
    #expect(playlist.next(after: episodeContext(flag: "deleted")) == nil)
    #expect(EpisodePlaylist([]).next(after: episodeContext()) == nil)
}

@Test func playlistCrossesFromASeasonLinesLastEpisodeToTheNextSeasonsFirst() {
    // One video holding its seasons as lines (#11888): 第24季第118集 ends, 第25季第1集 is next.
    let last = Episode(id: "24-118", name: "第 118 集", address: "a", flag: "第24季")
    let first = Episode(id: "25-1", name: "第 1 集", address: "b", flag: "第25季")
    let second = Episode(id: "25-2", name: "第 2 集", address: "c", flag: "第25季")
    let playlist = EpisodePlaylist([last, first, second])
    #expect(playlist.next(after: episodeContext(id: "24-118", name: "第 118 集", flag: "第24季")) == first)
    #expect(playlist.previous(before: episodeContext(id: "25-1", name: "第 1 集", flag: "第25季")) == last)
    // The last season there is still ends, and the first still begins.
    #expect(playlist.next(after: episodeContext(id: "25-2", name: "第 2 集", flag: "第25季")) == nil)
    #expect(playlist.previous(before: episodeContext(id: "24-118", name: "第 118 集", flag: "第24季")) == nil)
}

@Test func playlistNeverCrossesMirrorOrServerLines() {
    // S1/S2 are servers: their last episode is the end, not another server's start. A line that names
    // its season in words crosses even with a suffix (第1季-4K线 → 第2季-4K线).
    let playlist = EpisodePlaylist([
        Episode(id: "1", name: "第 1 集", address: "a", flag: "S1"),
        Episode(id: "2", name: "第 1 集", address: "b", flag: "S2"),
        Episode(id: "3", name: "第 1 集", address: "c", flag: "第1季-4K线"),
        Episode(id: "4", name: "第 1 集", address: "d", flag: "第2季-4K线")])
    #expect(playlist.next(after: episodeContext(id: "1", flag: "S1")) == nil)
    #expect(playlist.next(after: episodeContext(id: "3", flag: "第1季-4K线"))?.id == "4")
}

import Foundation
import Testing
@testable import TVCore

// #5069, #6972: a show watched on several sources shows as one line in Playback History, folded for display only.

private let folderOrigin = URL(string: "https://one.example/sub.json")!

private func line(_ name: String, source: String, video: String? = nil, episode: String = "1", year: String? = nil,
                  sourceName: String? = nil, at seconds: TimeInterval) -> PlaybackHistoryEntry {
    var context = PlaybackHistoryContext(origin: folderOrigin, sourceKey: source, sourceName: sourceName ?? "Source " + source,
                                         videoID: video ?? source + "-" + name, videoName: name, episodeID: episode,
                                         episodeName: "第\(episode)集", episodeFlag: "line")
    context.year = year
    return PlaybackHistoryEntry(context: context, position: 60, duration: 600, updatedAt: Date(timeIntervalSince1970: seconds))
}

@Test func aShowWatchedOnTwoSourcesShowsOnceInThePlaceOfItsNewestLine() {
    let newest = line("三体", source: "a", episode: "3", at: 30)
    let other = line("繁花", source: "a", at: 20)
    // Traditional characters, a quality tag and another source's ID: still the same show.
    let older = line("三體 4K", source: "b", episode: "2", at: 10)
    let lines = [newest, other, older]
    #expect(PlaybackHistory.oneLinePerShow(lines, opens: nil).map(\.id) == [newest.id, other.id])
    #expect(PlaybackHistory.foldedCopies(of: [newest.id], in: lines) == [newest.id, older.id])
    // A line with no other source's copy stands for itself alone.
    #expect(PlaybackHistory.foldedCopies(of: [other.id], in: lines) == [other.id])
    #expect(PlaybackHistory.foldedCopies(of: [], in: lines).isEmpty)
}

@Test func linesThatDifferStayApart() {
    // Nothing to fold: the same array, in the same order.
    let apart = [line("繁花", source: "a", at: 30), line("三体", source: "b", at: 20), line("漫长的季节", source: "c", at: 10)]
    #expect(PlaybackHistory.oneLinePerShow(apart, opens: nil) == apart)
    #expect(PlaybackHistory.oneLinePerShow([], opens: nil).isEmpty)
    // A later season is its own show.
    let seasons = [line("庆余年 第二季", source: "a", at: 20), line("庆余年", source: "b", at: 10)]
    #expect(PlaybackHistory.oneLinePerShow(seasons, opens: nil).count == 2)
}

@Test func clearingRecentHistoryKeepsTheOlderLinesItFolded() {
    let recent = line("三体", source: "a", at: 1000), old = line("三体", source: "b", at: 10)
    let since = Date(timeIntervalSince1970: 500)
    #expect(PlaybackHistory.foldedCopies(of: [recent.id], in: [recent, old], since: since) == [recent.id])
    #expect(PlaybackHistory.foldedCopies(of: [recent.id], in: [recent, old]) == [recent.id, old.id])
}

// #11908: a drive's folder has no picture of its own.
@Test func aCloudFilesLineBorrowsTheSameShowsCover() {
    func covered(_ name: String, year: String? = nil) -> PlaybackHistoryEntry {
        var context = line(name, source: "a", year: year, at: 10).context
        context.poster = URL(string: "https://one.example/cover.jpg")
        return PlaybackHistoryEntry(context: context, position: 60, duration: 600, updatedAt: Date(timeIntervalSince1970: 10))
    }
    func cover(_ folder: String, _ lines: [PlaybackHistoryEntry]) -> URL? {
        PlaybackHistory.coverLine(for: line(folder, source: CloudFiles.sourceKey, at: 20).context, in: lines)?.poster
    }
    #expect(cover("美顺与长生", [line("美顺与长生", source: "b", at: 15), covered("美顺与长生")]) != nil)
    #expect(cover("美顺与长生.2026.S01.4K", [covered("美顺与长生", year: "2026")]) != nil)
    // A remake, a later season, another show.
    #expect(cover("三体 (2023)", [covered("三体", year: "2015")]) == nil)
    #expect(cover("庆余年 第二季", [covered("庆余年")]) == nil)
    #expect(cover("繁花", [covered("三体")]) == nil)
}

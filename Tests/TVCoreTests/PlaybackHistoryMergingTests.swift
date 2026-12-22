import Foundation
import Testing
@testable import TVCore

private func mergeEntry(video: String, source: String, sourceName: String = "Source", episode: String = "正片",
                        position: Double, duration: Double = 6000, minutesAgo: Double = 0, year: String? = "2024",
                        origin: String = "https://example.com/sub.json", videoID: String = "v1") -> PlaybackHistoryEntry {
    let context = PlaybackHistoryContext(origin: URL(string: origin)!, sourceKey: source, sourceName: sourceName,
                                         videoID: videoID, videoName: video, episodeID: "e1",
                                         episodeName: episode, episodeFlag: "line")
    context.year = year
    return PlaybackHistoryEntry(context: context, position: position, duration: duration,
                                updatedAt: Date().addingTimeInterval(-minutesAgo * 60))
}

@Test func historyMergesTheSameFilmAcrossSourcesAndEpisodeLabels() {
    let recent = mergeEntry(video: "猫鼬", source: "haiwai_v", sourceName: "海外聚合", episode: "正片",
                            position: 2882, duration: 5889, minutesAgo: 1)
    let older = mergeEntry(video: "猫鼬 · HD", source: "WexAiGuLu", sourceName: "咕噜秒播", episode: "HD",
                           position: 1474, duration: 6006, minutesAgo: 43)
    let groups = PlaybackHistoryMerger.groups([older, recent])
    #expect(groups.count == 1)
    let group = groups[0]
    #expect(group.entries.count == 2)
    #expect(group.sourceCount == 2)
    #expect(group.preferred.id == recent.id)
    #expect(group.mostRecent.id == recent.id)
    #expect(group.sources.map(\.id) == [recent.id, older.id])
    #expect(group.sources[0].isMostRecent)
    #expect(group.sources[0].isPreferred)
    #expect(!group.sources[1].isMostRecent)
    #expect(!group.sources[1].isPreferred)
}

@Test func historyFoldsCaseSpacingPunctuationAndTraditionalCharacters() {
    let a = mergeEntry(video: "MISSION: IMPOSSIBLE", source: "a", position: 100, minutesAgo: 3)
    let b = mergeEntry(video: "mission impossible", source: "b", position: 900, minutesAgo: 2)
    let c = mergeEntry(video: "機動搜查隊", source: "c", position: 500, minutesAgo: 1)
    let d = mergeEntry(video: "机动搜查队", source: "d", position: 200, minutesAgo: 5)
    let groups = PlaybackHistoryMerger.groups([a, b, c, d])
    #expect(groups.count == 2)
    #expect(groups[0].sourceCount == 2)
    #expect(groups[0].preferred.id == b.id)
    #expect(groups[1].sourceCount == 2)
    #expect(groups[1].preferred.id == c.id)
}

@Test func historyKeepsRemakesApartButAllowsAYearDisagreement() {
    let a = mergeEntry(video: "以他之名", source: "a", position: 100, minutesAgo: 1, year: "2022-05-01")
    let b = mergeEntry(video: "以他之名", source: "b", position: 200, minutesAgo: 2, year: "2023")
    let remake = mergeEntry(video: "以他之名", source: "c", position: 300, minutesAgo: 3, year: "2016年")
    let unknown = mergeEntry(video: "以他之名", source: "d", position: 400, minutesAgo: 4, year: nil)
    let groups = PlaybackHistoryMerger.groups([a, b, remake, unknown])
    #expect(groups.count == 2)
    #expect(groups[0].sourceCount == 3)
    #expect(groups[0].entries.contains { $0.id == unknown.id })
    #expect(groups[1].sourceCount == 1)
    #expect(groups[1].preferred.id == remake.id)
}

@Test func historyPicksFurthestUnfinishedProgressAndFallsBackToNewestWhenFinished() {
    let recentLow = mergeEntry(video: "复仇者联盟5", source: "a", position: 600, minutesAgo: 1)
    let olderHigh = mergeEntry(video: "复仇者联盟5", source: "b", position: 4022, duration: 8499, minutesAgo: 120)
    let finished = mergeEntry(video: "复仇者联盟5", source: "c", position: 7000, duration: 7000, minutesAgo: 200)
    let groups = PlaybackHistoryMerger.groups([recentLow, olderHigh, finished])
    #expect(groups.count == 1)
    #expect(groups[0].preferred.id == olderHigh.id)
    #expect(groups[0].sources.first { $0.isPreferred }?.id == olderHigh.id)
    #expect(groups[0].sources.first { $0.isMostRecent }?.id == recentLow.id)

    let allFinished = PlaybackHistoryMerger.groups([finished, mergeEntry(video: "复仇者联盟5", source: "d",
                                                                        position: 3000, duration: 3000, minutesAgo: 30)])
    #expect(allFinished[0].preferred.id == allFinished[0].mostRecent.id)
}

@Test func historyKeepsLatestRecordPerSourceAndCountsDuplicates() {
    let older = mergeEntry(video: "小黄人与大怪兽", source: "a", sourceName: "非凡资源", position: 100, minutesAgo: 60, videoID: "v1")
    let newest = mergeEntry(video: "小黄人与大怪兽", source: "a", sourceName: "非凡资源", position: 3460,
                            duration: 5455, minutesAgo: 5, videoID: "v1")
    let other = mergeEntry(video: "小黄人与大怪兽", source: "b", sourceName: "海外聚合", position: 500, minutesAgo: 20, videoID: "v2")
    let group = PlaybackHistoryMerger.groups([older, newest, other])[0]
    #expect(group.entries.count == 3)
    #expect(group.sourceCount == 2)
    #expect(group.sources.count == 2)
    #expect(group.sources[0].entry.id == newest.id)
    #expect(group.sources[0].recordCount == 2)
    #expect(group.sources[1].entry.id == other.id)
    #expect(group.sources[1].recordCount == 1)
}

@Test func historyGroupsOrderByNewestAndNeverLoseUntitledRecords() {
    #expect(PlaybackHistoryMerger.groups([]).isEmpty)
    let untitledA = mergeEntry(video: "   ", source: "a", position: 10, minutesAgo: 1)
    let untitledB = mergeEntry(video: "", source: "b", position: 20, minutesAgo: 2)
    let film = mergeEntry(video: "猫鼬", source: "c", position: 30, minutesAgo: 3)
    let groups = PlaybackHistoryMerger.groups([film, untitledB, untitledA])
    #expect(groups.count == 3)
    #expect(groups[0].preferred.id == untitledA.id)
    #expect(groups[1].preferred.id == untitledB.id)
    #expect(groups[2].preferred.id == film.id)
    #expect(Set(groups.map(\.id)).count == 3)
}

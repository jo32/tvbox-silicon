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

private func scratchDefaults() throws -> (UserDefaults, String) {
    let suite = "history-folding-" + UUID().uuidString
    return (try #require(UserDefaults(suiteName: suite)), suite)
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

@Test func yearsMoreThanOneApartAreTwoShows() {
    // A remake: both sources give a year, nine years apart.
    let remake = [line("红楼梦", source: "a", year: "2010", at: 20), line("红楼梦", source: "b", year: "1987", at: 10)]
    #expect(PlaybackHistory.oneLinePerShow(remake, opens: nil).count == 2)
    // Sources often disagree by a year, and a line without one goes with either.
    let near = [line("红楼梦", source: "a", year: "2010-07-01", at: 30), line("红楼梦", source: "b", year: "2011年", at: 20),
                line("红楼梦", source: "c", at: 10)]
    #expect(PlaybackHistory.oneLinePerShow(near, opens: nil).map(\.id) == [near[0].id])
    // The 1987 line joins neither the 2010 show nor the line without a year once that went with 2010.
    let three = [line("红楼梦", source: "a", year: "2010", at: 30), line("红楼梦", source: "c", at: 20),
                 line("红楼梦", source: "b", year: "1987", at: 10)]
    #expect(PlaybackHistory.oneLinePerShow(three, opens: nil).map(\.id) == [three[0].id, three[2].id])
    #expect(PlaybackHistory.foldedCopies(of: [three[0].id], in: three) == [three[0].id, three[1].id])
}

@Test func filesPodcastsAndListeningSourcesNeverFold() {
    let drive = line("Movie.2024.mkv", source: CloudFiles.sourceKey, at: 40)
    let driveAgain = line("Movie.2024.mkv", source: "b", at: 35)
    let podcast = line("Daily", source: PodcastLibrary.sourceKey, sourceName: PodcastLibrary.sourceName, at: 30)
    let podcastAgain = line("Daily", source: "c", at: 25)
    // Songs share names across artists.
    let song = line("晴天", source: "d", sourceName: "音乐 · 酷狗", at: 20)
    let songAgain = line("晴天", source: "e", sourceName: "音乐 · 网易", at: 15)
    let blank = line("   ", source: "f", at: 10), blankAgain = line("", source: "g", at: 5)
    #expect(PlaybackHistory.showKey(drive.context) == nil)
    #expect(PlaybackHistory.showKey(podcast.context) == nil)
    #expect(PlaybackHistory.showKey(song.context) == nil)
    #expect(PlaybackHistory.showKey(blank.context) == nil)
    let lines = [drive, driveAgain, podcast, podcastAgain, song, songAgain, blank, blankAgain]
    #expect(PlaybackHistory.oneLinePerShow(lines, opens: nil) == lines)
}

@Test func aShowShowsUnderTheSourceThisDeviceHas() {
    // The newest line's source isn't in this device's subscription: the older line that opens shows, as for a title
    // under two addresses (#2064).
    let gone = line("三体", source: "gone", at: 30), here = line("三体", source: "here", at: 20)
    let shown = PlaybackHistory.oneLinePerShow([gone, here], opens: { $0.sourceKey == "here" })
    #expect(shown.map(\.id) == [here.id])
    // Removing the shown line takes the one it stood for too.
    #expect(PlaybackHistory.foldedCopies(of: [here.id], in: [gone, here]) == [gone.id, here.id])
    // None opens: the newest.
    #expect(PlaybackHistory.oneLinePerShow([gone, here], opens: { _ in false }).map(\.id) == [gone.id])
}

@Test func clearingRecentHistoryKeepsTheOlderLinesItFolded() {
    let recent = line("三体", source: "a", at: 1000), old = line("三体", source: "b", at: 10)
    let since = Date(timeIntervalSince1970: 500)
    #expect(PlaybackHistory.foldedCopies(of: [recent.id], in: [recent, old], since: since) == [recent.id])
    #expect(PlaybackHistory.foldedCopies(of: [recent.id], in: [recent, old]) == [recent.id, old.id])
}

@Test func aLongNameIsReadOnlyAsFarAsTheLimit() {
    let long = String(repeating: "长", count: 100_000)
    let key = PlaybackHistory.showKey(line(long, source: "a", at: 1).context)
    #expect(key?.count == PlaybackHistory.showNameLimit)
    #expect(PlaybackHistory.showYear(String(repeating: "x", count: 10_000) + "2014") == nil)
    #expect(PlaybackHistory.showYear("2014-05-01") == 2014)
}

@Test @MainActor func mergingOnlyChangesWhatTheHistoryShows() async throws {
    let (defaults, suite) = try scratchDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file, defaults: defaults)
    for (source, seconds) in [("a", 10.0), ("b", 20), ("c", 30)] {
        history.record(line("三体", source: source, at: seconds).context, position: 60, duration: 600,
                       now: Date(timeIntervalSince1970: seconds))
    }
    let hidden = HiddenSources(defaults: defaults)
    let historyHidden = HiddenHistorySources(defaults: defaults)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden).count == 3)
    let merged = history.visibleEntries(hiding: hidden, excludingHistory: historyHidden, mergingSources: true)
    #expect(merged.map(\.context.sourceKey) == ["c"])
    // Nothing saved changed: turning merging off shows every line again.
    #expect(history.entries.count == 3)
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden, mergingSources: false).count == 3)

    // Source a's line is hidden from the history: it wasn't folded into the shown line, so removing that line keeps it.
    historyHidden.toggle(line("三体", source: "a", at: 10).context)
    let lines = history.visibleEntries(hiding: hidden, excludingHistory: historyHidden)
    history.remove(PlaybackHistory.foldedCopies(of: Set(merged.map(\.id)), in: lines))
    #expect(history.entries.map(\.context.sourceKey) == ["a"])
    #expect(history.visibleEntries(hiding: hidden, excludingHistory: historyHidden, mergingSources: true).isEmpty)
    #expect(await history.flushPersistence())
}

@Test func theMergeSwitchIsOnUntilTurnedOffAndKeptPerProfile() throws {
    let (one, oneSuite) = try scratchDefaults(), (two, twoSuite) = try scratchDefaults()
    defer { one.removePersistentDomain(forName: oneSuite); two.removePersistentDomain(forName: twoSuite) }
    #expect(HistorySourceMerging.isOn(one))
    HistorySourceMerging.set(false, in: one)
    #expect(!HistorySourceMerging.isOn(one))
    #expect(HistorySourceMerging.isOn(two))
    HistorySourceMerging.set(true, in: one)
    #expect(HistorySourceMerging.isOn(one))
}

@Test func unknownYearGroupUsesFirstKnownYearAndKeepsOtherYearsAndCutoffSeparate() {
    let title = "虚构测试剧"
    let undated = line(title, source: "fixture-a", at: 100)
    let firstYear = line(title, source: "fixture-b", year: "2010", at: 80)
    let otherYear = line(title, source: "fixture-c", year: "1987", at: 60)
    let nearFirst = line(title, source: "fixture-d", year: "2011", at: 40)
    let nearOther = line(title, source: "fixture-e", year: "1988", at: 20)
    let lines = [undated, firstYear, otherYear, nearFirst, nearOther]
    let groups = PlaybackHistory.showGroups(lines)
    #expect(groups.map { $0.map(\.id) } == [[undated.id, firstYear.id, nearFirst.id], [otherYear.id, nearOther.id]])
    #expect(PlaybackHistory.oneLinePerShow(lines, opens: nil).map(\.id) == [undated.id, otherYear.id])
    #expect(PlaybackHistory.oneLinePerShow(lines, opens: { $0.sourceKey == "fixture-c" || $0.sourceKey == "fixture-d" }).map(\.id)
            == [nearFirst.id, otherYear.id])
    // A recent-history cutoff includes the boundary but excludes older members;
    // calculations return IDs only, with no history store opened or modified.
    let cutoff = Date(timeIntervalSince1970: 80)
    #expect(PlaybackHistory.foldedCopies(of: [firstYear.id], in: lines, since: cutoff) == [undated.id, firstYear.id])
    #expect(PlaybackHistory.foldedCopies(of: [otherYear.id], in: lines) == [otherYear.id, nearOther.id])
    #expect(PlaybackHistory.foldedCopies(of: [firstYear.id], in: [firstYear, otherYear, nearOther]) == [firstYear.id])
    #expect(lines.map(\.id) == [undated.id, firstYear.id, otherYear.id, nearFirst.id, nearOther.id])
}

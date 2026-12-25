import Foundation
import Testing
@testable import TVCore

private func historyContext(video: String = "series", episode: String = "1", source: String = "source") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: source, sourceName: "Movies",
        videoID: video, videoName: "Series", episodeID: episode, episodeName: "Episode " + episode, episodeFlag: "line")
}

@Test @MainActor func playbackHistoryPersistsUpdatesAndDeletesWithoutStreamCredentials() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "history.json")
    let history = PlaybackHistory(file: file)
    history.record(historyContext(), position: 143.5, duration: 1800)
    #expect(history.persistenceError == nil)
    let restored = PlaybackHistory(file: file)
    #expect(restored.entries.first?.resumePosition == 143.5)
    #expect(restored.entries.first?.context.episodeName == "Episode 1")
    restored.record(historyContext(episode: "2"), position: 25, duration: 1800)
    #expect(restored.entries.count == 1)
    #expect(restored.entries.first?.context.episodeID == "2")
    restored.record(historyContext(source: "other"), position: 50, duration: 1800)
    #expect(restored.entries.count == 2)
    restored.remove(historyContext().id)
    #expect(PlaybackHistory(file: file).entries.count == 1)
    restored.clear()
    #expect(PlaybackHistory(file: file).entries.isEmpty)
    #expect(await history.flushPersistence())
}

@Test @MainActor func playbackHistoryRejectsInvalidProgressAndDoesNotOverwriteWithLoadingZero() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.record(historyContext(), position: 90, duration: 1800)
    for position in [0.0, -1, .nan, .infinity] { history.record(historyContext(), position: position, duration: 1800) }
    for duration in [-1.0, .nan, .infinity] { history.record(historyContext(), position: 10, duration: duration) }
    #expect(history.entries.first?.position == 90)
    history.record(historyContext(), position: 1900, duration: 1800)
    #expect(history.entries.first?.position == 1800)
    #expect(history.entries.first?.completed == true)
    #expect(history.entries.first?.resumePosition == 0)
    #expect(await history.flushPersistence())
}

@Test func playbackHistoryFindsTheSameEpisodeAfterReorderingAndRejectsMissingEpisodes() {
    let context = historyContext()
    let next = Episode(id: "1", name: "Episode 2", address: "fresh-2", flag: "line")
    let original = Episode(id: "9", name: "Episode 1", address: "fresh-1", flag: "line")
    #expect(context.episode(in: [next, original])?.address == "fresh-1")
    #expect(context.episode(in: [next]) == nil)
    #expect(context.episode(in: [Episode(id: "1", name: "Episode 1", address: "different-line", flag: "other")]) == nil)
    #expect(context.episode(in: [original, Episode(id: "10", name: "Episode 1", address: "ambiguous", flag: "line")]) == nil)
    // The details page opens on the line watched last even when it isn't the first line (#362).
    let otherLine = Episode(id: "20", name: "Episode 1", address: "first-line", flag: "other")
    #expect(context.episode(in: [otherLine, next, original])?.flag == "line")
}

@Test func aMissingSavedEpisodeSaysWhatTheSourceNoLongerHas() {
    let context = historyContext()
    let original = Episode(id: "9", name: "Episode 1", address: "a", flag: "line")
    let next = Episode(id: "1", name: "Episode 2", address: "b", flag: "line")
    let elsewhere = Episode(id: "2", name: "Episode 1", address: "c", flag: "other")
    #expect(context.missingEpisodeReason(in: [next, original]) == nil)
    #expect(context.missingEpisodeReason(in: []) == "empty")
    #expect(context.missingEpisodeReason(in: [Episode(id: "3", name: "Episode 2", address: "d", flag: "other")]) == "line")
    #expect(context.missingEpisodeReason(in: [elsewhere]) == "line-other")
    #expect(context.missingEpisodeReason(in: [next]) == "name")
    #expect(context.missingEpisodeReason(in: [next, elsewhere]) == "name-other")
    // Two other lines carrying the name stay ambiguous, and the reason still says so.
    let elsewhereToo = Episode(id: "4", name: "Episode 1", address: "g", flag: "third")
    #expect(context.missingEpisodeReason(in: [elsewhere, elsewhereToo]) == "line-other")
    #expect(context.missingEpisodeReason(in: [next, elsewhere, elsewhereToo]) == "name-other")
    #expect(context.missingEpisodeReason(in: [Episode(id: "8", name: "Episode 1", address: "e", flag: "line"), Episode(id: "10", name: "Episode 1", address: "f", flag: "line")]) == "ambiguous")
}

/// A drive aggregator numbers a drive's lines by the shares that answered: the file watched on 百度原画 is on
/// 百度原画#02 once the page lists a second share first, and back on 百度原画 when one share fails (#2994, #2922).
@Test func historyFindsItsFileOnARenumberedDriveLine() {
    let name = "[4.5GB]第05集.mp4【梁静十五日/YAZHI】"
    func context(_ flag: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "nodejs_wogg", sourceName: "玩偶",
            videoID: "v", videoName: "两京十五日", episodeID: "0-4", episodeName: name, episodeFlag: flag)
    }
    let other = (1...6).map { Episode(id: "0-\($0 - 1)", name: "[2.7GB]S01E0\($0).mp4【L-2京十五日/4K】", address: "a\($0)", flag: "百度原画#01") }
    let yazhi = (1...6).map { Episode(id: "1-\($0 - 1)", name: "[4.\($0 == 5 ? 5 : 1)GB]第0\($0)集.mp4【梁静十五日/YAZHI】", address: "b\($0)", flag: "百度原画#02") }
    let fast = yazhi.map { Episode(id: "2-" + $0.id, name: $0.name, address: $0.address, flag: "百度原画(无限)#02") }
    let now = other + yazhi + fast
    // Saved on the only Baidu share, or on the one numbered first then.
    #expect(context("百度原画").episode(in: now) == yazhi[4])
    #expect(context("百度原画#01").episode(in: now) == yazhi[4])
    // Saved as #02, now the only share that answered.
    let alone = yazhi.map { Episode(id: $0.id, name: $0.name, address: $0.address, flag: "百度原画") }
    #expect(context("百度原画#02").episode(in: alone) == alone[4])
    // Continue goes on along the line the file is on now.
    let finished = PlaybackHistoryEntry(context: context("百度原画"), position: 100, duration: 100, updatedAt: Date())
    #expect(finished.continuation(in: now) == yazhi[5])
    #expect(EpisodePlaylist(now).previous(before: context("百度原画")) == yazhi[3])
    // Never another drive's or another mode's line, nor a name two lines of the drive both have.
    #expect(context("夸克原画#01").episode(in: now) == nil)
    #expect(context("百度极速").episode(in: now) == nil)
    let twice = now + yazhi.map { Episode(id: "3-" + $0.id, name: $0.name, address: $0.address, flag: "百度原画#03") }
    #expect(context("百度原画").episode(in: twice) == nil)
    // The saved line, when it is there, wins as before.
    #expect(context("百度原画(无限)#02").episode(in: now) == fast[4])
    #expect(PlaybackHistoryContext.lineFamily("百度原画#02") == "百度原画")
    #expect(PlaybackHistoryContext.lineFamily("线路#A") == "线路#A")
    #expect(PlaybackHistoryContext.lineFamily("#1") == "#1")
}

/// A source renames its lines outright: the saved line is gone, but the episode is still listed under the new
/// line name. A name unique in the whole list identifies it; a name several lines share does not (#8489).
@Test func historyFindsItsEpisodeOnARenamedLine() {
    let context = historyContext()
    let renamed = Episode(id: "7", name: "Episode 1", address: "renamed-line", flag: "高清线路")
    let others = [Episode(id: "8", name: "Episode 2", address: "b", flag: "高清线路"),
                  Episode(id: "9", name: "Episode 2", address: "c", flag: "备用线路")]
    #expect(context.episode(in: [renamed]) == nil)
    #expect(context.resumeEpisode(inFreshDetail: others + [renamed]) == renamed)
    // The same name on two lines is ambiguous: never guess which one was watched.
    let twin = Episode(id: "10", name: "Episode 1", address: "twin", flag: "备用线路")
    #expect(context.resumeEpisode(inFreshDetail: [renamed, twin]) == nil)
    let next = Episode(id: "12", name: "Episode 2", address: "next", flag: "line")
    #expect(context.resumeEpisode(inFreshDetail: [renamed, next]) == nil)
    let blank = PlaybackHistoryContext(origin: context.origin, sourceKey: "a", sourceName: "A", videoID: "1",
                                       videoName: "Series", episodeID: "1", episodeName: "  ", episodeFlag: "line")
    #expect(blank.resumeEpisode(inFreshDetail: [Episode(id: "1", name: "  ", address: "b", flag: "other")]) == nil)
    // The saved line, when it is there, still wins over the renamed one.
    let saved = Episode(id: "11", name: "Episode 1", address: "saved-line", flag: "line")
    #expect(context.resumeEpisode(inFreshDetail: [renamed, saved]) == saved)
}

/// A source renames its episode files ("[1.5GB]1-4K.mp4" becomes "E01.mp3"): the saved name is gone from its
/// own line, and the episode number, once on that line, is what identifies it (#8588).
@Test func historyResumesARenamedEpisodeFileByItsNumber() {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "a",
        sourceName: "A", videoID: "1", videoName: "Series", episodeID: "0",
        episodeName: "[1.5GB]1-4K.mp4", episodeFlag: "百度原画#01")
    let first = Episode(id: "a", name: "E01.mp3", address: "a", flag: "百度原画#01")
    let second = Episode(id: "b", name: "E02.mp3", address: "b", flag: "百度原画#01")
    #expect(context.resumeEpisode(inFreshDetail: [second, first]) == first)
    // The line renumbered among the drive's shares at the same time: still its number, once in the family.
    let renumbered = Episode(id: "c", name: "E01.mp3", address: "c", flag: "百度原画#02")
    #expect(context.resumeEpisode(inFreshDetail: [renumbered]) == renumbered)
    // Two shares with that number, or the saved line still there without it: never guess.
    let third = Episode(id: "f", name: "E01.mp4", address: "f", flag: "百度原画#03")
    #expect(context.resumeEpisode(inFreshDetail: [renumbered, third]) == nil)
    #expect(context.resumeEpisode(inFreshDetail: [renumbered, second]) == nil)
    // Two episodes of the line with that number, or the number only on another line: never guess.
    let twin = Episode(id: "d", name: "第1集", address: "d", flag: "百度原画#01")
    #expect(context.resumeEpisode(inFreshDetail: [first, twin]) == nil)
    let elsewhere = Episode(id: "e", name: "E01.mp3", address: "e", flag: "夸克原画")
    #expect(context.resumeEpisode(inFreshDetail: [second, elsewhere]) == nil)
    #expect(context.resumeEpisode(inFreshDetail: [elsewhere]) == nil)
}

/// #8588 as reported: saved on the drive's second share, which is gone; its one line left has other files, beside
/// another drive's lines with the same episodes.
@Test func historyResumesTheReportedRenamedEpisode() {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "a",
        sourceName: "A", videoID: "1", videoName: "Series", episodeID: "0",
        episodeName: "[1.5GB]1-4K.mp4【新LZ】", episodeFlag: "夸克原画#02")
    let listed = ["夸克原画", "百度原画", "百度原画(无限)"].flatMap { flag in
        (1...14).map { Episode(id: "\(flag)\($0)", name: String(format: "[3.8GB]E%02d.mp3【XINLZ-2】", $0), address: "\($0)", flag: flag) }
    }
    #expect(context.resumeEpisode(inFreshDetail: listed) == listed.first)
}

@Test func playerTitleShowsADuplicatedNameOnlyOnce() {
    func context(video: String, episode: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
            videoID: "v", videoName: video, episodeID: "e", episodeName: episode, episodeFlag: "line")
    }
    // The same name twice reads once, not "第1集 · 第1集" (#2363).
    #expect(context(video: "第1集", episode: "第1集").displayName == "第1集")
    #expect(context(video: "第1集 ", episode: " 第1集").displayName == "第1集")
    // Different names still read as "video · episode".
    #expect(context(video: "Series", episode: "Episode 2").displayName == "Series · Episode 2")
    #expect(context(video: "Series", episode: "").displayName == "Series")
    // A bare episode number uses the same localized short label as the episode picker.
    #expect(PlaybackHistoryContext.displayName(video: "绝命毒师第一季", episode: "1", language: "zh-Hans")
            == "绝命毒师第一季 · 第1集")
    #expect(PlaybackHistoryContext.displayName(video: "Breaking Bad Season 1", episode: "1", language: "en")
            == "Breaking Bad Season 1 · Episode 1")
}

@Test func playerHeaderFollowsIndependentlyNamedVideosWithoutRenamingSeriesOrHistory() throws {
    let line = [
        Episode(id: "a", name: "The Garden", address: "a", flag: "line"),
        Episode(id: "b", name: "The River", address: "b", flag: "line"),
        Episode(id: "c", name: "A Quiet Walk", address: "c", flag: "line"),
        Episode(id: "d", name: "The River", address: "d", flag: "another")
    ]
    let playlist = EpisodePlaylist(line)
    func context(_ episode: Episode, video: String = "The Garden") -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
            videoID: "v", videoName: video, episodeID: episode.id, episodeName: episode.name, episodeFlag: episode.flag)
    }
    let matching = playlist.linesNamedAfterFirstEpisode(videoName: "The Garden")
    #expect(matching == ["line"])
    let first = context(line[0])
    let second = context(try #require(playlist.next(after: first)))
    let third = context(try #require(playlist.next(after: second)))
    #expect(first.playerTitle(linesNamedAfterFirstEpisode: matching) == "The Garden")
    #expect(second.playerTitle(linesNamedAfterFirstEpisode: matching) == "The River")
    #expect(third.playerTitle(linesNamedAfterFirstEpisode: matching) == "A Quiet Walk")
    #expect(second.displayName == "The Garden · The River")
    #expect(first.id == second.id)
    #expect(context(line[3]).playerTitle(linesNamedAfterFirstEpisode: matching) == "The Garden · The River")

    let regular = playlist.linesNamedAfterFirstEpisode(videoName: "Series")
    #expect(regular.isEmpty)
    #expect(context(line[1], video: "Series").playerTitle(linesNamedAfterFirstEpisode: regular) == "Series · The River")
    let numbered = context(Episode(id: "e", name: "Episode 2", address: "e", flag: "line"))
    #expect(numbered.playerTitle(linesNamedAfterFirstEpisode: matching) == "The Garden · Episode 2")
    #expect(second.playerTitle(linesNamedAfterFirstEpisode: []) == second.displayName)
}

@Test func shownTitleFollowsTheSeasonLineBeingWatched() {
    func context(video: String, flag: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
            videoID: "v", videoName: video, episodeID: "e", episodeName: "第2集", episodeFlag: flag)
    }
    // One video holding every season as lines (#9058): watching the 第3季 line of a title saved as 第二季
    // shows 第三季 in Watch Now, history and the player, while the saved name and identity stay.
    let watching = context(video: "持械入宋：第二季", flag: "第3季")
    #expect(watching.displayVideoName == "持械入宋：第三季")
    #expect(watching.displayName == "持械入宋：第三季 · 第2集")
    #expect(watching.videoName == "持械入宋：第二季")
    #expect(watching.titleKey == context(video: "持械入宋：第二季", flag: "第2季").titleKey)
    // The same season, a line naming no season, and a title naming none are all left as saved.
    #expect(context(video: "持械入宋：第二季", flag: "第2季").displayVideoName == "持械入宋：第二季")
    #expect(context(video: "持械入宋：第二季", flag: "4K线").displayVideoName == "持械入宋：第二季")
    #expect(context(video: "持械入宋", flag: "第3季").displayVideoName == "持械入宋")
    #expect(context(video: "The Bear S2", flag: "Season 3").displayVideoName == "The Bear S3")
}

@Test func anEpisodePickedFromAListResumesWhereItStopped() {
    let entry = PlaybackHistoryEntry(context: historyContext(episode: "2"), position: 163, duration: 327,
                                     updatedAt: Date(timeIntervalSince1970: 0))
    let watched = Episode(id: "0-1", name: "Episode 2", address: "fresh-2", flag: "line")
    let next = Episode(id: "0-2", name: "Episode 3", address: "fresh-3", flag: "line")
    let otherLine = Episode(id: "1-1", name: "Episode 2", address: "other-2", flag: "other")
    // Picking the episode watched last picks it up; another episode or another line starts at 0 (#593).
    #expect(entry.resumePosition(for: watched) == 163)
    #expect(entry.resumePosition(for: next) == nil)
    #expect(entry.resumePosition(for: otherLine) == nil)
    // A finished entry and one barely started both start at 0, as `resumePosition` says.
    let finished = PlaybackHistoryEntry(context: historyContext(episode: "2"), position: 327, duration: 327,
                                        updatedAt: Date(timeIntervalSince1970: 0))
    let barely = PlaybackHistoryEntry(context: historyContext(episode: "2"), position: 0.5, duration: 327,
                                      updatedAt: Date(timeIntervalSince1970: 0))
    #expect(finished.resumePosition(for: watched) == nil)
    #expect(barely.resumePosition(for: watched) == nil)
}

@Test func continueGoesOnToTheNextEpisodeOnceOneIsFinished() {
    let first = Episode(id: "0-0", name: "Episode 1", address: "fresh-1", flag: "line")
    let watched = Episode(id: "0-1", name: "Episode 2", address: "fresh-2", flag: "line")
    let next = Episode(id: "0-2", name: "Episode 3", address: "fresh-3", flag: "line")
    let otherLine = Episode(id: "1-2", name: "Episode 3", address: "other-3", flag: "other")
    let episodes = [first, watched, otherLine, next]
    func entry(_ episode: String, at position: Double) -> PlaybackHistoryEntry {
        PlaybackHistoryEntry(context: historyContext(episode: episode), position: position, duration: 327,
                             updatedAt: Date(timeIntervalSince1970: 0))
    }
    // Half watched: Continue picks that episode up. Finished: the next one on its line, not the first (#593).
    #expect(entry("2", at: 163).continuation(in: episodes) == watched)
    #expect(entry("2", at: 327).continuation(in: episodes) == next)
    // The line's last episode finished, or the episode gone from the details: Play starts the line instead.
    #expect(entry("3", at: 327).continuation(in: episodes) == nil)
    #expect(entry("2", at: 163).continuation(in: [first, next]) == nil)
}

@Test @MainActor func playbackHistoryBoundsAndRecoversItsPersistentFile() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("broken history".utf8).write(to: file)
    let history = PlaybackHistory(file: file)
    #expect(history.entries.isEmpty)
    for index in 0...PlaybackHistory.limit {
        history.record(historyContext(video: String(index)), position: 10, duration: 100,
                       now: Date(timeIntervalSince1970: Double(index)))
    }
    #expect(history.entries.count == PlaybackHistory.limit)
    #expect(history.entries.first?.context.videoID == String(PlaybackHistory.limit))
    #expect(history.entries.contains { $0.context.videoID == "0" } == false)
    #expect(PlaybackHistory(file: file).entries == history.entries)
    #expect(await history.flushPersistence())
}

@Test func historyResumeClampsChangedDurationsAndCoexistsWithSegmentSkipping() {
    #expect(PlaybackHistoryEntry.resumeTarget(143.5, duration: 1800) == 143.5)
    #expect(PlaybackHistoryEntry.resumeTarget(143.5, duration: 100) == 99.75)
    #expect(PlaybackHistoryEntry.resumeTarget(.nan, duration: 1800) == nil)
    #expect(PlaybackHistoryEntry.resumeTarget(10, duration: .infinity) == nil)
    var pass = EpisodeSkipPass()
    let settings = EpisodeSkipSettings(enabled: true, introEnd: 90, outroLength: 120)
    #expect(pass.target(time: 143.5, duration: 1800, playing: true, settings: settings) == nil)
    #expect(pass.target(time: 20, duration: 1800, playing: true, settings: settings) == nil)
    #expect(pass.target(time: 1680, duration: 1800, playing: true, settings: settings) == 1799.95)
}

@Test func historyChannelDecodesLegacyFavoritesAndDoesNotNeedAnOldStreamToResume() throws {
    let legacy = Data(#"{"name":"Live","group":"TV","url":"https://example.com/live.m3u8","headers":{}}"#.utf8)
    let channel = try JSONDecoder().decode(Channel.self, from: legacy)
    #expect(channel.historyContext == nil)
    #expect(channel.resumePosition == nil)
    let encoded = try JSONEncoder().encode(historyContext())
    let text = String(decoding: encoded, as: UTF8.self)
    #expect(!text.contains("headers"))
    #expect(!text.contains("address"))
}

@Test func detailsWithoutAPosterKeepTheListOrSavedOne() {
    let list = URL(string: "https://img.example.com/list.jpg")!, own = URL(string: "https://img.example.com/own.jpg")!
    let bare = Video(id: "1", name: "肖申克的救赎", year: "1994", episodes: [Episode(id: "0-0", name: "正片", address: "a", flag: "line")])
    let kept = bare.keepingPoster(list, headers: ["Referer": "https://example.com/"])
    #expect(kept.poster == list && kept.posterHeaders == ["Referer": "https://example.com/"])
    #expect(kept.name == bare.name && kept.year == "1994" && kept.episodes == bare.episodes)
    // A poster of its own wins, and no fallback leaves it as it was.
    let posted = Video(id: "1", name: "x", poster: own)
    #expect(posted.keepingPoster(list).poster == own)
    #expect(bare.keepingPoster(nil).poster == nil)
}

@Test func theSameEpisodeOnAnotherLineGoesOnFromWhereItWas() {
    let entry = PlaybackHistoryEntry(context: historyContext(episode: "2"), position: 1200, duration: 2700,
                                     updatedAt: Date(timeIntervalSince1970: 0))
    let line = [Episode(id: "0-1", name: "Episode 1", address: "a1", flag: "line"), Episode(id: "0-2", name: "Episode 2", address: "a2", flag: "line")]
    // The same name on another line (#1300); below, the same number under another name.
    let sameName = [Episode(id: "1-1", name: "Episode 1", address: "b1", flag: "other"), Episode(id: "1-2", name: "Episode 2", address: "b2", flag: "other")]
    #expect(entry.resumePosition(for: sameName[1], among: line + sameName) == 1200)
    #expect(entry.resumePosition(for: sameName[0], among: line + sameName) == nil, "another episode starts at 0")
    let numbered = PlaybackHistoryEntry(context: PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source",
        sourceName: "Movies", videoID: "series", videoName: "Series", episodeID: "0-2", episodeName: "第01集", episodeFlag: "line"),
        position: 600, duration: 2700, updatedAt: Date(timeIntervalSince1970: 0))
    let other = [Episode(id: "1-1", name: "第1集", address: "c1", flag: "other"), Episode(id: "1-2", name: "第2集", address: "c2", flag: "other")]
    #expect(numbered.resumePosition(for: other[0], among: other) == 600)
    #expect(numbered.resumePosition(for: other[1], among: other) == nil)
    // A film: each line's only video, whatever the lines call it.
    let film = PlaybackHistoryEntry(context: PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source",
        sourceName: "Movies", videoID: "film", videoName: "Film", episodeID: "0", episodeName: "HD中字", episodeFlag: "line"),
        position: 4500, duration: 9000, updatedAt: Date(timeIntervalSince1970: 0))
    let lines = [Episode(id: "0", name: "HD中字", address: "f1", flag: "line"), Episode(id: "1", name: "正片", address: "f2", flag: "other")]
    #expect(film.resumePosition(for: lines[1], among: lines) == 4500)
    // Two videos called the same on the other line: which one is unknown, so it starts at 0.
    let twice = [Episode(id: "2-1", name: "Episode 2", address: "d1", flag: "third"), Episode(id: "2-2", name: "Episode 2", address: "d2", flag: "third")]
    #expect(entry.resumePosition(for: twice[0], among: line + twice) == nil)
}

/// A drive line stopped at 761 s, the next line failed before it showed anything, and the third started at 0 (#8691).
@Test func aLineThatNeverPlayedPassesItsStartOnToTheNextLine() {
    let episodes = ["line", "other", "third"].flatMap { flag in
        (1...2).map { Episode(id: "\(flag)-\($0)", name: "Episode \($0)", address: "\(flag)\($0)", flag: flag) }
    }
    func context(_ episode: Episode) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
                               videoID: "series", videoName: "Series", episodeID: episode.id, episodeName: episode.name, episodeFlag: episode.flag)
    }
    let saved = PlaybackHistoryEntry(context: context(episodes[1]), position: 761, duration: 2742, updatedAt: .now)
    func start(_ episode: Episode, after playing: Episode, startedAt: Double?) -> Double? {
        PlaybackHistoryEntry.resumePosition(for: episode, among: episodes, after: context(playing), startedAt: startedAt, saved: saved)
    }
    #expect(start(episodes[3], after: episodes[1], startedAt: 620) == 761, "the position saved while it played counts")
    #expect(start(episodes[5], after: episodes[3], startedAt: 761) == 761)
    #expect(start(episodes[4], after: episodes[3], startedAt: 761) == nil, "another episode starts at 0")
    #expect(start(episodes[5], after: episodes[3], startedAt: nil) == nil)
}

@Test func aMissingEpisodeIsNamedWithWhereItStopped() {
    let site = Site(key: "source", name: "Source", type: 1, api: "https://a.example/api", raw: [:])
    let video = Video(id: "v", name: "龙飞凤舞", year: "2014", episodes: [Episode(id: "0-12", name: "第012集", address: "a", flag: "line"),
                                                                    Episode(id: "0-13", name: "", address: "b", flag: "line")])
    let context = PlaybackHistoryContext(origin: URL(string: "https://a.example/sub.json")!, site: site, video: video, episode: video.episodes[0])
    // The time as the player writes it: an hour in is 1:58:08, not 118:08 (#5464).
    let long = context.episodeUnavailableMessage(stoppedAt: 7088)
    #expect(long.contains("第012集") && long.contains("1:58:08") && !long.contains("118:08"))
    #expect(context.episodeUnavailableMessage(stoppedAt: 1770).contains("29:30"))
    // No position to speak of: the episode alone, not "at 0:00".
    for position in [nil, 0, 0.4] as [Double?] {
        let message = context.episodeUnavailableMessage(stoppedAt: position)
        #expect(message.contains("第012集") && !message.contains("0:00"))
    }
    // An episode without a name is the video's.
    let unnamed = PlaybackHistoryContext(origin: URL(string: "https://a.example/sub.json")!, site: site, video: video, episode: video.episodes[1])
    #expect(unnamed.episodeUnavailableMessage(stoppedAt: 90).contains("龙飞凤舞"))
}

@Test @MainActor func aTitleOnAnotherSourceGoesOnFromWhereItWas() async throws {
    let suite = "history.crossSource." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file, defaults: defaults)

    let subA = URL(string: "https://a.example/sub.json")!
    let subB = URL(string: "https://b.example/sub.json")!
    let siteA = Site(key: "sourceA", name: "Source A", type: 1, api: "https://a.example/api", raw: [:])
    let siteB = Site(key: "sourceB", name: "Source B", type: 1, api: "https://b.example/api", raw: [:])
    let videoA = Video(id: "vA", name: "龙飞凤舞", year: "2014", episodes: [Episode(id: "0-12", name: "第012集", address: "a", flag: "line")])
    let episodeA = videoA.episodes[0]
    history.record(PlaybackHistoryContext(origin: subA, site: siteA, video: videoA, episode: episodeA), position: 7088, duration: 7895)

    // The other source's copy of the same title: its page's own history is empty, so the same episode by its
    // number goes on from where the source before left it (#5388).
    let other = [Episode(id: "1-12", name: "第12集", address: "b", flag: "yuanhua"), Episode(id: "1-13", name: "第13集", address: "b2", flag: "yuanhua")]
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞") == 7088)
    #expect(history.crossSourcePosition(for: other[1], among: other, title: "龙飞凤舞") == nil, "another episode starts at 0")
    // The title matches however it is cased or spaced; a different title carries nothing over.
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞 ") == 7088)
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞2015") == nil)
    // Two episodes of that number on one line of the other copy: which one is unknown.
    let doubled = [Episode(id: "2-12", name: "第12集", address: "c", flag: "line"), Episode(id: "2-13", name: "第12集", address: "c2", flag: "line")]
    #expect(history.crossSourcePosition(for: doubled[0], among: doubled, title: "龙飞凤舞") == nil)
    // Most sources list every episode once per line: the episode is alone on its own line, and each line's goes on.
    let lines = other + [Episode(id: "3-12", name: "第12集", address: "d", flag: "backup"), Episode(id: "3-13", name: "第13集", address: "d2", flag: "backup")]
    #expect(history.crossSourcePosition(for: lines[0], among: lines, title: "龙飞凤舞") == 7088)
    #expect(history.crossSourcePosition(for: lines[2], among: lines, title: "龙飞凤舞") == 7088)
    #expect(history.crossSourcePosition(for: lines[3], among: lines, title: "龙飞凤舞") == nil)
    // A year apart is the same show (sources disagree by one); a remake of the name is not.
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞", year: "2015-01-02") == 7088)
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞", year: "1998") == nil)
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞", year: "") == 7088)

    // Finished on a third source since: the newest record of the episode decides, so it starts over.
    let siteC = Site(key: "sourceC", name: "Source C", type: 1, api: "https://c.example/api", raw: [:])
    let videoC = Video(id: "vC", name: "龙飞凤舞", year: "2014", episodes: [Episode(id: "0-12", name: "12", address: "c", flag: "line")])
    history.record(PlaybackHistoryContext(origin: subB, site: siteC, video: videoC, episode: videoC.episodes[0]), position: 7895, duration: 7895)
    #expect(history.crossSourcePosition(for: other[0], among: other, title: "龙飞凤舞") == nil)

    // A film is its line's only video, whatever each source calls it; a numbered episode is no film.
    let film = Video(id: "fA", name: "沙丘", year: "2021", episodes: [Episode(id: "0-0", name: "HD中字", address: "f", flag: "line")])
    history.record(PlaybackHistoryContext(origin: subA, site: siteA, video: film, episode: film.episodes[0]), position: 1200, duration: 9300)
    let copies = [Episode(id: "1-0", name: "正片", address: "g", flag: "one"), Episode(id: "2-0", name: "1080P", address: "g2", flag: "two")]
    #expect(history.crossSourcePosition(for: copies[0], among: copies, title: "沙丘", year: "2021") == 1200)
    #expect(history.crossSourcePosition(for: copies[1], among: copies, title: "沙丘", year: "2021") == 1200)
    let parts = [Episode(id: "1-0", name: "正片", address: "g", flag: "one"), Episode(id: "1-1", name: "花絮", address: "g3", flag: "one")]
    #expect(history.crossSourcePosition(for: parts[0], among: parts, title: "沙丘") == nil, "which of the two it was is unknown")
    #expect(history.crossSourcePosition(for: [Episode(id: "1-0", name: "第1集", address: "g", flag: "one")][0],
                                        among: [Episode(id: "1-0", name: "第1集", address: "g", flag: "one")], title: "沙丘") == nil)
}

@Test @MainActor func hiddenSourcesStayOutOfVisiblePlaybackHistoryUntilUnhidden() async throws {
    let suite = "history.hidden." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }

    let subA = URL(string: "https://one.example/a.json")!
    let subB = URL(string: "https://two.example/b.json")!
    let mergedOrigin = subA
    let siteA = Site(key: "dup", name: "Source A", type: 1, api: "https://a.example/api", raw: ["key": .string("dup")],
                     provenance: SourceProvenance(origin: subA, spider: nil))
    let siteB = Site(key: "dup@subB", name: "Source B", type: 1, api: "https://b.example/api", raw: ["key": .string("dup")],
                     provenance: SourceProvenance(origin: subB, spider: nil))
    let siteC = Site(key: "other", name: "Other", type: 1, api: "https://a.example/other", raw: ["key": .string("other")],
                     provenance: SourceProvenance(origin: subA, spider: nil))

    let episode = Episode(id: "1", name: "Episode 1", address: "a", flag: "line")
    let history = PlaybackHistory(file: file, defaults: defaults)
    history.record(PlaybackHistoryContext(origin: mergedOrigin, site: siteA, video: Video(id: "vA", name: "Show A"), episode: episode),
                   position: 60, duration: 600, now: Date(timeIntervalSince1970: 10))
    history.record(PlaybackHistoryContext(origin: mergedOrigin, site: siteB, video: Video(id: "vB", name: "Show B"), episode: episode),
                   position: 60, duration: 600, now: Date(timeIntervalSince1970: 20))
    history.record(PlaybackHistoryContext(origin: mergedOrigin, site: siteC, video: Video(id: "vC", name: "Show C"), episode: episode),
                   position: 60, duration: 600, now: Date(timeIntervalSince1970: 30))

    let hidden = HiddenSources(defaults: defaults)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["vC", "vB", "vA"])

    // Hiding siteA hides only its history, not another subscription's source with the same sourceKey.
    hidden.insert(siteA, origin: mergedOrigin)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["vC", "vB"])
    #expect(history.entries.count == 3)

    // Hiding a merged site whose key was renamed still matches its original sourceKey and provenance origin.
    hidden.insert(siteB, origin: mergedOrigin)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["vC"])

    // Moving a subscription's address keeps its hidden source's history hidden.
    let movedA = URL(string: "https://mirror.example/a.json")!
    hidden.moveOrigin(from: subA, to: movedA)
    history.moveOrigin(from: subA, to: movedA)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["vC"])

    // Unhiding brings the saved history back intact.
    let movedSiteA = Site(key: "dup", name: "Source A", type: 1, api: "https://a.example/api", raw: ["key": .string("dup")],
                          provenance: SourceProvenance(origin: movedA, spider: nil))
    hidden.toggle(movedSiteA, origin: mergedOrigin)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["vC", "vA"])
    #expect(await history.flushPersistence())
}

@Test @MainActor func hiddenCloudDriveStaysOutOfVisiblePlaybackHistory() async throws {
    let suite = "history.hidden.cloud." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }

    let subscriptionOrigin = URL(string: "https://one.example/a.json")!
    // A folder watched in Cloud Files: its history keeps one sourceKey for every drive and an origin of its own,
    // while the drive hides under its site key and the subscription's origin (#2360).
    let history = PlaybackHistory(file: file, defaults: defaults)
    let folder = PlaybackHistoryContext(origin: URL(string: "tvbox-files://quark")!, sourceKey: CloudFiles.sourceKey,
        sourceName: "Quark", videoID: "folder", videoName: "Series", episodeID: "file",
        episodeName: "Episode 1", episodeFlag: "quark")
    history.record(folder, position: 60, duration: 600, now: Date(timeIntervalSince1970: 10))
    let hidden = HiddenSources(defaults: defaults)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["folder"])

    // Hiding the drive hides its watched folder; another drive's folder is untouched.
    hidden.insert(CloudFilesSource.site(.quark), origin: subscriptionOrigin)
    #expect(history.visibleEntries(hiding: hidden).isEmpty)
    let other = PlaybackHistoryContext(origin: URL(string: "tvbox-files://uc")!, sourceKey: CloudFiles.sourceKey,
        sourceName: "UC", videoID: "other", videoName: "Other", episodeID: "file",
        episodeName: "Episode 1", episodeFlag: "uc")
    history.record(other, position: 60, duration: 600, now: Date(timeIntervalSince1970: 20))
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["other"])

    // Unhiding brings the folder back.
    hidden.toggle(CloudFilesSource.site(.quark), origin: subscriptionOrigin)
    #expect(history.visibleEntries(hiding: hidden).map(\.context.videoID) == ["other", "folder"])
    #expect(await history.flushPersistence())
}

@Test @MainActor func playbackHistoryWaitsForItsBackgroundWritesWhenQuitting() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    for second in 10...40 { history.record(historyContext(video: "quit"), position: Double(second), duration: 1200) }
    history.waitForPendingWrites()
    // Read from disk, not through the shared writer's pending snapshot.
    let saved = try JSONDecoder().decode([PlaybackHistoryEntry].self, from: Data(contentsOf: file))
    #expect(saved.map(\.context.videoID) == ["quit"])
    #expect(saved.first?.position == 40)
}

/// #2064: the same title under two subscription addresses (one moved here, the other still synced from another
/// device) shows once; both copies stay saved under their own ids, and removing the line removes both.
@Test @MainActor func playbackHistoryShowsATitleWatchedUnderTwoAddressesOnce() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    let none = HiddenSources(defaults: try #require(UserDefaults(suiteName: "history-\(UUID().uuidString)")))
    func context(_ origin: String, video: String = "v", name: String = "T", source: String = "s") -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: origin)!, sourceKey: source, sourceName: "S", videoID: video, videoName: name,
                               episodeID: "e", episodeName: "E", episodeFlag: "f")
    }
    let old = context("http://192.168.31.6/sub.json"), moved = context("https://example.com/sub.json")
    #expect(old.id != moved.id && old.titleKey == moved.titleKey)
    // Another source, another video, or another name under the same ID is another title.
    #expect(old.titleKey != context("http://192.168.31.6/sub.json", source: "t").titleKey)
    #expect(old.titleKey != context("http://192.168.31.6/sub.json", video: "w").titleKey)
    #expect(old.titleKey != context("http://192.168.31.6/sub.json", name: "U").titleKey)
    // Cloud Files titles are told apart by drive.
    let driveA = context("tvbox-files://a", source: CloudFiles.sourceKey), driveB = context("tvbox-files://b", source: CloudFiles.sourceKey)
    #expect(driveA.titleKey != driveB.titleKey)

    history.adopt([
        PlaybackHistoryEntry(context: old, position: 115, duration: 600, updatedAt: Date(timeIntervalSince1970: 20)),
        PlaybackHistoryEntry(context: moved, position: 115, duration: 600, updatedAt: Date(timeIntervalSince1970: 20)),
        PlaybackHistoryEntry(context: context("https://example.com/sub.json", video: "w", name: "U"), position: 5, duration: 600,
                             updatedAt: Date(timeIntervalSince1970: 10)),
    ])
    #expect(history.entries.count == 3)
    let shown = history.visibleEntries(hiding: none)
    #expect(shown.map(\.context.videoID) == ["v", "w"])
    // The copy whose address this device has wins, even when it is not the newest.
    let here = history.visibleEntries(hiding: none) { $0.origin.host == "example.com" }
    #expect(here.first?.id == moved.id)
    let there = history.visibleEntries(hiding: none) { $0.origin.host == "192.168.31.6" }
    #expect(there.first?.id == old.id)
    history.remove(moved.id)
    #expect(history.entries.map(\.context.videoID) == ["w"])
}

/// #9821: Continue Playing looks the source up again. A line synced from another device can keep
/// that device's subscription address while this device has the same source under its own.
@Test func historyFindsTheSourceWhenTheSubscriptionAddressDiffers() throws {
    let here = URL(string: "https://example.com/sub.json")!
    let there = URL(string: "http://192.168.31.6:8899/sub.json")!
    let document: [String: Any] = ["sites": [
        ["key": "hongguo", "name": "红果短剧", "type": 3, "api": "https://hongguo.example/api"],
        ["key": "other", "name": "Other", "type": 1, "api": "https://other.example/api"],
    ]]
    let local = try Subscription.parse(JSONSerialization.data(withJSONObject: document), origin: here)
    let merged = try #require(Subscription.merge([local]))
    func context(origin: URL, source: String, name: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: origin, sourceKey: source, sourceName: name, videoID: "show", videoName: "Show",
                               episodeID: "75", episodeName: "第75集", episodeFlag: "line")
    }
    #expect(merged.site(forHistory: context(origin: here, source: "hongguo", name: "红果短剧"))?.sourceKey == "hongguo")
    #expect(merged.site(forHistory: context(origin: there, source: "hongguo", name: "红果短剧"))?.origin(or: merged.origin) == here)
    #expect(merged.site(forHistory: context(origin: there, source: "missing", name: "红果短剧")) == nil)
    // Another subscription's source that happens to use the key isn't it.
    #expect(merged.site(forHistory: context(origin: there, source: "hongguo", name: "Something Else")) == nil)
    #expect(merged.sourcesByKeyAndName[Subscription.historySource(key: "hongguo", name: "红果短剧")] == 1)

    // Two subscriptions still offer the same key under different names: the saved name picks one.
    let first = URL(string: "https://one.example/a.json")!
    let second = URL(string: "https://two.example/b.json")!
    let a = try Subscription.parse(JSONSerialization.data(withJSONObject: ["sites": [
        ["key": "vod", "name": "Alpha", "type": 1, "api": "https://alpha.example/api"],
    ]]), origin: first)
    let b = try Subscription.parse(JSONSerialization.data(withJSONObject: ["sites": [
        ["key": "vod", "name": "Beta", "type": 1, "api": "https://beta.example/api"],
    ]]), origin: second)
    let both = try #require(Subscription.merge([a, b]))
    #expect(both.sites.map(\.sourceKey) == ["vod", "vod"])
    #expect(both.site(forHistory: context(origin: there, source: "vod", name: "Beta"))?.name == "Beta")
    #expect(both.site(forHistory: context(origin: there, source: "vod", name: "Gone")) == nil)
}

@Test @MainActor func markingAnEpisodeWatchedFinishesItWhereTheTitleIs() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.record(historyContext(episode: "3"), position: 600, duration: 1800)
    // The episode being watched keeps its length; it is finished, not the whole title (#3833).
    history.markWatched(historyContext(episode: "3"))
    let entry = try #require(history.entries.first)
    #expect(entry.context.episodeID == "3" && entry.position == 1800 && entry.duration == 1800)
    #expect(entry.completed && !entry.isWatched)
    // Another episode, never played: it becomes the one the title is at, finished.
    history.markWatched(historyContext(episode: "5"))
    #expect(history.entries.count == 1)
    #expect(history.entries.first?.context.episodeID == "5")
    #expect(history.entries.first?.completed == true)
    let episodes = (1...6).map { Episode(id: "\($0)", name: "Episode \($0)", address: "a\($0)", flag: "line") }
    #expect(history.entries.first?.continuation(in: episodes)?.id == "6")
    #expect(await history.flushPersistence())
}

@Test @MainActor func finishedEpisodesAreKeptAndSkippedOnesAreNotMarked() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    // Episode 1 played to its end, then a jump straight to episode 4 (#7547).
    history.record(historyContext(episode: "1"), position: 1800, duration: 1800)
    history.record(historyContext(episode: "4"), position: 300, duration: 1800)
    let entry = try #require(history.entries.first)
    #expect(entry.watchedEpisodes == [PlaybackHistoryEntry.episodeKey(flag: "line", name: "Episode 1")])
    let episodes = (1...5).map { Episode(id: "\($0)", name: "Episode \($0)", address: "a\($0)", flag: "line") }
    let marks = EpisodeWatchMarks(entry: entry, in: episodes)
    #expect(marks.state("1") == .watched)
    #expect(marks.state("2") == .unwatched && marks.state("3") == .unwatched)
    #expect(marks.state("4") == .partial(300.0 / 1800))
    // Marking episode 2 watched adds it without touching the rest, and the set survives a restart.
    history.markWatched(historyContext(episode: "2"))
    #expect(history.entries.first?.watchedEpisodes?.count == 2)
    #expect(await history.flushPersistence())
    #expect(PlaybackHistory(file: file).entries.first?.watchedEpisodes?.count == 2)
}

@Test @MainActor func aTitleMarkedWatchedSaysSoUntilPlayedAgainAndSurvivesARestart() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.record(historyContext(), position: 120, duration: 1800)
    history.markWatched(historyContext(), title: true)
    #expect(history.entries.first?.isWatched == true)
    #expect(await history.flushPersistence())
    #expect(PlaybackHistory(file: file).entries.first?.isWatched == true)
    // Playing it again brings it back to Continue Watching.
    history.record(historyContext(), position: 30, duration: 1800)
    #expect(history.entries.first?.isWatched == false)
    // An entry that was never marked writes no flag, as before. (Its finished episode is still kept, under
    // `watchedEpisodes`, #7553.)
    let plain = try JSONEncoder().encode(history.entries[0])
    #expect(!String(decoding: plain, as: UTF8.self).contains("\"watched\":"))
    #expect(await history.flushPersistence())
}

@Test @MainActor func markingUnwatchedForgetsTheTitleUnderEveryAddress() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    let moved = historyContext().moved(to: URL(string: "https://mirror.example/sub.json")!)
    history.record(historyContext(), position: 120, duration: 1800)
    history.record(moved, position: 300, duration: 1800)
    history.record(historyContext(video: "film"), position: 60, duration: 5400)
    #expect(history.entries.count == 3)
    var changes = 0
    history.onChange = { changes += 1 }
    history.markUnwatched(moved.id)
    #expect(history.entries.map(\.context.videoID) == ["film"])
    #expect(changes == 1)
    history.markUnwatched("missing")
    #expect(changes == 1)
    #expect(await history.flushPersistence())
    #expect(PlaybackHistory(file: file).entries.count == 1)
}

@Test @MainActor func removingCachedHistoryKeepsOnlineCopyOfTheSameTitle() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    let online = historyContext()
    let offline = online.moved(to: URL(string: "tvbox-offline://source")!)
    history.record(online, position: 100, duration: 1800, now: Date(timeIntervalSince1970: 10))
    history.record(offline, position: 200, duration: 1800, now: Date(timeIntervalSince1970: 20))
    #expect(history.entries.count == 2)
    history.removeExact([offline.id])
    #expect(history.entries.map(\.id) == [online.id])
    #expect(await history.flushPersistence())
}

@Test func detailsOpenedAsAnotherIDKeepTheOpenedIDForHistoryAndTheEpisodesOwnIDs() {
    // A folder-like plugin answers a share's details with the movie's own ID (#6032).
    let episodes = [Episode(id: "share/1", name: "Episode 1", address: "a", flag: "line", videoID: "share-id")]
    let detail = Video(id: "movie-id", name: "Movie", year: "2026", episodes: episodes)
    let opened = detail.opened(as: "share-id")
    #expect(opened.id == "share-id")
    #expect(opened.name == "Movie" && opened.year == "2026")
    #expect(opened.episodes == episodes)
    #expect(detail.opened(as: "movie-id").id == "movie-id")
    #expect(detail.opened(as: "").id == "movie-id")
    let site = Site(key: "s", name: "S", type: 3, api: "csp_X", raw: [:])
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, site: site, video: opened, episode: episodes[0])
    #expect(context.videoID == "share-id")
    #expect(context.episode(in: opened.episodes)?.id == "share/1")
}

/// #7932: Watch Now's Up Next hero and the Continue Watching shelf list the same titles. An episode played to its
/// end is finished (`completed`) but not marked watched as a whole (`isWatched`), so it stays in Continue Watching
/// and now leads Up Next too, instead of being dropped for an earlier, unfinished episode.
@Test func watchNowUpNextMatchesContinueWatching() {
    func entry(_ episode: String, position: Double, duration: Double, updatedAt: TimeInterval, watched: Bool? = nil) -> PlaybackHistoryEntry {
        var entry = PlaybackHistoryEntry(context: historyContext(episode: episode), position: position, duration: duration,
                                         updatedAt: Date(timeIntervalSince1970: updatedAt))
        entry.watched = watched
        return entry
    }
    // Episode 3 played to its end, newer than episode 1, which was left partway.
    let e1 = entry("3", position: 1800, duration: 1800, updatedAt: 20)
    let e0 = entry("1", position: 500, duration: 1800, updatedAt: 10)
    #expect(e1.completed && !e1.isWatched)
    #expect(!e0.completed && !e0.isWatched)
    // The old hero filter left e1 out because it is completed, and showed e0 first.
    #expect([e1, e0].filter { !$0.completed }.map(\.id) == [e0.id])
    // Up Next and Continue Watching now start with the same entry.
    #expect(WatchNowQueue.continueWatching([e1, e0]).map(\.id) == [e1.id, e0.id])
    #expect(WatchNowQueue.upNext([e1, e0]).map(\.id) == WatchNowQueue.continueWatching([e1, e0]).map(\.id))
    #expect(WatchNowQueue.upNext([e1, e0]).first?.id == e1.id)
    // A title marked watched as a whole is in neither list.
    let e2 = entry("2", position: 1800, duration: 1800, updatedAt: 30, watched: true)
    #expect(e2.completed && e2.isWatched)
    #expect(WatchNowQueue.upNext([e2, e1, e0]).map(\.id) == [e1.id, e0.id])
    #expect(WatchNowQueue.continueWatching([e2, e1, e0]).map(\.id) == [e1.id, e0.id])
}

@Test func watchNowUpNextKeepsTheNewestFiveEntries() {
    var marked = PlaybackHistoryEntry(context: historyContext(episode: "0"), position: 1800, duration: 1800,
                                      updatedAt: Date(timeIntervalSince1970: 100))
    marked.watched = true
    let entries = (1...7).map { index in
        PlaybackHistoryEntry(context: historyContext(episode: "\(index)"), position: 500, duration: 1800,
                             updatedAt: Date(timeIntervalSince1970: Double(100 - index)))
    }
    let all = [marked] + entries
    #expect(WatchNowQueue.continueWatching(all).count == 7)
    #expect(WatchNowQueue.upNext(all).map(\.context.episodeID) == ["1", "2", "3", "4", "5"])
    #expect(WatchNowQueue.upNext(all, limit: 2).map(\.context.episodeID) == ["1", "2"])
}

/// Medium is the grid Playback History always had; Large and Small each change how many posters fit on an iPhone (#6227).
@Test func historyPosterSizesFitDifferentCounts() {
    /// Posters to a row, as an adaptive grid fits them: the page's width less its gutters, with the grid's gap.
    func perRow(_ size: HistoryPosterSize, page: Double, gutter: Double, gap: Double, standard: Double) -> Int {
        Int((page - gutter * 2 + gap) / (size.minimumWidth(standard: standard) + gap))
    }
    #expect(HistoryPosterSize.medium.minimumWidth(standard: 104) == 104)
    #expect(HistoryPosterSize.medium.minimumWidth(standard: 174) == 174)
    for phone in [375.0, 393, 402, 440] {
        #expect(HistoryPosterSize.allCases.map { perRow($0, page: phone, gutter: 16, gap: 10, standard: 104) } == [2, 3, 4])
    }
    let mac = HistoryPosterSize.allCases.map { perRow($0, page: 1240, gutter: 24, gap: 18, standard: 174) }
    #expect(mac == [4, 6, 8])
    #expect(HistoryPosterSize(rawValue: "huge") == nil)
}

@Test @MainActor func aFailedHistorySaveIsLoggedOnceWithoutPathOrTitle() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "history-log-" + UUID().uuidString)
    let logs = FileManager.default.temporaryDirectory.appending(path: "history-logs-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory); try? FileManager.default.removeItem(at: logs) }
    let log = Diagnostics(directory: logs)
    // A file where the history's folder should be: nothing can be saved in it.
    try Data("x".utf8).write(to: directory)
    let history = PlaybackHistory(file: directory.appending(path: "history.json"), log: log)
    let source = "log-" + UUID().uuidString
    history.record(historyContext(source: source), position: 10, duration: 100)
    #expect(await history.flushPersistence() == false)
    history.record(historyContext(source: source), position: 20, duration: 100)
    #expect(await history.flushPersistence() == false)
    try FileManager.default.removeItem(at: directory)
    #expect(await history.flushPersistence())
    let lines = await log.snapshot().entries.filter { $0.category == "history" }
    #expect(lines.filter { $0.level == .error }.count == 1)
    #expect(lines.contains { $0.message.hasPrefix("save failed to=file entries=1: ") })
    #expect(lines.contains { $0.message == "saved again entries=1" })
    #expect(!lines.contains { $0.message.contains(directory.lastPathComponent) || $0.message.contains("Series") || $0.message.contains(source) })
}

/// The total shown beside the source (#4391): only where the line plainly runs from 1 to its last episode.
@Test func episodeTotalNeedsALineNumberedFromOne() throws {
    func line(_ names: [String], flag: String = "a") -> [Episode] {
        names.enumerated().map { Episode(id: "\(flag)\($0.offset)", name: $0.element, address: "x", flag: flag) }
    }
    let series = (1...36).map { "第\($0)集" }
    #expect(PlaybackHistoryContext.episodeTotal(of: line(series), on: "a") == 36)
    #expect(PlaybackHistoryContext.episodeTotal(of: line(series.reversed()) + line(["第1集"], flag: "b"), on: "a") == 36)
    #expect(PlaybackHistoryContext.episodeTotal(of: line(series), on: "b") == nil)
    #expect(PlaybackHistoryContext.episodeTotal(of: line(["1080P", "4K"]), on: "a") == nil)
    #expect(PlaybackHistoryContext.episodeTotal(of: line((13...24).map { "第\($0)集" }), on: "a") == nil)
    #expect(PlaybackHistoryContext.episodeTotal(of: line(["预告"] + series), on: "a") == nil)
    // The ends and the count agree, but an extra stands in for an episode, or one is repeated and another missing.
    #expect(PlaybackHistoryContext.episodeTotal(of: line(["第1集", "花絮", "第3集"]), on: "a") == nil)
    #expect(PlaybackHistoryContext.episodeTotal(of: line(["第1集", "第2集", "第2集", "第4集"]), on: "a") == nil)

    var context = historyContext()
    context.episodeTotal = 36
    #expect(try JSONDecoder().decode(PlaybackHistoryContext.self, from: JSONEncoder().encode(context)).episodeTotal == 36)
    #expect(context.moved(to: URL(string: "https://example.com/new.json")!).episodeTotal == 36)
    #expect(context.id == historyContext().id)
}

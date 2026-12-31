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
    // A server's version that now has its size after its name (#10533), by its id only.
    let sized = Episode(id: context.episodeID, name: "Episode 1 [2.1 GB]", address: "fresh-1", flag: "line")
    #expect(context.episode(in: [next, sized]) == sized)
    #expect(context.episode(in: [Episode(id: "9", name: "Episode 1 [2.1 GB]", address: "fresh-1", flag: "line")]) == nil)
    #expect(context.episode(in: [Episode(id: "1", name: "Episode 1", address: "different-line", flag: "other")]) == nil)
    #expect(context.episode(in: [original, Episode(id: "10", name: "Episode 1", address: "ambiguous", flag: "line")]) == nil)
    // The details page opens on the line watched last even when it isn't the first line (#362).
    let otherLine = Episode(id: "20", name: "Episode 1", address: "first-line", flag: "other")
    #expect(context.episode(in: [otherLine, next, original])?.flag == "line")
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
    // #10620: stopped in the credits of a 24:30 episode (22:48, the reporter's own record) is
    // finished, though `completed` is not; stopped well before them, or near the end of a short
    // video, is not.
    func long(_ position: Double, of duration: Double) -> PlaybackHistoryEntry {
        PlaybackHistoryEntry(context: historyContext(episode: "2"), position: position, duration: duration,
                             updatedAt: Date(timeIntervalSince1970: 0))
    }
    #expect(!long(1368, of: 1470).completed && long(1368, of: 1470).finished())
    #expect(long(1368, of: 1470).continuation(in: episodes) == next)
    #expect(!long(1200, of: 1470).finished())
    #expect(!long(200, of: 327).finished())
    // A marked outro is taken at its word; a marked scene after the credits still has to be watched.
    let outro = EpisodeSkipSettings(outroLength: 180)
    #expect(long(1300, of: 1470).finished(outro: outro))
    #expect(!long(1300, of: 1470).finished(outro: EpisodeSkipSettings(outroLength: 180, outroTail: 60)))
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

/// A Bilibili video whose uploader renamed it still resumes (#11073); one of several parts isn't guessed at.
@Test func aRenamedBilibiliVideoResumes() {
    let context = PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: Bilibili.siteKey,
        sourceName: "B", videoID: "BV1", videoName: "Old title", episodeID: "0", episodeName: "Old title", episodeFlag: "B站")
    let renamed = Episode(id: "0", name: "New title", address: "a", flag: "B站")
    let other = Episode(id: "1", name: "Part 2", address: "b", flag: "B站")
    #expect(context.resumeEpisode(inFreshDetail: [renamed]) == renamed)
    #expect(context.resumeEpisode(inFreshDetail: [renamed, other]) == nil)
}

@Test func historyKeepsTheLinesEpisodeTotalAndOldHistoryHasNone() throws {
    let line = (1...3).map { Episode(id: "\($0)", name: "Episode \($0)", address: "a\($0)", flag: "line") }
    let other = [Episode(id: "9", name: "Episode 1", address: "b1", flag: "other")]
    #expect(PlaybackHistoryContext.episodeTotal(in: line + other, flag: "line") == 3)
    #expect(PlaybackHistoryContext.episodeTotal(in: other, flag: "other") == nil)
    #expect(PlaybackHistoryContext.episodeTotal(in: [], flag: "line") == nil)
    var context = historyContext()
    context.episodeTotal = 40
    let restored = try JSONDecoder().decode(PlaybackHistoryContext.self, from: JSONEncoder().encode(context))
    #expect(restored.episodeTotal == 40)
    // History saved before the total was kept still reads, with no total to show.
    let old = #"{"origin":"https://example.com/sub.json","sourceKey":"source","sourceName":"Movies","videoID":"series","videoName":"Series","episodeID":"1","episodeName":"Episode 1","episodeFlag":"line"}"#
    #expect(try JSONDecoder().decode(PlaybackHistoryContext.self, from: Data(old.utf8)).episodeTotal == nil)
}

/// Remove from Continue Watching (#10676) keeps the place, comes back with the next play, and in iCloud beats only the
/// play it was about: a later one on another device wins and keeps its own place.
@Test @MainActor func leavingContinueWatchingKeepsThePlaceUntilPlayedAgain() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = "leave-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
    let history = PlaybackHistory(file: root.appending(path: "history.json"), defaults: defaults)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    history.record(historyContext(), position: 600, duration: 3000, now: start)
    let played = try #require(history.entries.first)
    history.leaveContinueWatching([played.id])
    let left = try #require(history.entries.first)
    #expect(WatchNowQueue.continueWatching(history.entries).isEmpty)
    #expect(left.position == 600 && left.updatedAt == played.updatedAt)
    #expect(try JSONDecoder().decode(PlaybackHistoryEntry.self, from: JSONEncoder().encode(left)) == left)

    func ledger(_ entry: PlaybackHistoryEntry) -> CloudSyncLedger<PlaybackHistoryEntry> {
        var ledger = CloudSyncLedger<PlaybackHistoryEntry>()
        ledger.note([entry.id: entry], now: start, modifiedAt: { $0.changedAt })
        return ledger
    }
    var other = ledger(played)
    other.merge(ledger(left))
    #expect(other.records[played.id]?.value == left)
    let later = PlaybackHistoryEntry(context: played.context, position: 900, duration: 3000, updatedAt: start.addingTimeInterval(60))
    other.merge(ledger(later))
    #expect(other.records[played.id]?.value == later)

    history.record(historyContext(), position: 700, duration: 3000, now: start.addingTimeInterval(120))
    #expect(WatchNowQueue.continueWatching(history.entries).map(\.position) == [700])
}

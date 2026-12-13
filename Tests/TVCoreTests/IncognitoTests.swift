import Foundation
import Observation
import Testing
@testable import TVCore

// Incognito mode (#3021): one switch, saved; every history writer asks it before writing.

private func freshIncognito(on: Bool = false) throws -> Incognito {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    incognito.isOn = on
    return incognito
}

private func context(_ episode: String = "1") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/sub.json")!, sourceKey: "source", sourceName: "Movies",
        videoID: "series", videoName: "Series", episodeID: episode, episodeName: "Episode " + episode, episodeFlag: "line")
}

@Test func incognitoIsOffUntilTurnedOnAndStaysOnAcrossLaunches() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    #expect(!incognito.isOn && incognito.remembers)
    incognito.toggle()
    #expect(incognito.isOn && !incognito.remembers)
    #expect(defaults.bool(forKey: Incognito.defaultsKey))
    // A relaunch reads the saved switch.
    #expect(!Incognito(defaults: defaults).remembers)
    incognito.isOn = false
    #expect(Incognito(defaults: defaults).remembers)
}

@Test func incognitoSwitchIsKeptPerProfile() throws {
    // Each profile's defaults hold its own switch (#6542): opening another profile reads its setting, and
    // changing it there leaves the first profile's as it was.
    let main = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let other = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: main)
    incognito.isOn = true
    incognito.use(other)
    #expect(!incognito.isOn && incognito.remembers)
    incognito.isOn = true
    incognito.use(main)
    #expect(incognito.isOn)
    incognito.isOn = false
    #expect(!main.bool(forKey: Incognito.defaultsKey) && other.bool(forKey: Incognito.defaultsKey))
    incognito.use(other)
    #expect(incognito.isOn && !incognito.remembers)
}

@Test func incognitoSwitchIsObservable() throws {
    let incognito = try freshIncognito()
    // onChange runs synchronously, on this thread, as the switch changes.
    final class Flag: @unchecked Sendable { var raised = false }
    let changed = Flag()
    withObservationTracking { _ = incognito.isOn } onChange: { changed.raised = true }
    incognito.isOn = true
    #expect(changed.raised)
}

@Test @MainActor func incognitoPlaybackLeavesHistoryResumeAndSyncAsTheyWere() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = PlaybackHistory(file: directory.appending(path: "history.json"))
    let incognito = try freshIncognito()
    history.incognito = incognito
    var syncs = 0
    history.onChange = { syncs += 1 }
    history.record(context(), position: 120, duration: 1800)
    #expect(history.entries.count == 1 && syncs == 1)

    incognito.isOn = true
    // Neither a new episode nor a new place in the old one, and nothing for iCloud.
    history.record(context("2"), position: 300, duration: 1800)
    history.record(context(), position: 900, duration: 1800)
    #expect(history.entries.count == 1)
    #expect(history.entries.first?.context.episodeID == "1" && history.entries.first?.position == 120)
    #expect(syncs == 1)

    // Turning it off back-fills nothing; the next play is remembered as usual.
    incognito.isOn = false
    #expect(history.entries.count == 1 && history.entries.first?.position == 120)
    history.record(context(), position: 950, duration: 1800)
    #expect(history.entries.first?.position == 950 && syncs == 2)
    #expect(await history.flushPersistence())
}

@Test @MainActor func incognitoMusicKeepsRecentlyPlayedAndContinuePlaying() throws {
    let library = MusicLibrary(file: nil)
    let incognito = try freshIncognito()
    library.incognito = incognito
    let a = MusicTrack(platform: .qq, songID: "a", title: "A", artists: ["X"], duration: 200)
    let b = MusicTrack(platform: .qq, songID: "b", title: "B", artists: ["X"], duration: 200)
    library.recordPlay(a)
    let point = MusicResumePoint(queue: MusicQueue(tracks: [a]), position: 10)
    library.saveResumePoint(point)

    incognito.isOn = true
    library.recordPlay(b)
    library.saveResumePoint(MusicResumePoint(queue: MusicQueue(tracks: [b]), position: 50))
    #expect(library.history.count == 1 && library.resumePoint == point)

    incognito.isOn = false
    library.recordPlay(b)
    #expect(library.history.count == 2)
}

@Test @MainActor func incognitoLeavesADownloadsResumePosition() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "1", name: "第 1 集", address: "https://example.com/1.mp4", flag: "line")
    let item = DownloadItem(id: "e1", title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mp4")
    try FileManager.default.createDirectory(at: root.appending(path: "e1"), withIntermediateDirectories: true)
    try Data("mp4".utf8).write(to: root.appending(path: "e1").appending(path: "media.mp4"))
    try JSONEncoder().encode([item]).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root, defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    let incognito = try freshIncognito(on: true)
    library.incognito = incognito
    library.recordPlayback(id: "e1", profile: "main", position: 60, duration: 600)
    #expect(library.item(id: "e1")?.watchProgress == nil)
    incognito.isOn = false
    library.recordPlayback(id: "e1", profile: "main", position: 60, duration: 600)
    #expect(library.item(id: "e1")?.watchProgress?["main"]?.position == 60)
}

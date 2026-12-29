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

@Test func incognitoNeitherCreatesNorClearsTitlePictures() throws {
    let defaults = try #require(UserDefaults(suiteName: "picture-\(UUID())"))
    let mode = try freshIncognito()
    func pick(_ fill: VideoFill, _ scope: String) {
        TitlePicture.remember(fill: fill, aspect: .original, for: scope, globalFill: .fit, globalAspect: .original,
                              defaults: defaults, incognito: mode)
    }
    pick(.fill, "saved")
    mode.isOn = true
    pick(.fit, "saved")
    pick(.fill, "private")
    #expect(TitlePicture.picture(for: "saved", defaults: defaults)?.fill == .fill)
    #expect(TitlePicture.picture(for: "private", defaults: defaults) == nil)
}

@Test func incognitoNeitherCreatesNorClearsPerTitleChoices() throws {
    let defaults = try #require(UserDefaults(suiteName: "choices-\(UUID())"))
    let mode = try freshIncognito()
    let chinese = TrackLabel.Option(displayName: "简体中文", language: "zh", title: "简体中文")
    let english = TrackLabel.Option(displayName: "English", language: "en", title: "English")
    TitleSpeed.remember(2, for: "saved", defaults: defaults, settings: defaults, incognito: mode)
    TitleChoice.remember(season: 2, for: "saved", defaults: defaults, incognito: mode)
    TitleChoice.remember(source: "saved-source", for: "saved", defaults: defaults, incognito: mode)
    SubtitleChoice.remember(chinese, for: "saved", source: "site", in: defaults, incognito: mode)
    AudioChoice.remember(english, for: "saved", source: "site", in: defaults, incognito: mode)

    mode.isOn = true
    // Neither a new title's choices nor a change (or clearing) of the saved title's is written.
    TitleSpeed.remember(1, for: "saved", defaults: defaults, settings: defaults, incognito: mode)
    TitleSpeed.remember(2, for: "private", defaults: defaults, settings: defaults, incognito: mode)
    TitleChoice.remember(season: 3, for: "saved", defaults: defaults, incognito: mode)
    TitleChoice.remember(source: "private-source", for: "private", defaults: defaults, incognito: mode)
    SubtitleChoice.remember(english, for: "saved", source: "site", in: defaults, incognito: mode)
    SubtitleChoice.rememberLanguage(of: english, source: "site", in: defaults, incognito: mode)
    AudioChoice.remember(chinese, for: "saved", source: "site", in: defaults, incognito: mode)
    AudioChoice.remember(UngroupedAudio.Choice(id: 3, name: "Italiano", language: "it"),
                         for: "private", in: defaults, incognito: mode)

    #expect(TitleSpeed.speed(for: "saved", defaults: defaults) == 2)
    #expect(TitleSpeed.speed(for: "private", defaults: defaults) == nil)
    #expect(TitleChoice.season(for: "saved", defaults: defaults) == 2)
    #expect(TitleChoice.source(for: "saved", defaults: defaults) == "saved-source")
    #expect(TitleChoice.source(for: "private", defaults: defaults) == nil)
    #expect(SubtitleChoice.language(for: "saved", source: "site", in: defaults)?.language == "zh")
    #expect(AudioChoice.preference(for: "saved", source: "site", in: defaults)?.language == "en")
    #expect(AudioChoice.preference(for: "private", in: defaults)?.language == "en")
}

@Test func incognitoCanCoverOneKindAtATime() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    incognito.set(.manga, covered: true)
    #expect(incognito.isOn && incognito.covers(.manga))
    #expect(!incognito.remembers(.manga) && incognito.remembers(.novels) && incognito.remembers)
    // The choice is saved, and the plain switch older builds read stays on.
    #expect(Incognito(defaults: defaults).scopes == [.manga])
    #expect(defaults.bool(forKey: Incognito.defaultsKey))
    incognito.set(.manga, covered: false)
    #expect(!incognito.isOn && incognito.remembers(.manga))
    // The plain switch still covers everything.
    incognito.isOn = true
    #expect(incognito.scopes == Set(Incognito.Scope.allCases) && !incognito.remembers)
}

@Test func incognitoReadsAnOlderBuildsPlainSwitchAsEverything() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    defaults.set(true, forKey: Incognito.defaultsKey)
    let incognito = Incognito(defaults: defaults)
    #expect(incognito.scopes == Set(Incognito.Scope.allCases))
}

/// An audiobook is a novel, though it plays in the music player and has a line in Playback History (#4749).
@Test @MainActor func incognitoTakesAudiobooksForNovels() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    let book = NovelBook(sourceKey: "s", url: "https://example.com/b", name: "Book", isAudio: true)
    let queue = NovelListening.queue(book: book, chapters: [NovelChapter(index: 0, title: "1", url: "https://example.com/1")], from: 0)
    let track = try #require(queue.tracks.first), audiobook = try #require(track.source?.context)
    let film = context()
    #expect(Incognito.Scope.of(audiobook) == .novels && Incognito.Scope.of(film) == .video && Incognito.Scope.of(nil) == .video)

    let file = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.incognito = incognito
    let music = MusicLibrary(file: nil)
    music.incognito = incognito
    incognito.set(.novels, covered: true)
    history.record(audiobook, position: 60, duration: 600)
    history.record(film, position: 60, duration: 600)
    music.recordPlay(track)
    music.saveResumePoint(MusicResumePoint(queue: queue, position: 5))
    #expect(history.entries.map(\.context) == [film] && music.history.isEmpty && music.resumePoint == nil)
    #expect(incognito.sessionID == nil)

    incognito.scopes = [.video]
    let session = try #require(incognito.sessionID)
    history.record(audiobook, position: 60, duration: 600)
    #expect(history.entries.contains { $0.context == audiobook })
    incognito.set(.manga, covered: true)
    #expect(incognito.sessionID == session)
}

/// A source, or a whole subscription, covered on its own: only its history stops, and the plain switch is untouched.
@Test @MainActor func incognitoCanCoverOneSourceOrSubscriptionAlone() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    let origin = URL(string: "https://example.com/sub.json")!
    let other = URL(string: "https://example.org/sub.json")!

    incognito.setSource(origin: origin, sourceKey: "source", covered: true)
    #expect(!incognito.isOn)
    #expect(!incognito.remembers(.video, origin: origin, sourceKey: "source"))
    #expect(incognito.remembers(.video, origin: origin, sourceKey: "neighbour"))
    // The same source key under another subscription is a different source.
    #expect(incognito.remembers(.video, origin: other, sourceKey: "source"))
    // Saved: a relaunch still covers it, and only it.
    #expect(!Incognito(defaults: defaults).remembers(.video, origin: origin, sourceKey: "source"))

    // Its playback leaves no history, resume or sync; a neighbour's still does.
    let file = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.incognito = incognito
    var syncs = 0
    history.onChange = { syncs += 1 }
    history.record(context(), position: 120, duration: 1800)
    #expect(history.entries.isEmpty && syncs == 0)
    incognito.setSource(origin: origin, sourceKey: "source", covered: false)
    history.record(context(), position: 120, duration: 1800)
    #expect(history.entries.count == 1 && syncs == 1)

    // A whole subscription covers every source of it, and no other subscription's.
    incognito.setSubscription(origin: origin, covered: true)
    #expect(incognito.coversSubscription(origin: origin))
    #expect(!incognito.remembers(.video, origin: origin, sourceKey: "anything"))
    #expect(incognito.remembers(.video, origin: other, sourceKey: "anything"))
    #expect(!Incognito(defaults: defaults).remembers(.video, origin: origin, sourceKey: "anything"))

    // The covers follow the subscription to its new address.
    let moved = URL(string: "https://example.com/moved.json")!
    incognito.moveOrigin(from: origin, to: moved)
    #expect(!incognito.coversSubscription(origin: origin) && incognito.coversSubscription(origin: moved))
    incognito.setSubscription(origin: moved, covered: false)
    #expect(incognito.remembers(.video, origin: moved, sourceKey: "anything"))
}

/// A covered source leaves nothing in what is kept per title, and a choice for its subscription replaces its own.
@Test @MainActor func aCoveredSourceKeepsNoTitleChoices() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    let origin = URL(string: "https://example.com/sub.json")!
    let covered = EpisodeSkipSettings.scope(origin: origin, source: "source", video: "1")
    let neighbour = EpisodeSkipSettings.scope(origin: origin, source: "neighbour", video: "1")
    incognito.setSource(origin: origin, sourceKey: "source", covered: true)
    #expect(!incognito.remembers(title: covered) && incognito.remembers(title: neighbour))
    #expect(incognito.remembers(title: nil) && incognito.remembers(title: "no scope"))
    TitleSpeed.remember(1.5, for: covered, defaults: defaults, settings: defaults, incognito: incognito)
    TitleSpeed.remember(1.5, for: neighbour, defaults: defaults, settings: defaults, incognito: incognito)
    #expect(TitleSpeed.speed(for: covered, defaults: defaults) == nil)
    #expect(TitleSpeed.speed(for: neighbour, defaults: defaults) == 1.5)
    #expect(!incognito.remembers(playing: context()) && incognito.remembers(playing: nil))

    incognito.uncoverSources(of: URL(string: "https://example.org/sub.json")!)
    #expect(!incognito.remembers(playing: context()))
    incognito.uncoverSources(of: origin)
    #expect(incognito.remembers(playing: context()))
    #expect(Incognito(defaults: defaults).remembers(playing: context()))
}

/// A drive's own page covers it by the drive's key; what plays from it carries the key every drive shares.
@Test @MainActor func aCoveredDriveIsKnownByItsLine() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    func file(on drive: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://drive.example/")!, sourceKey: CloudFiles.sourceKey, sourceName: "", videoID: "1", videoName: "",
                               poster: nil, episodeID: "1", episodeName: "", episodeFlag: drive)
    }
    incognito.setSource(origin: URL(string: "https://example.com/sub.json")!, sourceKey: CloudFilesSource.keyPrefix + "a", covered: true)
    #expect(!incognito.remembers(playing: file(on: "a")) && incognito.remembers(playing: file(on: "b")))
}

/// Music is its own kind (#10870): covering video alone leaves Recently Played, Continue Playing
/// and the music search history to be kept, and covering music alone leaves video history kept.
@Test @MainActor func incognitoCoversMusicApartFromVideo() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    let incognito = Incognito(defaults: defaults)
    let library = MusicLibrary(file: nil)
    library.incognito = incognito
    let song = MusicTrack(platform: .qq, songID: "a", title: "A", artists: ["X"], duration: 200)
    let file = FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let history = PlaybackHistory(file: file)
    history.incognito = incognito

    incognito.scopes = [.video]
    library.recordPlay(song)
    library.saveResumePoint(MusicResumePoint(queue: MusicQueue(tracks: [song]), position: 10))
    history.record(context(), position: 60, duration: 600)
    #expect(library.history.count == 1 && library.resumePoint != nil)
    #expect(history.entries.isEmpty && incognito.remembers(.music) && !incognito.remembers)

    incognito.scopes = [.music]
    let other = MusicTrack(platform: .qq, songID: "b", title: "B", artists: ["X"], duration: 200)
    library.recordPlay(other)
    library.saveResumePoint(MusicResumePoint(queue: MusicQueue(tracks: [other]), position: 50))
    history.record(context(), position: 60, duration: 600)
    #expect(library.history.count == 1 && library.resumePoint?.position == 10)
    #expect(history.entries.count == 1 && !incognito.remembers(.music) && incognito.remembers)
}

/// A cover saved before music had a kind of its own included music with video (#10870), and
/// reads that way once; uncovering music after that stays uncovered across launches.
@Test func incognitoReadsAnOlderVideoCoverAsCoveringMusicOnce() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    defaults.set(["video", "manga"], forKey: "incognitoScopes")
    let incognito = Incognito(defaults: defaults)
    #expect(incognito.scopes == [.video, .music, .manga])
    incognito.set(.music, covered: false)
    #expect(Incognito(defaults: defaults).scopes == [.video, .manga])

    // A cover that never included video never covered music either.
    let other = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    other.set(["manga"], forKey: "incognitoScopes")
    #expect(Incognito(defaults: other).scopes == [.manga])
}

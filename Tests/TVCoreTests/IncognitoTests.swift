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

@Test func incognitoReadsAnOlderBuildsPlainSwitchAsEverything() throws {
    let defaults = try #require(UserDefaults(suiteName: "incognito-\(UUID().uuidString)"))
    defaults.set(true, forKey: Incognito.defaultsKey)
    let incognito = Incognito(defaults: defaults)
    #expect(incognito.scopes == Set(Incognito.Scope.allCases))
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

@Test func incognitoIsolatesStateAcrossProfiles() throws {
    let profileA = try #require(UserDefaults(suiteName: "incognito-a-\(UUID().uuidString)"))
    let profileB = try #require(UserDefaults(suiteName: "incognito-b-\(UUID().uuidString)"))
    let origin = URL(string: "https://example.com/sub.json")!
    let incognito = Incognito(defaults: profileA)

    incognito.isOn = true
    incognito.setSource(origin: origin, sourceKey: "s1", covered: true)
    let sessionA = incognito.sessionID
    #expect(incognito.isOn && sessionA != nil && incognito.coversSource(origin: origin, sourceKey: "s1"))

    incognito.open(defaults: profileB)
    #expect(!incognito.isOn && incognito.sessionID == nil && !incognito.coversSource(origin: origin, sourceKey: "s1"))
    incognito.scopes = [.manga]
    incognito.setSubscription(origin: origin, covered: true)

    incognito.open(defaults: profileA)
    #expect(incognito.isOn && incognito.scopes == Set(Incognito.Scope.allCases))
    #expect(incognito.sessionID != nil && incognito.sessionID != sessionA)
    #expect(incognito.coversSource(origin: origin, sourceKey: "s1") && !incognito.coversSubscription(origin: origin))

    incognito.open(defaults: profileB)
    #expect(incognito.scopes == [.manga] && incognito.coversSubscription(origin: origin))
}

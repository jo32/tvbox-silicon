import AVFoundation
@testable import TVCore
import XCTest
@testable import PlaybackHistoryQA

/// Runs the production PlaybackSession, including its periodic sampler and pause observation, with a local
/// movie and isolated history. The same tests run on Mac, iPhone, iPad and Apple TV; no iCloud account is used.
final class PlaybackHistoryTests: XCTestCase {
    #if !os(tvOS)
    private var pluginPlatform: LivePlatform {
        LivePlatform(plugin: .init(pluginId: "qa", version: "1", name: "QA", summary: "", sha256: "", zipURLs: [],
                                   source: nil, icon: nil, tint: nil, requiresLogin: false, installedAt: Date()))
    }

    @MainActor private func withLiveRooms(on platform: LivePlatform? = nil, _ body: @MainActor (Store, LiveRoom, LiveRoom) throws -> Void) throws {
        let suite = "live-area." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let profile = Profiles.shared.currentDefaults
        let last = profile.data(forKey: LastLiveChannel.key), recents = profile.data(forKey: RecentLiveChannels.key)
        defer {
            store.playing = nil
            profile.set(last, forKey: LastLiveChannel.key)
            profile.set(recents, forKey: RecentLiveChannels.key)
        }
        let platform = try XCTUnwrap(platform ?? LivePlatform(json: ["id": .string("qa"), "scheme": .string("qa-live"),
                                                                    "api": .string("https://example.com")]))
        func room(_ id: String) -> LiveRoom {
            LiveRoom(platform: platform, roomID: id, title: id, host: "", cover: nil, online: 0, area: "Games")
        }
        try body(store, room("1"), room("2"))
    }

    @MainActor func testRoomKeepsItsAreaOnlyWhenOpenedThere() throws {
        try withLiveRooms(on: pluginPlatform) { store, first, next in
            // A plugin can give an ordinary area an empty id.
            let area = LiveArea(id: "", name: "Games")
            store.toggleFavorite(first.channel)
            store.watch(first, in: area, among: [first, next], more: nil)
            XCTAssertEqual(store.lineup(for: first.channel)?.neighbor(of: first.channel, back: false)?.id, next.channel.id)
            store.watch(first.channel, on: .favorites)
            XCTAssertEqual(store.liveBase?.lineup.channels.last?.id, next.channel.id)

            store.playing = nil
            store.watchFavorite(first.channel)
            XCTAssertNil(store.liveBase)
            XCTAssertTrue(PlayerChannelsSheet.offered(for: first.channel, session: PlaybackSession(), in: store))

            RecentLiveChannels.save([LastLiveChannel(source: "", channel: next.channel)], to: Profiles.shared.currentDefaults)
            store.watch(first, in: area, among: [first, next], more: nil)
            store.watch(next.channel, on: .recents)
            XCTAssertNotNil(store.liveBase)
            store.playing = nil
            store.watchRecent(next.channel)
            XCTAssertNil(store.liveBase)
            XCTAssertEqual(store.openLineup(for: next.channel)?.channels.count, 1)
        }
    }

    @MainActor func testHomeRoomKeepsItsPlatformForPlayLastChannelOnly() throws {
        try withLiveRooms { store, first, next in
            let profile = Profiles.shared.currentDefaults
            let previous = LastLiveChannel(source: "", channel: first.channel)
            RecentLiveChannels.save([previous], to: profile)
            LastLiveChannel(source: first.platform.source.id, channel: first.channel).save(to: profile)
            store.watch(next, in: .recommended, among: [first, next], more: nil)
            XCTAssertNil(store.liveBase)
            XCTAssertEqual(store.liveShelf, .recents)
            XCTAssertEqual(store.openLineup(for: next.channel)?.channels.map(\.id), [next.channel.id, first.channel.id])
            XCTAssertEqual(RecentLiveChannels.load(from: profile), [previous])
            XCTAssertEqual(LastLiveChannel.load(from: profile), LastLiveChannel(source: next.platform.source.id, channel: next.channel))
            store.watch(first.channel, on: .recents)
            XCTAssertEqual(LastLiveChannel.load(from: profile)?.channel.id, next.channel.id)
        }
    }

    @MainActor func testPlayLastChannelFindsABannerRoomByAddressOnly() throws {
        try withLiveRooms(on: pluginPlatform) { store, first, next in
            store.watchHomeRoom(first)
            store.playing = nil
            let last = try XCTUnwrap(LastLiveChannel.load(from: Profiles.shared.currentDefaults))
            let source = first.platform.source
            let other = Channel(name: first.title, group: first.area, url: next.url)
            store.resumeLastChannel(last, from: ([other], nil), of: source)
            XCTAssertEqual(store.playing?.url, first.url)

            store.playing = nil
            let renamed = Channel(name: "New title", url: first.url)
            store.resumeLastChannel(last, from: ([other, renamed], nil), of: source)
            XCTAssertEqual(store.playing?.id, renamed.id)
        }
    }

    /// The system voice hands over each sentence as soon as it is made, not after the 15 seconds kept for a voice that
    /// never answers (#8110).
    func testSystemVoiceHandsOverEachSentenceAtOnce() async throws {
        try XCTSkipIf(AVSpeechSynthesisVoice(language: "zh-CN") == nil, "No Chinese voice here")
        for text in ["他抬起头，望向远处的群山。", "“你来了。”"] {
            let start = ContinuousClock.now
            let samples = try await SystemSpeech.audio(text)
            XCTAssertGreaterThan(samples.count, 4_000)
            XCTAssertLessThan(ContinuousClock.now - start, .seconds(8))
        }
    }
    #endif

    @MainActor private func context(_ episode: String) -> PlaybackHistoryContext {
        PlaybackHistoryContext(origin: URL(string: "https://example.com/qa.json")!, sourceKey: "qa", sourceName: "QA",
                               videoID: "series", videoName: "Series", episodeID: episode,
                               episodeName: "Episode " + episode, episodeFlag: "line")
    }

    @MainActor private func waitUntil(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the player", file: file, line: line)
                throw NSError(domain: "PlaybackHistoryTests", code: 1)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor private func start(_ session: PlaybackSession, episode: String = "17", at position: Double = 20,
                                  skipScope: String? = nil) async throws {
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "clip", withExtension: "mp4"))
        session.player.isMuted = true
        session.start(Channel(name: "History QA", url: clip, skipScope: skipScope, historyContext: context(episode), resumePosition: position))
        try await waitUntil { session.player.timeControlStatus == .playing && session.player.currentTime().seconds >= position }
        XCTAssertNil(session.error)
    }

    @MainActor private func fixture() -> (PlaybackSession, PlaybackHistory, URL) {
        // These defaults belong to the isolated test host, never the installed app.
        UserDefaults.standard.set(false, forKey: DanmakuService.automaticKey)
        UserDefaults.standard.set(false, forKey: "danmakuEnabled")
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        let history = PlaybackHistory(file: file)
        let session = PlaybackSession()
        session.history = history
        return (session, history, file)
    }

    @MainActor func testRemovingCacheUsesTheCurrentlyOpenProfilesHistory() throws {
        let mainFile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        let guestFile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer {
            try? FileManager.default.removeItem(at: mainFile)
            try? FileManager.default.removeItem(at: guestFile)
        }
        let mainHistory = PlaybackHistory(file: mainFile)
        let guestHistory = PlaybackHistory(file: guestFile)
        let site = Site(key: "qa", name: "QA", type: 3, api: "csp_Test", raw: [:])
        let episode = Episode(id: "17", name: "Episode 17", address: "https://example.com/17.mp4", flag: "line")
        let item = DownloadItem(id: "cached-17", title: "Series", episode: episode.name, poster: nil, posterHeaders: [:],
                                source: DownloadSource(site: site, videoID: "series", episode: episode), created: Date(),
                                status: .completed, media: "media.mp4")
        let offline = item.offlineHistoryContext
        let online = context("17")
        mainHistory.record(offline, position: 100, duration: 1800)
        guestHistory.record(offline, position: 200, duration: 1800)
        guestHistory.record(online, position: 300, duration: 1800)
        var currentHistory: PlaybackHistory? = mainHistory
        let removeFromCurrentProfile = Store.downloadRemovalHandler { currentHistory }

        currentHistory = guestHistory
        removeFromCurrentProfile([item])

        XCTAssertEqual(mainHistory.entries.map(\.id), [offline.id])
        XCTAssertEqual(guestHistory.entries.map(\.id), [online.id])
        currentHistory = nil
        removeFromCurrentProfile([item])
        XCTAssertEqual(mainHistory.entries.map(\.id), [offline.id])
    }

    /// Preserve absent defaults as well as explicit values: these tests must not opt later tests into lookups.
    @MainActor private func withOnlineSkipLookups(_ body: @MainActor () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let keys = [TMDBMatch.key, PlaybackSkipLookup.enabledKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        for key in keys { defaults.set(true, forKey: key) }
        try await body()
    }

    private func onlineSkipAnswer(matched: Bool) throws -> TMDBMatch.Answer {
        // IMDb prevents a details refresh; a missing TV season stops before any marker provider is called.
        let json = matched ? #"""
        {"status":"matched","match":{"mediaType":"tv","id":4416,"numbering":"season","confidence":1,"unmatched":""},
         "numbering":"season","unmatched":"","candidates":[],
         "details":{"mediaType":"tv","id":4416,"imdbID":"tt1234567","name":"Series","originalName":"Series",
         "tagline":"","overview":"","genres":[],"voteCount":0,"countries":[],"cast":[],"crew":[],"networks":[],
         "seasons":[],"link":"https://www.themoviedb.org/tv/4416"}}
        """# : #"{"status":"notFound","numbering":"season","unmatched":"","candidates":[]}"#
        return try JSONDecoder().decode(TMDBMatch.Answer.self, from: Data(json.utf8))
    }

    #if os(iOS)
    @MainActor func testEnginePictureAndIntroUseThePlayingFile() async throws {
        let (session, _, file) = fixture()
        let engine = PlayerEngine.current
        defer { session.stop(); PlayerEngine.current = engine; try? FileManager.default.removeItem(at: file) }
        PlayerEngine.current = .mpv
        let clip = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "subtitles", withExtension: "mkv"))
        let suite = UUID().uuidString
        session.skipDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { session.skipDefaults.removePersistentDomain(forName: suite) }
        session.player.isMuted = true
        session.start(Channel(name: "Engine QA", url: clip, skipScope: "engine"))
        try await waitUntil { session.mpv?.started == true }
        XCTAssertNil(session.player.currentItem)
        XCTAssertEqual(session.pictureLandscape, true)
        session.applySkipSettings(EpisodeSkipSettings(enabled: true, introEnd: 12))
        try await waitUntil { session.skipNotice != nil }
        // The notice shows as the seek starts; the engine reports its new position a moment later.
        try await waitUntil { session.currentSeconds >= 12 }
    }
    #endif

    @MainActor func testPausedEpisodeCannotReplaceRemoteHistoryOnTimerOrStop() async throws {
        let (session, history, file) = fixture()
        defer { session.stop(); try? FileManager.default.removeItem(at: file) }
        try await start(session)
        session.player.pause()
        // Pausing must save the tail immediately, before a later remote update arrives.
        try await waitUntil { history.entries.first?.context.episodeID == "17" }
        let remote = PlaybackHistoryEntry(context: context("18"), position: 90, duration: 120, updatedAt: Date().addingTimeInterval(1))
        history.adopt([remote])
        // Let the production five-second history sampler run while the old player remains paused.
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(history.entries, [remote])
        session.stop()
        XCTAssertEqual(history.entries, [remote])
        XCTAssertEqual(PlaybackHistory(file: file).entries, [remote], "Reopening must retain episode 18")
    }

    @MainActor func testPausedPositionCannotUndoRemoteSeekButDeliberateRewindCan() async throws {
        let (session, history, file) = fixture()
        defer { session.stop(); try? FileManager.default.removeItem(at: file) }
        try await start(session)
        session.player.pause()
        try await waitUntil { history.entries.first != nil }
        let remote = PlaybackHistoryEntry(context: context("17"), position: 90, duration: 120, updatedAt: Date().addingTimeInterval(1))
        history.adopt([remote])
        session.saveHistory()
        XCTAssertEqual(history.entries, [remote])
        // This is an intentional seek on the old player, so its new position should become current.
        await session.player.seek(to: CMTime(seconds: 10, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        session.saveHistory()
        XCTAssertEqual(try XCTUnwrap(history.entries.first).position, 10, accuracy: 0.25)
        XCTAssertGreaterThan(try XCTUnwrap(history.entries.first).updatedAt, remote.updatedAt)
        session.stop()
        XCTAssertEqual(try XCTUnwrap(PlaybackHistory(file: file).entries.first).position, 10, accuracy: 0.25)
    }

    @MainActor func testCastProgressIsRecordedAndPausedPlaceCannotUndoIt() async throws {
        let (session, history, file) = fixture()
        defer { session.stop(); try? FileManager.default.removeItem(at: file) }
        try await start(session)
        session.player.pause()
        try await waitUntil { history.entries.first != nil }
        // The TV plays on from where this device paused (#10755).
        session.castProgress(position: 90, duration: 120, paused: false, final: false)
        XCTAssertEqual(try XCTUnwrap(history.entries.first).position, 90, accuracy: 0.25)
        // The five-second sampler still sees the paused place; it must not undo the TV's.
        session.saveHistory()
        XCTAssertEqual(try XCTUnwrap(history.entries.first).position, 90, accuracy: 0.25)
        // Closing the player over the cast records where the TV had reached, and stopping the session
        // afterwards does not put the paused place back.
        session.castProgress(position: 100, duration: 120, paused: false, final: true)
        session.stop()
        XCTAssertEqual(try XCTUnwrap(PlaybackHistory(file: file).entries.first).position, 100, accuracy: 0.25)
    }

    @MainActor func testResumingOldEpisodeAndStartingAnotherEpisodeCanUpdateHistory() async throws {
        let (session, history, file) = fixture()
        defer { session.stop(); try? FileManager.default.removeItem(at: file) }
        try await start(session)
        session.player.pause()
        try await waitUntil { history.entries.first != nil }
        let pausedAt = session.player.currentTime().seconds
        history.adopt([PlaybackHistoryEntry(context: context("18"), position: 90, duration: 120, updatedAt: Date())])
        session.player.play()
        try await waitUntil { session.player.currentTime().seconds > pausedAt + 1 }
        session.player.pause()
        try await waitUntil { history.entries.first?.context.episodeID == "17" }
        XCTAssertGreaterThan(try XCTUnwrap(history.entries.first).position, pausedAt)
        // Starting a new episode resets the per-player checkpoint even at the same playback position.
        try await start(session, episode: "19", at: history.entries[0].position)
        session.player.pause()
        try await waitUntil { history.entries.first?.context.episodeID == "19" }
        session.stop()
        XCTAssertEqual(PlaybackHistory(file: file).entries.first?.context.episodeID, "19")
    }

    @MainActor func testOnlineSkipRetryReadsCorrectedNotFoundAnswer() async throws {
        try await withOnlineSkipLookups {
            let (session, _, file) = fixture()
            defer { session.stop(); try? FileManager.default.removeItem(at: file) }
            let key = UUID().uuidString
            let store = TMDBMatchStore.shared
            await store.save(try onlineSkipAnswer(matched: false), for: key)
            var keyReads = 0
            session.skipMatchKey = { _ in keyReads += 1; return key }
            try await start(session, skipScope: key)
            try await waitUntil { session.onlineSkipStatus == .unmatched }
            session.player.pause()
            // Starting reads the key for other lookups too (danmaku, audiences); only the retries are counted here.
            XCTAssertGreaterThan(keyReads, 0)
            keyReads = 0

            await store.save(try onlineSkipAnswer(matched: true), for: key)
            XCTAssertEqual(session.onlineSkipStatus, .unmatched, "Changing the cache alone must not restart a rejected lookup")
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(keyReads, 1, "An explicit retry must read the corrected identity")
            XCTAssertEqual(session.onlineSkipStatus, .looking)
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(keyReads, 1, "A lookup already in progress must not be duplicated")
            try await waitUntil { session.onlineSkipStatus == .unmappedEpisode }

            // An identified title with no safe season/episode mapping must be retryable as well.
            await store.save(try onlineSkipAnswer(matched: false), for: key)
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(keyReads, 2)
            try await waitUntil { session.onlineSkipStatus == .unmatched }
        }
    }

    @MainActor func testOnlineSkipRetryReadsCorrectedExplicitNoneChoice() async throws {
        try await withOnlineSkipLookups {
            let (session, _, file) = fixture()
            defer { session.stop(); try? FileManager.default.removeItem(at: file) }
            let key = UUID().uuidString
            let store = TMDBMatchStore.shared
            await store.save(try onlineSkipAnswer(matched: true), for: key)
            await store.choose(TMDBMatchStore.Choice.none, for: key)
            var keyReads = 0
            session.skipMatchKey = { _ in keyReads += 1; return key }
            try await start(session, skipScope: key)
            try await waitUntil { session.onlineSkipStatus == .unmatched }
            session.player.pause()
            // Starting reads the key for other lookups too (danmaku, audiences); only the retries are counted here.
            XCTAssertGreaterThan(keyReads, 0)
            keyReads = 0

            // The picker replaces "None of these" with a work; it must override the kept refusal.
            await store.choose(.work(.tv, 4416, season: nil), for: key)
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(keyReads, 1)
            try await waitUntil { session.onlineSkipStatus == .unmappedEpisode }
            await store.choose(nil, for: key)
        }
    }

    @MainActor func testOnlineSkipRetryCannotRestartWhenSwitchedOff() async throws {
        try await withOnlineSkipLookups {
            let (session, _, file) = fixture()
            defer { session.stop(); try? FileManager.default.removeItem(at: file) }
            let key = UUID().uuidString
            await TMDBMatchStore.shared.save(try onlineSkipAnswer(matched: false), for: key)
            var keyReads = 0
            session.skipMatchKey = { _ in keyReads += 1; return key }
            try await start(session, skipScope: key)
            try await waitUntil { session.onlineSkipStatus == .unmatched }
            session.player.pause()

            session.looksUpSkipsOnline = false
            await TMDBMatchStore.shared.save(try onlineSkipAnswer(matched: true), for: key)
            let readsBeforeRetry = keyReads
            session.lookUpSkipsOnlineNow()
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(keyReads, readsBeforeRetry, "Retry must honor the online lookup switch before reading identity")
            XCTAssertEqual(session.onlineSkipStatus, .off)
            XCTAssertFalse(PlaybackSkipLookup.enabled)
        }
    }

    @MainActor func testOnlineSkipRetryFollowsNewEpisodeAndClearsContextOnStop() async throws {
        try await withOnlineSkipLookups {
            let (session, _, file) = fixture()
            defer { session.stop(); try? FileManager.default.removeItem(at: file) }
            let firstKey = UUID().uuidString, nextKey = UUID().uuidString
            let store = TMDBMatchStore.shared
            await store.save(try onlineSkipAnswer(matched: false), for: firstKey)
            await store.save(try onlineSkipAnswer(matched: true), for: nextKey)
            var requestedEpisodes: [String] = []
            session.skipMatchKey = { channel in
                guard let episode = channel.historyContext?.episodeID else { return nil }
                requestedEpisodes.append(episode)
                return episode == "17" ? firstKey : nextKey
            }
            try await start(session, skipScope: firstKey)
            try await waitUntil { session.onlineSkipStatus == .unmatched }
            let firstMatch = try XCTUnwrap(session.onlineSkipMatch)
            XCTAssertEqual(firstMatch.key, firstKey)
            XCTAssertEqual(firstMatch.title, "Series")

            try await start(session, episode: "18", skipScope: nextKey)
            try await waitUntil { session.onlineSkipStatus == .unmappedEpisode }
            session.player.pause()
            let nextMatch = try XCTUnwrap(session.onlineSkipMatch)
            XCTAssertEqual(nextMatch.key, nextKey)
            let readsBeforeRetry = requestedEpisodes.count
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(requestedEpisodes.count, readsBeforeRetry + 1)
            XCTAssertEqual(requestedEpisodes.last, "18", "Retry must resolve the current episode, not its predecessor")
            try await waitUntil { session.onlineSkipStatus == .unmappedEpisode }

            session.stop()
            let readsBeforeStopRetry = requestedEpisodes.count
            XCTAssertNil(session.onlineSkipMatch, "Stopping must clear the picker context")
            session.lookUpSkipsOnlineNow()
            XCTAssertEqual(requestedEpisodes.count, readsBeforeStopRetry)
            XCTAssertEqual(session.onlineSkipStatus, .off)
        }
    }
}

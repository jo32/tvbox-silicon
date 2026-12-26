import Foundation
import Testing
@testable import TVCore

/// Serves `/<bytes>/<name>` as that many bytes.
private final class SongStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let bytes = Int(request.url?.pathComponents.dropFirst().first ?? "") ?? 0
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(bytes)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 7, count: bytes))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) @MainActor struct MusicSongCacheTests {
    private func makeCache() -> (MusicSongCache, URL, UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appending(path: "song-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "song-cache-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SongStub.self]
        return (MusicSongCache(root: root, defaults: defaults, session: URLSession(configuration: configuration)), root, defaults)
    }

    private func selection(_ id: String, bytes: Int, codec: MusicCodec = .mp3, degraded: Bool = false) -> MusicPlaybackSelection {
        let track = MusicTrack(platform: .qq, songID: id, title: id, artists: ["Test"], duration: 200)
        let probe = MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: 200, completeness: .complete, evidence: [.header])
        return MusicPlaybackSelection(track: track, candidate: MusicCandidate(platform: .qq, songID: id, provider: .lx),
                                      stream: ResolvedMusicStream(url: URL(string: "https://songs.invalid/\(bytes)/\(id).\(codec == .flac ? "flac" : "mp3")")!),
                                      probe: probe, degraded: degraded, attempts: [], untried: [])
    }

    @Test func aPlayedSongPlaysAgainFromItsFile() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let played = selection("a", bytes: 4096)
        #expect(cache.selection(for: played.track, preference: .high) == nil)
        cache.keep(played)
        await cache.fetching?.value
        let kept = try #require(cache.selection(for: played.track, preference: .high))
        #expect(kept.stream.url.isFileURL)
        #expect(try Data(contentsOf: kept.stream.url).count == 4096)
        #expect(cache.count == 1 && cache.size == 4096)
        // The index outlives the app: a new cache on the same folder finds the song.
        let reopened = MusicSongCache(root: root, defaults: UserDefaults(suiteName: "song-cache-reopen")!)
        #expect(reopened.has(played.track, preference: .high))
    }

    @Test func aLossyCopyStandsInForLosslessOnlyWhenNothingElsePlays() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let lossy = selection("b", bytes: 2048)
        cache.keep(lossy)
        await cache.fetching?.value
        #expect(!cache.has(lossy.track, preference: .losslessPreferred))
        #expect(cache.selection(for: lossy.track, preference: .losslessPreferred) == nil)
        let fallback = try #require(cache.selection(for: lossy.track, preference: .losslessPreferred, anyQuality: true))
        #expect(fallback.degraded)
        // A lossless play of the same song replaces the lossy copy.
        cache.keep(selection("b", bytes: 3000, codec: .flac))
        await cache.fetching?.value
        #expect(cache.has(lossy.track, preference: .losslessPreferred))
        #expect(cache.size == 3000)
    }

    /// #7855: with Lossless first, a song its channels only have as MP3 was kept and then never used, so every play asked
    /// all of them again.
    @Test func aLossyCopyThatWasTheBestThereIsPlaysAgainAtOnce() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        // Kept while lossless wasn't asked for: says nothing about what the channels have.
        cache.keep(selection("c", bytes: 2048))
        await cache.fetching?.value
        let best = selection("c", bytes: 2048, degraded: true)
        #expect(!cache.has(best.track, preference: .losslessPreferred))
        // Asked for lossless, the channels had only this: the copy already kept is marked, not fetched again.
        cache.keep(best)
        #expect(cache.fetching == nil)
        #expect(cache.has(best.track, preference: .losslessPreferred))
        let kept = try #require(cache.selection(for: best.track, preference: .losslessPreferred))
        #expect(kept.degraded && kept.stream.url.isFileURL)
        #expect(cache.selection(for: best.track, preference: .losslessOnly) == nil)
        // Playing the copy itself doesn't count as asking the channels.
        cache.keep(kept)
        // The mark outlives the app.
        let reopened = MusicSongCache(root: root, defaults: UserDefaults(suiteName: "song-cache-reopen")!)
        #expect(reopened.has(best.track, preference: .losslessPreferred))
        // A song first kept that way has it from the start.
        let fresh = selection("d", bytes: 1024, degraded: true)
        cache.keep(fresh)
        await cache.fetching?.value
        #expect(cache.has(fresh.track, preference: .losslessPreferred))
    }

    /// #9948: the version without the singer was kept, and kept playing after the listener switched to another channel.
    @Test func aChannelPickedByHandReplacesTheKeptCopy() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = selection("p", bytes: 2048)
        cache.keep(first); await cache.fetching?.value
        // The channel it came from already: the copy stays.
        cache.replace(first.track, with: first.candidate)
        #expect(cache.has(first.track, preference: .high))
        let picked = MusicPlaybackSelection(track: first.track, candidate: MusicCandidate(platform: .netease, songID: "p2", provider: .lx),
                                            stream: ResolvedMusicStream(url: URL(string: "https://songs.invalid/3000/p2.mp3")!),
                                            probe: first.probe, degraded: false, attempts: [], untried: [])
        cache.replace(first.track, with: picked.candidate)
        #expect(cache.selection(for: first.track, preference: .high) == nil && cache.size == 0)
        cache.keep(picked); await cache.fetching?.value
        let kept = try #require(cache.selection(for: first.track, preference: .high))
        #expect(kept.candidate == picked.candidate)
        #expect(try Data(contentsOf: kept.stream.url).count == 3000)
    }

    @Test func theSongsPlayedLongestAgoMakeRoom() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        cache.megabytes = 1
        let first = selection("c1", bytes: 600_000), second = selection("c2", bytes: 600_000)
        cache.keep(first); await cache.fetching?.value
        cache.keep(second); await cache.fetching?.value
        #expect(!cache.has(first.track, preference: .high))
        #expect(cache.has(second.track, preference: .high))
        #expect(cache.size <= 1 << 20)
        // Off keeps none and drops what was kept.
        cache.megabytes = 0
        #expect(cache.count == 0)
        cache.keep(first)
        #expect(cache.fetching == nil)
    }

    @Test func clearRemovesEverySong() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        cache.keep(selection("d", bytes: 1000)); await cache.fetching?.value
        #expect(cache.count == 1)
        cache.clear()
        #expect(cache.count == 0 && cache.size == 0)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func onlyChannelSongsAreKept() async throws {
        let (cache, root, _) = makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        var playlist = selection("e", bytes: 1000, codec: .aac)
        playlist.stream = ResolvedMusicStream(url: URL(string: "https://songs.invalid/1000/e.m3u8")!)
        cache.keep(playlist)
        #expect(cache.fetching == nil)
        let context = PlaybackHistoryContext(origin: URL(string: "https://sub.invalid/")!, sourceKey: "k", sourceName: "S", videoID: "v",
                                             videoName: "Book", poster: nil, episodeID: "1", episodeName: "One", episodeFlag: "f")
        var episode = selection("f", bytes: 1000)
        episode.track = MusicTrack(source: context, address: "https://sub.invalid/1")
        cache.keep(episode)
        #expect(cache.fetching == nil)
    }

    @Test func theSongCacheCountsAsCache() {
        #expect(LocalCacheFiles.clears("/var/mobile/Containers/Data/Application/X/Library/Caches/YingxiaMusic-v1/ab.mp3"))
    }
}

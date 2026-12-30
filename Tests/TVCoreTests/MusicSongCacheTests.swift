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

}

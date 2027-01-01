import Foundation
import Testing
@testable import TVCore

@Test func hlsPlaylistsAreRewrittenToLocalParts() throws {
    let text = """
    #EXTM3U
    #EXT-X-VERSION:6
    #EXT-X-TARGETDURATION:6
    #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.com/k1",IV=0x01
    #EXT-X-MAP:URI="init.mp4",BYTERANGE="720@0"
    #EXTINF:6.0,
    #EXT-X-BYTERANGE:1000@720
    media.mp4
    #EXTINF:6.0,
    #EXT-X-BYTERANGE:500
    media.mp4
    #EXT-X-KEY:METHOD=AES-128,URI="https://keys.example.com/k1",IV=0x02
    #EXTINF:4.0,
    https://cdn.example.com/seg/3.png?token=a
    #EXT-X-ENDLIST
    """
    let local = try HLS.localize(text, base: URL(string: "https://example.com/v/index.m3u8")!)
    #expect(local.parts.map(\.name) == ["parts/key-0.key", "parts/init-1.mp4", "parts/00000.mp4", "parts/00001.mp4", "parts/00002.ts"])
    #expect(local.parts[1].range == 0...719)
    #expect(local.parts[2].range == 720...1719)
    // A byte range without an offset continues where the previous one of the same file ended.
    #expect(local.parts[3].range == 1720...2219)
    #expect(local.parts[2].url.absoluteString == "https://example.com/v/media.mp4")
    #expect(local.parts.map(\.transportStream) == [false, false, false, false, true])
    #expect(local.playlist.contains("#EXT-X-KEY:METHOD=AES-128,URI=\"parts/key-0.key\",IV=0x02"))
    #expect(local.playlist.contains("#EXT-X-MAP:URI=\"parts/init-1.mp4\"\n"))
    #expect(!local.playlist.contains("BYTERANGE"))
    #expect(local.playlist.hasSuffix("parts/00002.ts\n#EXT-X-ENDLIST\n"))
}

@Test func downloadsLeaveOutTheAdsStreamingSkips() throws {
    // #2320: Skip Ad Segments worked while streaming only, so a downloaded episode kept its ads.
    let base = URL(string: "https://film.example/v/index.m3u8")!
    func film(_ range: Range<Int>) -> String { range.map { "#EXTINF:10,\nseg\($0).ts\n" }.joined() }
    func playlist(key: String = "") -> String {
        "#EXTM3U\n#EXT-X-TARGETDURATION:10\n" + key + film(0..<20) + "#EXT-X-DISCONTINUITY\n#EXTINF:8,\nhttps://ads.example/a/1.ts\n#EXTINF:8,\nhttps://ads.example/a/2.ts\n"
            + "#EXT-X-DISCONTINUITY\n" + film(20..<40) + "#EXT-X-ENDLIST\n"
    }
    let cleaned = try #require(HLS.withoutAds(playlist(), base: base))
    let local = try HLS.localize(cleaned.text, base: base)
    #expect(local.parts.count == 40 && local.parts.allSatisfy { $0.url.host() == "film.example" })
    #expect(try HLS.localize(playlist(), base: base).parts.count == 42)
    // With an IV of its own the film decrypts wherever its segments are; without one they stay where they were.
    #expect(HLS.withoutAds(playlist(key: "#EXT-X-KEY:METHOD=AES-128,URI=\"k.key\",IV=0x01\n"), base: base) != nil)
    #expect(HLS.withoutAds(playlist(key: "#EXT-X-KEY:METHOD=AES-128,URI=\"k.key\"\n"), base: base) == nil)
    // Nothing recognized: nothing changes.
    #expect(HLS.withoutAds("#EXTM3U\n" + film(0..<40) + "#EXT-X-ENDLIST\n", base: base) == nil)
}

@Test func liveAndProtectedPlaylistsAreRefused() {
    let base = URL(string: "https://example.com/live.m3u8")!
    #expect(throws: TransferError.live) { try HLS.localize("#EXTM3U\n#EXTINF:6,\na.ts\n", base: base) }
    #expect(throws: TransferError.protected) {
        try HLS.localize("#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://key\"\n#EXTINF:6,\na.ts\n#EXT-X-ENDLIST\n", base: base)
    }
}

@Test func theBestVariantIsChosenByBandwidth() {
    let text = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nlow/index.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS=\"avc1.640028,mp4a.40.2\"\nhigh/index.m3u8\n"
    let variants = HLS.variants(text, base: URL(string: "https://example.com/master.m3u8")!)
    let best = variants.max { $0.bandwidth < $1.bandwidth }
    #expect(variants.count == 2)
    #expect(best?.url.absoluteString == "https://example.com/high/index.m3u8")
    #expect(best?.height == 1080)
}

@Test func rangedFilesSplitIntoChunks() {
    let file = TransferPlan.RemoteFile(urls: [], name: "media.part", length: Transfer.chunk * 2 + 10, ranged: true, done: [0, 2])
    #expect(file.chunks == 3)
    #expect(file.range(2) == Transfer.chunk * 2...Transfer.chunk * 2 + 9)
    #expect(file.saved == Transfer.chunk + 10)
}

/// `LocalMediaServer` serves one folder, as in the app (the download library). Tests that use it share this root, each in
/// its own subfolder: two roots asked for at once in a parallel run swapped the folder under the other test.
let localMediaTestRoot = FileManager.default.temporaryDirectory.appending(path: "tvbox-local-media-tests")

@Test func theLocalServerAnswersRangesInsideItsFolderOnly() async throws {
    let root = localMediaTestRoot, item = "item-\(UUID().uuidString)"
    try FileManager.default.createDirectory(at: root.appending(path: "\(item)/parts"), withIntermediateDirectories: true)
    try Data("0123456789".utf8).write(to: root.appending(path: "\(item)/parts/00000.ts"))
    defer { try? FileManager.default.removeItem(at: root.appending(path: item)) }
    let url = try await LocalMediaServer.shared.address(of: root.appending(path: "\(item)/parts/00000.ts"), root: root)
    var request = URLRequest(url: url)
    request.setValue("bytes=2-5", forHTTPHeaderField: "Range")
    let (data, response) = try await URLSession.shared.data(for: request)
    #expect((response as? HTTPURLResponse)?.statusCode == 206)
    #expect(String(decoding: data, as: UTF8.self) == "2345")
    #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "video/mp2t")
    let outside = url.deletingLastPathComponent().appending(path: "../../../etc/hosts")
    let (_, refused) = try await URLSession.shared.data(from: outside)
    #expect((refused as? HTTPURLResponse)?.statusCode == 404)
}

@Test func aSavedDownloadListensAgainOnANewPortAfterItsListenerIsTakenBack() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root.appending(path: "item"), withIntermediateDirectories: true)
    try Data("#EXTM3U\n".utf8).write(to: root.appending(path: "item/index.m3u8"))
    defer { try? FileManager.default.removeItem(at: root) }
    let server = LocalMediaServer()
    let stale = try await server.address(of: root.appending(path: "item/index.m3u8"), root: root)
    #expect(server.serves(stale))
    #expect(!server.serves(URL(string: "http://127.0.0.1:\(stale.port ?? 0)/other/item/index.m3u8")!))
    #expect(!server.serves(URL(string: "https://example.com\(stale.path())")!))
    // Both addresses of one stale listener share the new one; the path and token stay.
    let fresh = try #require(try await server.relisten(stale))
    let again = try #require(try await server.relisten(stale))
    #expect(again.port == fresh.port && fresh.path() == stale.path())
    let (data, response) = try await URLSession.shared.data(from: fresh)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(String(decoding: data, as: UTF8.self) == "#EXTM3U\n")
    // Addresses asked for afterwards come from the new listener.
    #expect(try await server.address(of: root.appending(path: "item/index.m3u8"), root: root).port == fresh.port)
    #expect(try await server.relisten(URL(string: "http://example.com/x")!) == nil)
}

@MainActor @Test func downloadsWhoseFilesWereDeletedOrMovedAreForgotten() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let items = (1...3).map { number in
        let episode = Episode(id: "\(number)", name: "第 \(number) 集", address: "https://example.com/\(number).mp4", flag: "line")
        return DownloadItem(id: "e\(number)", title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mp4")
    }
    for item in items {
        try FileManager.default.createDirectory(at: root.appending(path: item.id), withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: root.appending(path: item.id).appending(path: "media.mp4"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.items.map(\.id) == ["e1", "e2", "e3"])
    // The player's Previous and Next step through the show's saved episodes, and stop at its ends.
    let first = URL(string: "tvbox-download://e1")!, last = URL(string: "tvbox-download://e3")!
    #expect(library.neighbor(of: first, offset: 1)?.id == "e2" && library.neighbor(of: last, offset: -1)?.id == "e2")
    #expect(library.neighbor(of: first, offset: -1) == nil && library.neighbor(of: last, offset: 1) == nil)
    #expect(library.file(for: items[0]) == root.appending(path: "e1").appending(path: "media.mp4"))

    // Moved away in Finder: playing it says so and it leaves the list.
    try FileManager.default.removeItem(at: root.appending(path: "e1").appending(path: "media.mp4"))
    await #expect(throws: TVError.self) { try await library.playbackAddress(for: URL(string: "tvbox-download://e1")!) }
    #expect(library.items.map(\.id) == ["e2", "e3"])
    // Deleted while the app was open: the next look at the page drops it, and a relaunch agrees.
    try FileManager.default.removeItem(at: root.appending(path: "e2"))
    library.forgetMissing()
    #expect(library.items.map(\.id) == ["e3"])
    #expect(DownloadLibrary(root: root, defaults: defaults).items.map(\.id) == ["e3"])
    // The whole folder deleted: the list is still saved, in a new folder.
    try FileManager.default.removeItem(at: root)
    library.forgetMissing()
    #expect(library.items.isEmpty)
    #expect(FileManager.default.fileExists(atPath: DownloadIndex.url(root: root).path))
}

@MainActor @Test func savedSongsWhoseFilesAreGoneAreForgotten() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "music-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let songs = (1...2).map { MusicTrack(platform: .qq, songID: "s\($0)", title: "Song \($0)", artists: ["A"]) }
    let items = songs.map { MusicDownload(track: $0, created: Date(), status: .completed, media: "audio.flac") }
    for item in items {
        let folder = root.appending(path: item.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fLaC".utf8).write(to: folder.appending(path: "audio.flac"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "music-downloads.json"))
    let library = MusicDownloadLibrary(root: root)
    #expect(library.completed.count == 2)
    try FileManager.default.removeItem(at: root.appending(path: items[0].id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))
    #expect(library.localSelection(for: songs[0]) == nil)
    library.forgetMissing()
    #expect(library.items.map(\.id) == [songs[1].id])
}

/// A failed song's menu (#11042, #11047) names why caching stopped and retries it: the reason is the
/// stored failure, shown only while failed, and Retry queues the song again with the reason cleared.
/// A finished song is left alone by Retry, even with an old failure text still stored.
@MainActor @Test func failedSongMenuReasonAndRetry() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "music-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let failed = MusicTrack(platform: .qq, songID: "f1", title: "Failed", artists: ["A"])
    let done = MusicTrack(platform: .qq, songID: "d1", title: "Done", artists: ["A"])
    let items = [
        MusicDownload(track: failed, created: Date(), status: .failed, failure: " Unsupported audio format "),
        MusicDownload(track: done, created: Date(), status: .completed, failure: "Unsupported audio format", media: "audio.flac"),
    ]
    #expect(items[0].failureReason == "Unsupported audio format")
    #expect(items[1].failureReason == nil)
    #expect(MusicDownload(track: failed, created: Date(), status: .failed, failure: "  ").failureReason == nil)
    #expect(MusicDownload(track: failed, created: Date(), status: .failed).failureReason == nil)
    let folder = root.appending(path: items[1].id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("fLaC".utf8).write(to: folder.appending(path: "audio.flac"))
    try JSONEncoder().encode(items).write(to: root.appending(path: "music-downloads.json"))
    let library = MusicDownloadLibrary(root: root)
    library.resolver = { _ in throw MusicProviderError.rateLimited(until: Date().addingTimeInterval(3600)) }
    library.retry(done.id)
    #expect(library.item(id: done.id)?.status == .completed)
    library.retry(failed.id)
    let retried = try #require(library.item(id: failed.id))
    #expect(retried.status == .queued || retried.status == .downloading)
    #expect(retried.failureReason == nil)
}

/// Songs past the channels' request budgets wait in the queue, and hold back the songs after them, rather than failing
/// at once with every song after them: an album of 145 failed in half a minute (error group 57e0ec4f6e1a). A song that
/// would wait too long fails as before.
@MainActor @Test func musicDownloadsWaitForRequestBudgets() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let library = MusicDownloadLibrary(root: root)
    var asked: [String] = []
    var until = Date().addingTimeInterval(1)
    library.resolver = { track in
        asked.append(track.title)
        throw MusicProviderError.rateLimited(until: until)
    }
    func settle(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }
    let songs = (1...3).map { MusicTrack(platform: .qq, songID: "s\($0)", title: "Song \($0)", artists: ["A"]) }
    library.download(songs)
    try await settle { asked.count == 2 && library.items.allSatisfy { $0.status == .queued } }
    // The two that started wait; the third doesn't start meanwhile; none failed.
    #expect(Set(asked) == ["Song 1", "Song 2"])
    #expect(library.items.allSatisfy { $0.status == .queued })
    #expect(library.heldUntil != nil)

    // Once the wait is over they are asked again. A limit that ends past the longest wait fails them as before,
    // and the third song then gets its turn.
    until = Date().addingTimeInterval(3600)
    try await settle { library.items.allSatisfy { $0.status == .failed } }
    #expect(library.items.allSatisfy { $0.status == .failed })
    #expect(asked.filter { $0 == "Song 1" }.count == 2)
    #expect(asked.contains("Song 3"))
    #expect(library.heldUntil == nil)
}

@MainActor @Test func downloadedEpisodesPlayOnInEpisodeOrderWhateverTheirSizeTags() throws {
    // #1022: drive files start with their size, so by name 14 [2.3GB] came before 16 [2.3GB] and 15 [2.9GB].
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let names = [14: "[2.3GB]行尸走肉S09E14.mkv【行尸走肉第九季】", 16: "[2.3GB]行尸走肉S09E16.mkv【行尸走肉第九季】",
                 15: "[2.9GB]行尸走肉S09E15.mkv【行尸走肉第九季】"]
    let items = [14, 16, 15].map { number in
        let episode = Episode(id: "\(number)", name: names[number]!, address: "https://example.com/\(number).mkv", flag: "夸克原画")
        return DownloadItem(id: "e\(number)", title: "行尸走肉第九季", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mkv")
    }
    for item in items {
        try FileManager.default.createDirectory(at: root.appending(path: item.id), withIntermediateDirectories: true)
        try Data("mkv".utf8).write(to: root.appending(path: item.id).appending(path: "media.mkv"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(DownloadItem.inEpisodeOrder(items).map(\.id) == ["e14", "e15", "e16"])
    let next = library.neighbor(of: URL(string: "tvbox-download://e14")!, offset: 1)
    #expect(next?.id == "e15")
    #expect(library.neighbor(of: URL(string: "tvbox-download://e16")!, offset: -1)?.id == "e15")
}

@MainActor @Test func downloadedDuplicateEpisodesAreSteppedOverNotPlayedAgain() throws {
    // #10864: the same episode saved from two lines blocked the next episode.
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let saved = [("e1a", 1, "lineA"), ("e1b", 1, "lineB"), ("e2a", 2, "lineA"), ("e2b", 2, "lineB"), ("e3b", 3, "lineB")]
    let items = saved.map { id, number, flag in
        let episode = Episode(id: "\(number)-\(flag)", name: "第 \(number) 集", address: "https://example.com/\(id).mp4", flag: flag)
        return DownloadItem(id: id, title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mp4")
    }
    for item in items {
        try FileManager.default.createDirectory(at: root.appending(path: item.id), withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: root.appending(path: item.id).appending(path: "media.mp4"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    func neighbor(_ id: String, _ offset: Int) -> String? { library.neighbor(of: URL(string: "tvbox-download://\(id)")!, offset: offset)?.id }
    #expect(neighbor("e1a", 1) == "e2a" && neighbor("e1b", 1) == "e2b")
    #expect(neighbor("e2a", -1) == "e1a" && neighbor("e3b", -1) == "e2b")
    #expect(neighbor("e1a", -1) == nil && neighbor("e3b", 1) == nil)
    let ordered = DownloadItem.inEpisodeOrder(items)
    let finished = DownloadWatchProgress(position: 100, duration: 100, updatedAt: Date())
    #expect(DownloadItem.continuation(in: ordered) { $0.id == "e1a" ? finished : nil }?.id == "e2a")
    #expect(DownloadItem.continuation(in: ordered) { $0.id == "e2b" ? finished : nil }?.id == "e3b")
}

@MainActor @Test func cachedEpisodeProgressSurvivesRelaunchAndSelectiveRemoval() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "site", name: "Site", type: 1, api: "", raw: [:])
    let items = try (1...3).map { number in
        let episode = Episode(id: String(number), name: "Episode \(number)", address: "", flag: "line")
        let id = "e\(number)", folder = root.appending(path: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appending(path: "movie.mp4"))
        return DownloadItem(id: id, title: "Series", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "show", episode: episode), created: Date(),
                            status: .completed, media: "movie.mp4")
    }
    // The pre-checkpoint index has no watchProgress field.
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root)
    for (offset, item) in items.enumerated() {
        library.recordPlayback(id: item.id, profile: "main", position: Double(offset + 1) * 20, duration: 120)
    }
    library.recordPlayback(id: "e2", profile: "guest", position: 120, duration: 120)
    library.recordPlayback(id: "e2", profile: "main", position: 15, duration: 120)
    var removedIDs: [String] = []
    library.onRemove = { removed in removedIDs = removed.map(\.id) }
    library.remove(["e1", "e3"])
    #expect(removedIDs == ["e1", "e3"])
    let restored = DownloadLibrary(root: root)
    #expect(restored.items.map(\.id) == ["e2"])
    let kept = try #require(restored.item(id: "e2"))
    #expect(kept.watchProgress?["main"]?.resumePosition == 15)
    #expect(kept.watchProgress?["guest"]?.completed == true)
    #expect(kept.watchProgress?["guest"]?.resumePosition == nil)
    #expect(restored.file(for: kept) != nil)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "e1").path))
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "e3").path))
}

/// Deleting only moves the folders on the main thread; the files, thousands for an HLS show, go after it, or at the next
/// launch when the app was closed on them.
@MainActor @Test func deletedDownloadsLeaveTheirFilesToTheBackground() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "yx-removed-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 1, api: "https://example.com/api", raw: [:])
    let items = ["e1", "e2"].map { id in
        DownloadItem(id: id, title: "Show", episode: id, poster: nil, posterHeaders: [:],
                     source: DownloadSource(site: site, videoID: "show", episode: Episode(id: id, name: id, address: "https://example.com/\(id).m3u8", flag: "m3u8")),
                     created: Date(), status: .completed, media: "index.m3u8")
    }
    let files = FileManager.default
    for item in items {
        try files.createDirectory(at: root.appending(path: item.id), withIntermediateDirectories: true)
        for name in ["index.m3u8", "0.ts", "1.ts"] { try Data("x".utf8).write(to: root.appending(path: "\(item.id)/\(name)")) }
    }
    // What a launch before was closed on.
    let leftover = root.appending(path: "Removed/old")
    try files.createDirectory(at: leftover, withIntermediateDirectories: true)
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root)
    #expect(library.items.count == 2)
    library.remove(["e1"])
    #expect(library.items.map(\.id) == ["e2"])
    #expect(!files.fileExists(atPath: root.appending(path: "e1").path))
    func left() -> Int { (try? files.contentsOfDirectory(atPath: root.appending(path: "Removed").path).count) ?? 0 }
    for _ in 0..<200 where left() > 0 { try await Task.sleep(for: .milliseconds(25)) }
    #expect(left() == 0)
    #expect(files.fileExists(atPath: root.appending(path: "e2/0.ts").path))
}

/// Orphaned UUID folders left in the downloads root outside the index are swept on launch (#11055).
@MainActor @Test func orphanedDownloadFoldersAreSweptOnLaunch() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "yx-orphans-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 1, api: "https://example.com/api", raw: [:])
    let keptID = UUID().uuidString.lowercased(), orphanID = UUID().uuidString.lowercased()
    let item = DownloadItem(id: keptID, title: "Show", episode: "E1", poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "show", episode: Episode(id: "1", name: "E1", address: "https://example.com/1.mp4", flag: "mp4")),
                            created: Date(), status: .completed, media: "media.mp4")
    let files = FileManager.default
    try files.createDirectory(at: root.appending(path: keptID), withIntermediateDirectories: true)
    try Data("ok".utf8).write(to: root.appending(path: "\(keptID)/media.mp4"))
    try files.createDirectory(at: root.appending(path: "\(orphanID)/parts"), withIntermediateDirectories: true)
    try Data("stale".utf8).write(to: root.appending(path: "\(orphanID)/parts/part.bin"))
    try JSONEncoder().encode([item]).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root)
    #expect(library.items.map(\.id) == [keptID])
    #expect(!files.fileExists(atPath: root.appending(path: orphanID).path))
    func left() -> Int { (try? files.contentsOfDirectory(atPath: root.appending(path: "Removed").path).count) ?? 0 }
    for _ in 0..<200 where left() > 0 { try await Task.sleep(for: .milliseconds(25)) }
    #expect(left() == 0)
    #expect(files.fileExists(atPath: root.appending(path: "\(keptID)/media.mp4").path))
}

/// A mirror that sends part of a file and then drops, and one that sends it whole.
private final class PartialMirrorProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.url!.host() == "partial.example.com" {
            client?.urlProtocol(self, didLoad: Data("PART".utf8))
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocol(self, didLoad: Data("WHOLE".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

/// HLS segments as a host serves them here: whole, unless the address says otherwise.
private final class SegmentProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let ranged = request.value(forHTTPHeaderField: "Range") != nil
        let response = HTTPURLResponse(url: request.url!, statusCode: ranged ? 206 : 200,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body: String
        switch request.url!.lastPathComponent {
        case "seg0.ts": body = "AAAA"
        case "seg1.ts": body = "BBBB"
        case "empty.ts": body = ""
        default: body = "XXXX"
        }
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A non-ranged file whose first mirror drops mid-body is restarted into an empty file, not appended
/// behind the part already written: the saved file is the whole file once, never part + whole.
@Test func aDroppedMirrorRestartsANonRangedFileInsteadOfAppending() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "transfer-restart-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PartialMirrorProtocol.self]
    let transfer = Transfer(folder: folder, meter: DownloadMeter(), session: URLSession(configuration: configuration),
                            resolve: { throw CancellationError() }, note: { _ in })
    let target = folder.appending(path: "media.part")
    FileManager.default.createFile(atPath: target.path, contents: nil)
    let writer = try FileWriter(target)
    _ = try await transfer.get([URL(string: "https://partial.example.com/file.mp4")!,
                                URL(string: "https://whole.example.com/file.mp4")!],
                               headers: [:], sink: { data in try writer.append(data) },
                               restart: { try writer.truncate(0) })
    try writer.close()
    #expect(try Data(contentsOf: target) == Data("WHOLE".utf8))
    #expect(transfer.meter.received == 5)
}

private func segmentTransfer(in folder: URL, parts: [TransferPlan.Part]) throws -> Transfer {
    try FileManager.default.createDirectory(at: folder.appending(path: "parts"), withIntermediateDirectories: true)
    let plan = TransferPlan(kind: .hls, headers: [:], parts: parts, playlist: "#EXTM3U\n")
    try JSONEncoder().encode(plan).write(to: folder.appending(path: "plan.json"))
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SegmentProtocol.self]
    return Transfer(folder: folder, meter: DownloadMeter(), session: URLSession(configuration: configuration),
                    resolve: { throw CancellationError() }, note: { _ in })
}

/// A part already on disk counts as done only when it can be whole: an empty file and a file shorter
/// than its byte range are fetched again, a whole one is left as it is.
@Test func emptyOrShortHLSPartsAreFetchedAgain() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "transfer-parts-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let parts = [TransferPlan.Part(url: URL(string: "https://example.com/seg0.ts")!, range: nil,
                                   name: "parts/00000.ts", transportStream: true),
                 TransferPlan.Part(url: URL(string: "https://example.com/seg1.ts")!, range: 0...3,
                                   name: "parts/00001.ts", transportStream: false),
                 TransferPlan.Part(url: URL(string: "https://example.com/seg2.ts")!, range: nil,
                                   name: "parts/00002.ts", transportStream: true)]
    let transfer = try segmentTransfer(in: folder, parts: parts)
    try Data().write(to: folder.appending(path: "parts/00000.ts"))
    try Data("BB".utf8).write(to: folder.appending(path: "parts/00001.ts"))
    try Data("CCCC".utf8).write(to: folder.appending(path: "parts/00002.ts"))
    #expect(try await transfer.run() == "index.m3u8")
    #expect(try Data(contentsOf: folder.appending(path: "parts/00000.ts")) == Data("AAAA".utf8))
    #expect(try Data(contentsOf: folder.appending(path: "parts/00001.ts")) == Data("BBBB".utf8))
    #expect(try Data(contentsOf: folder.appending(path: "parts/00002.ts")) == Data("CCCC".utf8))
}

/// An empty answer is not a segment: the download fails instead of finishing with a hole in it,
/// and nothing is saved under the part's name.
@Test func anEmptyHLSAnswerIsNotSavedAsASegment() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "transfer-empty-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let part = TransferPlan.Part(url: URL(string: "https://example.com/empty.ts")!, range: nil,
                                 name: "parts/00000.ts", transportStream: true)
    let transfer = try segmentTransfer(in: folder, parts: [part])
    await #expect(throws: TransferError.incomplete) { try await transfer.run() }
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "parts/00000.ts").path))
}

/// Automatic cleanup counts a finished download's age from when it finished, not from when it was
/// queued: one that waited a month and finished yesterday stays, one finished past the age goes,
/// and one finished before that time was kept counts from queueing, as before.
@MainActor @Test func automaticCleanupCountsFromFinishingNotQueueing() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-prune-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
    func item(_ id: String, created: Date, status: DownloadItem.Status, finished: Date?) -> DownloadItem {
        let episode = Episode(id: id, name: "Episode \(id)", address: "https://example.com/\(id).mp4", flag: "line")
        return DownloadItem(id: id, title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: created,
                            status: status, media: status == .completed ? "media.mp4" : nil, finished: finished)
    }
    let items = [item("queued-long", created: daysAgo(30), status: .completed, finished: daysAgo(1)),
                 item("finished-old", created: daysAgo(30), status: .completed, finished: daysAgo(10)),
                 item("legacy", created: daysAgo(30), status: .completed, finished: nil),
                 item("paused-old", created: daysAgo(30), status: .paused, finished: nil),
                 item("recent", created: daysAgo(1), status: .completed, finished: daysAgo(1))]
    for item in items where item.status == .completed {
        try FileManager.default.createDirectory(at: root.appending(path: item.id), withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: root.appending(path: item.id).appending(path: "media.mp4"))
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    defaults.set(7, forKey: DownloadLibrary.autoDeleteKey)
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.pruneOld(now: now) == 2)
    #expect(Set(library.items.map(\.id)) == ["queued-long", "paused-old", "recent"])
}

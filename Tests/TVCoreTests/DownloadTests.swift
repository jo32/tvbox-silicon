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

@Test func songFilesAreNamedByTheirFirstBytes() {
    let bare = URL(string: "https://music.example.com/stream?id=1")!
    #expect(Transfer.fileExtension(bare, mime: "application/octet-stream", head: Data("fLaC\0\0\0\"".utf8)) == "flac")
    #expect(Transfer.fileExtension(bare, mime: "", head: Data("ID3\u{4}\0\0\0\0\0\0\0\0".utf8)) == "mp3")
    #expect(Transfer.fileExtension(bare, mime: "", head: Data([0xFF, 0xFB, 0x90, 0x64])) == "mp3")
    #expect(Transfer.fileExtension(bare, mime: "", head: Data([0xFF, 0xF1, 0x50, 0x80])) == "aac")
    #expect(Transfer.fileExtension(bare, mime: "audio/x-flac") == "flac")
    // Video detection is unchanged.
    #expect(Transfer.fileExtension(bare, mime: "", head: Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D])) == "mp4")
    // A disc image keeps its name, by its bytes or the address's, or the cached copy
    // is saved as media.mp4 and AVPlayer refuses it (#5179).
    var disc = Data(count: DiscImage.headLength)
    disc.replaceSubrange(32_769..<32_774, with: Data("CD001".utf8))
    #expect(Transfer.fileExtension(bare, mime: "application/octet-stream", head: disc) == "iso")
    #expect(Transfer.fileExtension(URL(string: "https://drive.example/E03.iso")!, mime: "application/octet-stream") == "iso")
    #expect(Transfer.fileExtension(URL(string: "https://drive.example/movie.rmvb")!, mime: "") == "rmvb")
}

/// Saved as media.mp4 by a build before #5179: named for what it is when it is next played (#10557).
@Test func aCachedDiscImageNamedMP4TakesItsOwnName() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "renamed-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let saved = folder.appending(path: "media.mp4")
    try Data([0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D]).write(to: saved)
    #expect(DownloadLibrary.renamed("media.mp4", in: folder) == nil)
    var disc = Data(count: DiscImage.headLength + 10)
    disc.replaceSubrange(32_769..<32_774, with: Data("BEA01".utf8))
    try disc.write(to: saved)
    #expect(DownloadLibrary.renamed("media.mp4", in: folder) == "media.iso")
    #expect(try Data(contentsOf: folder.appending(path: "media.iso")) == disc)
    #expect(!FileManager.default.fileExists(atPath: saved.path))
}

@Test func savedLyricsReadBackTheSame() throws {
    let lyrics = try #require(MusicLyrics.parse("[00:01.00]故事的小黄花\n[00:05.50]从出生那年就飘着", platform: .qq))
    let decoded = try JSONDecoder().decode(MusicLyrics.self, from: JSONEncoder().encode(lyrics))
    #expect(decoded == lyrics)
    #expect(decoded.index(at: 6) == 1)
}

@MainActor @Test func musicDownloadsKeepTheirAlbumsAndPlaylistsAndPauseTogether() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "music-downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let songs = (1...3).map { MusicTrack(platform: .qq, songID: "s\($0)", title: "Song \($0)", artists: ["A"]) }
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "a1", title: "Album")
    let playlist = MusicCollection(kind: .playlist, platform: .qq, collectionID: "p1", title: "Mix")
    let library = MusicDownloadLibrary(root: root)
    library.download(Array(songs.prefix(2)), from: album)
    library.download([songs[2], songs[0]], from: playlist)
    // Most recent first, each in its own order; a song in both is saved once.
    #expect(library.collections.map(\.id) == [playlist.id, album.id])
    #expect(library.items(in: try #require(library.collection(id: playlist.id))).map(\.id) == [songs[2].id, songs[0].id])
    #expect(library.items.count == 3)

    library.pauseAll()
    #expect(library.items.allSatisfy { $0.status == .paused })
    #expect(library.isPaused)
    // Coming back to the app wakes the queue; paused songs stay paused (#947).
    library.wake()
    #expect(library.items.allSatisfy { $0.status == .paused })
    // Still paused, and still grouped, when the app opens again.
    let reopened = MusicDownloadLibrary(root: root)
    #expect(reopened.items.allSatisfy { $0.status == .paused })
    #expect(reopened.collections.map(\.id) == [playlist.id, album.id])

    // Removing the album keeps the song the playlist shares.
    library.remove(collection: album.id)
    #expect(Set(library.items.map(\.id)) == [songs[0].id, songs[2].id])
    #expect(library.collections.map(\.id) == [playlist.id])
    library.resumeAll()
    #expect(!library.isPaused)
    library.remove(library.items.map(\.id))
    #expect(library.collections.isEmpty)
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

@MainActor @Test func cachedEpisodePickerKeepsLinesAndExcludesUnfinishedDownloads() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    func item(_ id: String, videoID: String, episodeID: String, name: String, flag: String,
              status: DownloadItem.Status) -> DownloadItem {
        let episode = Episode(id: episodeID, name: name, address: "https://example.com/\(id).mp4", flag: flag)
        return DownloadItem(id: id, title: "Show", episode: name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: videoID, episode: episode), created: Date(),
                            status: status, media: status == .completed ? "media.mp4" : nil)
    }
    let downloads = [
        item("episode-1", videoID: "show", episodeID: "1", name: "Episode 1", flag: "Main", status: .completed),
        item("episode-2-main", videoID: "show", episodeID: "2", name: "Episode 2", flag: "Main", status: .completed),
        item("episode-2-alt", videoID: "show", episodeID: "2", name: "Episode 2", flag: "Alternate", status: .completed),
        item("episode-3", videoID: "show", episodeID: "3", name: "Episode 3", flag: "Main", status: .completed),
        item("episode-4", videoID: "show", episodeID: "4", name: "Episode 4", flag: "Main", status: .paused),
        item("other-show", videoID: "other", episodeID: "1", name: "Episode 1", flag: "Main", status: .completed),
    ]
    for download in downloads where download.status == .completed {
        let folder = root.appending(path: download.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("mp4".utf8).write(to: folder.appending(path: "media.mp4"))
    }
    try JSONEncoder().encode(downloads).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)

    let episodes = library.completedEpisodes(inShowOf: URL(string: "tvbox-download://episode-2-main")!)
    #expect(Set(episodes.map(\.id)) == ["episode-1", "episode-2-main", "episode-2-alt", "episode-3"])
    #expect(Set(episodes.filter { $0.source.episodeID == "2" }.map(\.source.flag)) == ["Main", "Alternate"])
    #expect(episodes.allSatisfy { $0.status == .completed })
    #expect(library.completedEpisodes(inShowOf: URL(string: "https://example.com/video")!).isEmpty)
}

@MainActor @Test func downloadsAtATimeCanBeChanged() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    #expect(library.simultaneous == 2)
    library.simultaneous = 3
    #expect(library.simultaneous == 3)
    #expect(defaults.integer(forKey: "downloadsSimultaneous") == 3)
    library.simultaneous = 9
    #expect(library.simultaneous == 4)
    #expect(defaults.integer(forKey: "downloadsSimultaneous") == 4)
    #expect(DownloadLibrary(root: root, defaults: defaults).simultaneous == 4)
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

/// #10483: a cached HLS song whose segments are packed MP3 merges into one media.mp3; packed AAC
/// and encrypted lists stay as they are.
@Test func packedMP3HLSSongMergesIntoOneFile() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "packed-mp3-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func cached(_ name: String, head: [UInt8], key: Bool = false) throws -> URL {
        let folder = root.appending(path: name)
        try FileManager.default.createDirectory(at: folder.appending(path: "parts"), withIntermediateDirectories: true)
        let first = Data(head + [1, 2, 3]), second = Data(head + [4, 5])
        try first.write(to: folder.appending(path: "parts/00000.ts"))
        try second.write(to: folder.appending(path: "parts/00001.ts"))
        let keyLine = key ? "#EXT-X-KEY:METHOD=AES-128,URI=\"parts/key-0.key\"\n" : ""
        try Data("#EXTM3U\n\(keyLine)#EXTINF:5,\nparts/00000.ts\n#EXTINF:5,\nparts/00001.ts\n#EXT-X-ENDLIST\n".utf8)
            .write(to: folder.appending(path: "index.m3u8"))
        return folder
    }
    let mp3 = try cached("mp3", head: [0xFF, 0xFB, 0x90])
    #expect(MusicDownloadLibrary.mergedPackedMP3(in: mp3) == "media.mp3")
    #expect(try Data(contentsOf: mp3.appending(path: "media.mp3")) == Data([0xFF, 0xFB, 0x90, 1, 2, 3, 0xFF, 0xFB, 0x90, 4, 5]))
    // The playlist stays until the list names the new file.
    #expect(FileManager.default.fileExists(atPath: mp3.appending(path: "index.m3u8").path))
    MusicDownloadLibrary.dropPlaylist(in: mp3)
    #expect(!FileManager.default.fileExists(atPath: mp3.appending(path: "index.m3u8").path))
    #expect(!FileManager.default.fileExists(atPath: mp3.appending(path: "parts").path))
    // Both kinds may start with the ID3 tag HLS keeps the time in.
    let tag: [UInt8] = [0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 2, 9, 9]
    #expect(MusicDownloadLibrary.mergedPackedMP3(in: try cached("tagged-mp3", head: tag + [0xFF, 0xFB, 0x90])) == "media.mp3")
    #expect(MusicDownloadLibrary.mergedPackedMP3(in: try cached("tagged-aac", head: tag + [0xFF, 0xF1, 0x50])) == nil)
    let aac = try cached("aac", head: [0xFF, 0xF1, 0x50])
    #expect(MusicDownloadLibrary.mergedPackedMP3(in: aac) == nil)
    let encrypted = try cached("encrypted", head: [0xFF, 0xFB, 0x90], key: true)
    #expect(MusicDownloadLibrary.mergedPackedMP3(in: encrypted) == nil)
}


/// Copies of one recording go but for the largest; songs that only share a name stay (#8875).
@MainActor @Test func removingDuplicateSongsKeepsDifferentSongsOfTheSameName() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "music-duplicates-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func song(_ id: String, _ title: String, _ artists: [String], _ duration: Double?, _ size: Int) throws -> MusicDownload {
        var track = MusicTrack(platform: .qq, songID: id, title: title, artists: artists)
        track.duration = duration
        let item = MusicDownload(track: track, created: Date(), status: .completed, media: "audio.flac")
        let folder = root.appending(path: item.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: folder.appending(path: "audio.flac"))
        return item
    }
    let items = [
        try song("copy1", "Hello", ["A", "B"], 200, 10), try song("copy2", "HELLO", ["B", "A"], 201, 10),
        try song("intro1", "Intro", ["A"], 60, 10), try song("intro2", "Intro", ["A"], 95, 10),
        try song("nobody1", "Track 1", [], 100, 10), try song("nobody2", "Track 1", [], 100, 10),
        try song("unknown1", "Night", ["A"], nil, 10), try song("unknown2", "Night", ["A"], nil, 10),
    ]
    try JSONEncoder().encode(items).write(to: root.appending(path: "music-downloads.json"))
    let library = MusicDownloadLibrary(root: root)
    #expect(library.completed.count == items.count)
    // The player stops a song the listener removed (#9913), not one of which another copy is kept.
    nonisolated(unsafe) var removed: [String] = []
    let observer = NotificationCenter.default.addObserver(forName: MusicDownloadLibrary.removedNotification, object: library, queue: nil) {
        removed += $0.userInfo?[MusicDownloadLibrary.removedIDsKey] as? [String] ?? []
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    #expect(library.removeDuplicates() == 1)
    let left = Set(library.items.map(\.id))
    #expect(left.isSuperset(of: items.dropFirst(2).map(\.id)))
    #expect(library.duplicateIDs.isEmpty)
    #expect(removed.isEmpty)
    library.remove([items[2].id])
    #expect(removed == [items[2].id])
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

@MainActor @Test func startingADownloadIsAnnounced() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)
    var starts = 0
    library.onStart = { starts += 1 }
    library.resolver = { _ in try await Task.sleep(for: .seconds(60)); throw CancellationError() }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "1", name: "第 1 集", address: "https://example.com/1.mp4", flag: "line")
    let item = library.download(DownloadSource(site: site, videoID: "v", episode: episode), title: "Show", poster: nil)
    #expect(starts == 1)
    #expect(library.item(id: item.id)?.status == .downloading)
    library.pause(item.id)
    library.resume(item.id)
    #expect(starts == 2)
    library.pause(item.id)
}

/// #2363: a saved episode named like its show reads once, as it does online.
@Test func savedEpisodeTitleShowsADuplicatedNameOnce() throws {
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    func item(_ title: String, _ episode: String) -> DownloadItem {
        let line = Episode(id: "1", name: episode, address: "https://example.com/1.mp4", flag: "line")
        return DownloadItem(id: "e1", title: title, episode: episode, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: line), created: Date(), status: .completed, media: "media.mp4")
    }
    #expect(item("第1集", " 第1集").displayName == "第1集")
    #expect(item("Show", "第 2 集").displayName == "Show · 第 2 集")
    #expect(item("Movie", "").displayName == "Movie")
}

/// #960/#7949: a saved episode plays under the history entry it has online, so its progress and Continue Watching are the
/// same either way. Once its source leaves the subscription, it keeps a stable offline-only entry.
@MainActor @Test func savedEpisodesShareTheirOnlineHistoryEntry() throws {
    let origin = try #require(URL(string: "https://example.org/tv.json"))
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let subscription = Subscription(origin: origin, importedAt: Date(), sites: [site], lives: [], raw: [:])
    let episode = Episode(id: "2", name: "第 2 集", address: "https://example.com/2.mp4", flag: "line")
    let poster = URL(string: "https://example.com/p.jpg")
    let item = DownloadItem(id: "e2", title: "Show", episode: episode.name, poster: poster, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mp4")
    let online = PlaybackHistoryContext(origin: origin, site: site, video: Video(id: "v", name: "Show", poster: poster), episode: episode)
    let saved = try #require(item.historyContext(in: subscription))
    #expect(saved.id == online.id)
    #expect(saved.episode(in: [episode]) == episode)
    #expect(saved.videoName == "Show" && saved.poster == poster && saved.sourceName == "S")
    let entry = PlaybackHistoryEntry(context: online, position: 600, duration: 1500, updatedAt: Date())
    #expect(entry.resumePosition(for: item.source.episode) == 600)
    let offline = try #require(item.historyContext(in: Subscription(origin: origin, importedAt: Date(), sites: [], lives: [], raw: [:])))
    #expect(offline.origin.scheme == "tvbox-offline")
    #expect(offline.id == item.offlineHistoryContext.id)
    #expect(offline.videoName == "Show")
    #expect(item.historyContext(in: nil)?.id == item.offlineHistoryContext.id)
    let channel = DownloadLibrary.shared.channel(for: item, context: offline, resumePosition: 600)
    #expect(channel.url.scheme == DownloadLibrary.scheme)
    #expect(channel.url.host() == "e2")
    #expect(channel.historyContext?.id == offline.id)
    #expect(channel.resumePosition == 600)
}

@MainActor @Test func cachedEpisodeCanBeFoundFromItsOnlineHistoryAfterItsSourceDisappears() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let origin = URL(string: "https://example.org/tv.json")!
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let episode = Episode(id: "2", name: "第 2 集", address: "https://example.com/2.mp4", flag: "line")
    let item = DownloadItem(id: "e2", title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(),
                            status: .completed, media: "media.mp4")
    try FileManager.default.createDirectory(at: root.appending(path: "e2"), withIntermediateDirectories: true)
    try Data().write(to: root.appending(path: "e2").appending(path: "media.mp4"))
    try JSONEncoder().encode([item]).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root)
    let onlineContext = PlaybackHistoryContext(origin: origin, site: site, video: Video(id: "v", name: "Show"), episode: episode)
    let cached = try #require(library.completedItem(for: onlineContext))
    #expect(cached.id == item.id)
    let channel = library.channel(for: cached, context: cached.offlineHistoryContext, resumePosition: 600)
    #expect(channel.url.scheme == DownloadLibrary.scheme)
    #expect(channel.url.host() == item.id)
    #expect(channel.resumePosition == 600)
}

/// #4484: a cached show's Play goes on from the episode watched last, or the one after it once that is finished, as
/// Continue does online; a saved episode resumes where it stopped unless it was finished or barely started.
@Test func cachedShowPlayGoesOnFromTheEpisodeWatchedLast() {
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let items = (1...3).map { number in
        let episode = Episode(id: "\(number)", name: "第 \(number) 集", address: "https://example.com/\(number).mp4", flag: "line")
        return DownloadItem(id: "e\(number)", title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .completed, media: "media.mp4")
    }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ position: Double, _ minutes: Double) -> DownloadWatchProgress {
        DownloadWatchProgress(position: position, duration: 1500, updatedAt: start.addingTimeInterval(minutes * 60))
    }
    func next(_ progress: [String: DownloadWatchProgress]) -> String? {
        DownloadItem.continuation(in: items) { progress[$0.id] }?.id
    }
    #expect(next([:]) == nil)
    // The one watched last, not the furthest along or the first.
    #expect(next(["e1": at(1500, 0), "e2": at(300, 10), "e3": at(900, 5)]) == "e2")
    // Finished: the next one saved.
    #expect(next(["e1": at(1500, 10), "e2": at(300, 5)]) == "e2")
    #expect(next(["e1": at(1499.5, 10)]) == "e2")
    // The last one finished: Play starts over from the first.
    #expect(next(["e2": at(300, 0), "e3": at(1500, 10)]) == nil)
    #expect(at(600, 0).resumePosition == 600)
    #expect(at(1499.5, 0).resumePosition == nil)
    #expect(at(0.5, 0).resumePosition == nil)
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

@MainActor @Test func downloadLibraryPartitionsAndIndexesStayInSyncAcrossMutationsAndMeasure() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let ep1 = Episode(id: "1", name: "第 1 集", address: "https://example.com/1.mp4", flag: "line")
    let ep2 = Episode(id: "2", name: "第 2 集", address: "https://example.com/2.mp4", flag: "line")
    let ep3 = Episode(id: "3", name: "第 3 集", address: "https://example.com/3.mp4", flag: "line")
    let saved = [ep1, ep2].enumerated().map { idx, ep in
        DownloadItem(id: "c\(idx + 1)", title: "Show", episode: ep.name, poster: nil, posterHeaders: [:],
                     source: DownloadSource(site: site, videoID: "v", episode: ep), created: Date(),
                     status: .completed, media: "media.mp4")
    }
    for item in saved {
        let dir = root.appending(path: item.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 4096).write(to: dir.appending(path: "media.mp4"))
    }
    try JSONEncoder().encode(saved).write(to: root.appending(path: "downloads.json"))
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let library = DownloadLibrary(root: root, defaults: defaults)

    #expect(!library.isEmpty)
    #expect(library.completedItems.map(\.id) == ["c1", "c2"])
    #expect(library.pendingItems.isEmpty)
    #expect(library.item(id: "c1")?.id == "c1")
    #expect(library.item(for: DownloadSource(site: site, videoID: "v", episode: ep2))?.id == "c2")

    // Adding, pausing, resuming, and prioritizing pending items keeps buckets and O(1) lookups accurate.
    let queued = library.download(DownloadSource(site: site, videoID: "v", episode: ep3), title: "Show", poster: nil)
    #expect(library.pendingItems.map(\.id) == [queued.id])
    #expect(library.completedItems.map(\.id) == ["c1", "c2"])
    #expect(library.item(id: queued.id)?.status == .queued)
    #expect(library.item(for: DownloadSource(site: site, videoID: "v", episode: ep3))?.id == queued.id)
    library.pause(queued.id)
    #expect(library.item(id: queued.id)?.status == .paused)
    library.resume(queued.id)
    #expect(library.item(id: queued.id)?.status == .queued)

    // measure() forgets missing completed files and updates sizes/usage without touching valid items.
    try FileManager.default.removeItem(at: root.appending(path: "c1/media.mp4"))
    await library.measure()
    #expect(library.completedItems.map(\.id) == ["c2"])
    #expect(library.item(id: "c1") == nil)
    #expect(library.item(for: DownloadSource(site: site, videoID: "v", episode: ep1)) == nil)
    #expect((library.item(id: "c2")?.size ?? 0) > 0)
    #expect(library.usage.downloads > 0)

    library.remove(["c2", queued.id])
    #expect(library.isEmpty)
    #expect(library.completedItems.isEmpty)
    #expect(library.pendingItems.isEmpty)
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

/// #6438: a new download takes the quality playback would pick; one that has begun keeps its own, whatever is picked since.
@MainActor @Test func downloadsFollowThePickedQualityAndKeepIt() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "downloads-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let suite = "downloadQuality." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = Site(key: "s", name: "S", type: 3, api: "csp_Test", raw: [:])
    let items = [DownloadItem.Kind?.none, .file].enumerated().map { index, kind in
        let episode = Episode(id: "\(index)", name: "\(index)", address: "https://example.com/\(index).mp4", flag: "line")
        return DownloadItem(id: "q\(index)", title: "Show", episode: episode.name, poster: nil, posterHeaders: [:],
                            source: DownloadSource(site: site, videoID: "v", episode: episode), created: Date(), status: .paused, kind: kind)
    }
    try JSONEncoder().encode(items).write(to: root.appending(path: "downloads.json"))
    let library = DownloadLibrary(root: root, defaults: defaults)
    let plan = PlaybackPlan(choices: [PlaybackChoice(id: 0, name: "4K", address: "a"), PlaybackChoice(id: 1, name: "1080P", address: "b")],
                            headers: [:], group: "", requiresWebDetection: false)
    RememberedQuality.remember("1080P", for: "s", defaults: defaults)
    #expect(library.quality(for: items[0], in: plan)?.name == "1080P")
    RememberedQuality.remember("4K", for: "s", defaults: defaults)
    #expect(library.quality(for: items[0], in: plan)?.name == "1080P")
    // Begun before the choice was kept: the source's first, as it was then.
    RememberedQuality.remember("1080P", for: "s", defaults: defaults)
    #expect(library.quality(for: items[1], in: plan)?.name == "4K")
    // Kept across launches.
    #expect(DownloadLibrary(root: root, defaults: defaults).items.first { $0.id == "q0" }?.choice == "1080P")
}

@Test func cachedSongsSearchAndSort() {
    // #10257 / #10256: Cached Songs could neither be searched nor reordered.
    func download(_ title: String, _ artist: String, _ album: String?, _ day: Double) -> MusicDownload {
        var track = MusicTrack(platform: .qq, songID: title, title: title, artists: [artist])
        track.album = album
        var item = MusicDownload(track: track, created: Date(timeIntervalSince1970: day))
        item.finished = Date(timeIntervalSince1970: day)
        return item
    }
    let downloads = [download("别想他", "高进", nil, 30), download("Alpha", "Zed", "First", 10), download("Beta", "Ann", nil, 20)]
    #expect(MusicDownloadSort.recentlySaved.applied(to: downloads).map(\.track.title) == ["别想他", "Beta", "Alpha"])
    #expect(Array(MusicDownloadSort.title.applied(to: downloads).map(\.track.title).prefix(2)) == ["Alpha", "Beta"])
    #expect(Array(MusicDownloadSort.artist.applied(to: downloads).map(\.track.title).prefix(2)) == ["Beta", "Alpha"])
    #expect(MusicDownloadSort.recentlySaved.applied(to: downloads, query: "高进").map(\.track.title) == ["别想他"])
    #expect(MusicDownloadSort.recentlySaved.applied(to: downloads, query: "first").map(\.track.title) == ["Alpha"])
    #expect(MusicDownloadSort.recentlySaved.applied(to: downloads, query: "nothing").isEmpty)
}

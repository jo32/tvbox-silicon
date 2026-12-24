import Foundation
import Testing
@testable import TVCore

/// The local music index over generated tone files (Fixtures/localmusic): tags from MP3 (ID3), FLAC (Vorbis comments)
/// and M4A (iTunes), a file with none, an .lrc beside a song and a folder cover.
@Suite(.serialized) struct MusicLocalLibraryTests {
    /// A copy of the fixture folder and a library on its own file.
    static func library() throws -> (MusicLocalLibrary, URL, URL) {
        let fixtures = try #require(Bundle.module.url(forResource: "localmusic", withExtension: nil, subdirectory: "Fixtures"))
        let scratch = FileManager.default.temporaryDirectory.appending(path: "music-local-\(UUID().uuidString)")
        let folder = scratch.appending(path: "Music")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtures, to: folder)
        let database = try #require(MusicOwnLibraries.open(scratch.appending(path: "MusicLibrary.sqlite")))
        return (MusicLocalLibrary(database: database), folder, scratch)
    }

    @Test func namesWithoutTags() {
        #expect(MusicLocalNames.guess(fileName: "07 Nameless Artist - Bare Tone.mp3", folder: "Loose")
                == .init(title: "Bare Tone", artist: "Nameless Artist", album: "Loose", track: 7))
        #expect(MusicLocalNames.guess(fileName: "03. 晴天.flac", folder: "叶惠美") == .init(title: "晴天", artist: nil, album: "叶惠美", track: 3))
        #expect(MusicLocalNames.guess(fileName: "1999.mp3", folder: "") == .init(title: "1999", artist: nil, album: nil, track: nil))
        #expect(MusicLocalNames.guess(fileName: "Song.m4a", folder: "").title == "Song")
    }

    @Test func tagKeysInEveryFormat() {
        #expect(MusicLocalTags.field(commonKey: nil, identifier: "id3/TPE2") == .albumArtist)
        #expect(MusicLocalTags.field(commonKey: nil, identifier: "itsk/aART") == .albumArtist)
        #expect(MusicLocalTags.field(commonKey: nil, identifier: "itsk/%A9lyr") == .lyrics)
        #expect(MusicLocalTags.field(commonKey: nil, identifier: "id3/USLT") == .lyrics)
        #expect(MusicLocalTags.field(commonKey: nil, identifier: "org.xiph.vorbis-comment/TRACKNUMBER") == .track)
        #expect(MusicLocalTags.field(commonKey: "title", identifier: "id3/TIT2") == .title)
        #expect(MusicLocalTags.number("3/12") == 3)
        #expect(MusicLocalTags.number("2021-05-01") == 2021)
        #expect(MusicLocalTags.number("") == nil)
    }

    @Test func indexesTagsLyricsAndCovers() async throws {
        let (library, folder, scratch) = try Self.library()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let added = try library.add(folder)
        await library.scan([added.id])
        let songs = library.songs()
        #expect(songs.count == 4)
        let opening = try #require(songs.first { $0.title == "Opening Tone" })
        #expect(opening.artists == ["Tone Band"])
        #expect(opening.album == "First Album")
        #expect(opening.year == 2022)
        #expect(opening.artwork != nil)
        #expect((opening.duration ?? 0) > 1.5)
        // FLAC's Vorbis comments.
        let second = try #require(songs.first { $0.title == "Second Tone" })
        #expect(second.artists == ["Tone Band"])
        // No tags: the name says it.
        let bare = try #require(songs.first { $0.title == "Bare Tone" })
        #expect(bare.artists == ["Nameless Artist"])
        #expect(bare.album == "Loose")

        let album = try #require(library.albums().first { $0.title == "First Album" })
        #expect(album.trackCount == 2 && album.subtitle == "Tone Band" && album.platform == .local)
        let tracks = try await MusicLocalCatalog(library: library).tracks(of: album)
        #expect(tracks.map(\.title) == ["Opening Tone", "Second Tone"])
        #expect(library.artists().map(\.name).contains("Tone Band"))
        #expect(library.songs(matching: "lyric").map(\.title) == ["Lyric Tone"])
        #expect(library.songs(matching: "100%").isEmpty)

        // An .lrc beside the song, and lyrics inside the file.
        let secondID = try #require(second.ids[.local])
        let openingID = try #require(opening.ids[.local])
        let beside = try #require(await library.lyrics(id: secondID))
        #expect(beside.lines.first?.text == "Beside the file")
        let lyric = try #require(songs.first { $0.title == "Lyric Tone" })
        let lyricID = try #require(lyric.ids[.local])
        let embedded = try #require(await library.lyrics(id: lyricID))
        #expect(embedded.lines.map(\.text).contains("Embedded line one"))
        // The cover inside the MP3, and the folder's cover.png for the FLAC beside it.
        let openingArt = await library.artworkData(id: openingID)
        let secondArt = await library.artworkData(id: secondID)
        #expect(openingArt != nil)
        #expect(secondArt != nil)

        // It plays from the file, labelled by what the decoder says.
        let selection = try await library.selection(for: second, id: secondID)
        #expect(selection.stream.url.isFileURL)
        #expect(selection.probe.format.codec == .flac)
        #expect(selection.candidate.platform == .local)
    }

    @Test func rescanReadsOnlyWhatChanged() async throws {
        let (library, folder, scratch) = try Self.library()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let added = try library.add(folder)
        await library.scan([added.id])
        let seen = ProgressLog()
        await library.scan([added.id]) { seen.last = $0 }
        #expect(seen.last?.read == 0)
        #expect(seen.last?.found == 4)
        try FileManager.default.removeItem(at: folder.appending(path: "Loose/Lyric Tone.m4a"))
        await library.scan([added.id])
        #expect(library.songs().count == 3)
        #expect(library.folder(added.id)?.songs == 3)
        library.remove(added.id)
        #expect(library.songs().isEmpty)
    }

    @Test func coverAddedAfterFirstScanIsPickedUpOnRescan() async throws {
        let (library, folder, scratch) = try Self.library()
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Scan once with no folder cover: the FLAC, which has no embedded artwork, is coverless.
        let albumFolder = folder.appending(path: "Tone Band/First Album")
        let cover = try Data(contentsOf: albumFolder.appending(path: "cover.png"))
        try FileManager.default.removeItem(at: albumFolder.appending(path: "cover.png"))
        let added = try library.add(folder)
        await library.scan([added.id])
        let before = try #require(library.songs().first { $0.title == "Second Tone" })
        #expect(before.artwork == nil)
        // The cover arrives later; no audio file changes. A rescan must still pick it up,
        // reading only the songs that were coverless.
        try cover.write(to: albumFolder.appending(path: "cover.jpg"))
        let seen = ProgressLog()
        await library.scan([added.id]) { seen.last = $0 }
        #expect(seen.last?.read == 1)
        let after = try #require(library.songs().first { $0.title == "Second Tone" })
        #expect(after.artwork != nil)
        let secondID = try #require(after.ids[.local])
        #expect(await library.artworkData(id: secondID) != nil)
    }

    /// A folder added while a scan is running is indexed by a run of its own after it, not dropped: asking during
    /// a scan used to wait for it and return, so the new folder's songs never appeared until a manual Rescan.
    @Test(arguments: [true, false]) func folderAddedDuringAScanIsIndexedAfterIt(named: Bool) async throws {
        let (library, folder, scratch) = try Self.library()
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Enough copies that the first scan is still running when the second folder is added and asked for.
        let big = scratch.appending(path: "Big")
        for index in 0..<40 {
            let copy = big.appending(path: "Copy \(index)")
            try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: folder, to: copy)
        }
        let first = try library.add(big)
        let running = Task { await library.scan(named ? [first.id] : nil) }
        while !library.isScanning { await Task.yield() }
        let added = try library.add(folder)
        await library.scan([added.id])
        await running.value
        #expect(library.songs().count == 40 * 4 + 4)
    }

    /// `TVBOX_MUSIC_SCAN_BENCH=10000 swift test --filter MusicLocalLibraryTests/largeLibrary`: indexes that many files
    /// (copies of the fixtures) and prints the time and the process's peak memory footprint.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TVBOX_MUSIC_SCAN_BENCH"] != nil))
    func largeLibrary() async throws {
        let count = Int(ProcessInfo.processInfo.environment["TVBOX_MUSIC_SCAN_BENCH"] ?? "") ?? 10_000
        let (library, folder, scratch) = try Self.library()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sources = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { MusicLocalLibrary.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        let big = scratch.appending(path: "Big")
        for index in 0..<count {
            let source = sources[index % sources.count]
            let target = big.appending(path: "Artist \(index / 200)/Album \(index / 12)/\(index) \((source as NSString).lastPathComponent)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: folder.appending(path: source), to: target)
        }
        let added = try library.add(big)
        let before = MemoryFootprint.current()
        let peak = MemoryFootprint.Peak()
        let started = Date()
        let sampler = Task.detached { while !Task.isCancelled { peak.sample(); try? await Task.sleep(for: .milliseconds(50)) } }
        await library.scan([added.id]) { _ in peak.sample() }
        sampler.cancel()
        let seconds = Date().timeIntervalSince(started)
        let rescanStart = Date()
        await library.scan([added.id])
        let rescan = Date().timeIntervalSince(rescanStart)
        let songs = library.songs()
        print(String(format: "BENCH local index: %d files in %.1f s (rescan %.2f s); footprint before %.1f MB, peak %.1f MB, after %.1f MB; songs list %d",
                     count, seconds, rescan, before, peak.value, MemoryFootprint.current(), songs.count))
        #expect(songs.count == count)
    }
}

final class ProgressLog: @unchecked Sendable { var last: MusicLocalScanProgress? }

/// The process's physical footprint, as Xcode's memory gauge shows it.
enum MemoryFootprint {
    static func current() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var top = 0.0
        func sample() { let now = MemoryFootprint.current(); lock.withLock { top = max(top, now) } }
        var value: Double { lock.withLock { top } }
    }
}

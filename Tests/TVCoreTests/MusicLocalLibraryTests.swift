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

}

final class ProgressLog: @unchecked Sendable { var last: MusicLocalScanProgress? }

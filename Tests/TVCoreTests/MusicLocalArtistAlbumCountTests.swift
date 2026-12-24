import Foundation
import Testing
@testable import TVCore

@Test func localArtistAlbumCountsAgreeWithTheIndexedAlbumIdentity() throws {
    // Isolated metadata index: no folders scanned, files opened for media, or account data.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("artist-count-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let database = try #require(MusicOwnLibraries.open(scratch.appendingPathComponent("fixture.sqlite")))
    let library = MusicLocalLibrary(database: database)
    func entry(_ path: String, artist: String, albumArtist: String, album: String) -> MusicLocalEntry {
        MusicLocalEntry(path: path, size: 0, modified: 0, title: path, artist: artist, album: album,
                        albumArtist: albumArtist, track: nil, disc: nil, year: nil, duration: nil,
                        codec: "", artwork: false, lyrics: false)
    }
    try database.write { db in
        for row in [
            entry("one", artist: "Fixture", albumArtist: "Fixture", album: "Collection"),
            entry("two", artist: "Fixture", albumArtist: "Fixture", album: "Collection"),
            entry("three", artist: "Fixture", albumArtist: "Guest", album: "Collection"),
            entry("four", artist: "Fixture", albumArtist: "Fixture", album: ""),
            entry("other-collection", artist: "Fixture", albumArtist: "Other", album: "Collection"),
            entry("five", artist: "Loose", albumArtist: "Loose", album: ""),
            entry("six", artist: "Loose", albumArtist: "Loose", album: ""),
            entry("seven", artist: "", albumArtist: "", album: ""),
        ] { try row.insert(db, folder: "fixture") }
    }

    let artists = library.artists()
    #expect(artists.map(\.name) == ["Fixture", "Loose", ""])
    #expect(artists.map(\.songs) == [5, 2, 1])
    #expect(artists.map(\.albums) == [3, 0, 0])
    #expect(library.artists(matching: "fix").map(\.albums) == [3])
    #expect(library.artists(matching: "100%").isEmpty)
    #expect(library.albums().count == 3)
    #expect(library.albums().map(\.title) == ["Collection", "Collection", "Collection"])
    #expect(library.tracks(artist: "Fixture").count == 5)
}

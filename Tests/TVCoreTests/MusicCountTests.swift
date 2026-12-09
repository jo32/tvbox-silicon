import Testing
@testable import TVCore

@Test func musicCountsUseTheSingularForOne() {
    #expect(MusicCount.songs(1, language: "en") == "1 song")
    #expect(MusicCount.songs(2, language: "en") == "2 songs")
    #expect(MusicCount.songs(0, language: "en") == "0 songs")
    #expect(MusicCount.playlists(1, language: "en") == "1 playlist")
    #expect(MusicCount.albums(1, language: "en") == "1 album")
    #expect(MusicCount.artists(1, language: "en") == "1 artist")
    #expect(MusicCount.artists(3, language: "en") == "3 artists")
    #expect(MusicCount.albumsAndPlaylists(1, language: "en") == "1 album or playlist")
    #expect(MusicCount.deleteSongs(1, language: "en") == "Delete 1 Song")
    #expect(MusicCount.deleteSongs(4, language: "en") == "Delete 4 Songs")
    for language in ["zh-Hans", "zh-Hant", "ja", "ko"] {
        #expect(MusicCount.songs(1, language: language).contains("1"))
        #expect(!MusicCount.songs(1, language: language).contains("song"))
    }
}

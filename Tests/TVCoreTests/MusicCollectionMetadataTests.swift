import Foundation
import Testing
@testable import TVCore

@Test func qqCollectionMetadataFallbacksKeepValidRows() throws {
    let input = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"req":{"data":{"body":{
      "item_album":[
        {"albumMID":"fixture-a","albumName":"Placeholder A","singer":"<em>Fixture</em>","song_num":2,"publish_date":"2020-01-02"},
        {"name":"Missing ID"},
        {"albummid":"","name":"Empty ID"},
        {"albummid":"missing-name"}
      ],
      "item_songlist":[
        {"dissid":"42","dissname":"Placeholder B","imgurl":"https://example.invalid/cover","song_count":3},
        {"dissname":"Missing ID"},
        {"dissid":"43"}
      ]
    }}}}
    """#.utf8))
    let albums = QQMusicCatalog.parseCollections(input, kind: .album)
    #expect(albums.map(\.collectionID) == ["fixture-a"])
    #expect(albums.first?.title == "Placeholder A")
    #expect(albums.first?.subtitle == "Fixture")
    #expect(albums.first?.year == "2020")
    #expect(albums.first?.trackCount == 2)

    let playlists = QQMusicCatalog.parseCollections(input, kind: .playlist)
    #expect(playlists.map(\.collectionID) == ["42"])
    #expect(playlists.first?.title == "Placeholder B")
    #expect(playlists.first?.trackCount == 3)
    #expect(playlists.first?.artwork?.absoluteString == "https://example.invalid/cover")
}

@Test func qqCollectionRowsIgnoreMalformedMetadataWithoutLosingValidNeighbors() throws {
    let input = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"req":{"data":{
        "songList":[
          {"songInfo":{"mid":"fixture-a","title":"Placeholder A"}},
          {"songInfo":{"title":"Missing ID"}},
          {"songInfo":{"mid":"fixture-b","name":"Placeholder B"}},
          {}
        ],
        "songlist":[
          {"mid":"fixture-a","title":"Placeholder A"},
          {"mid":"","title":"Empty ID"},
          {"mid":"fixture-b","name":"Placeholder B"}
        ]
    }}}
    """#.utf8))
    let (album, total) = QQMusicCatalog.parseAlbum(input)
    #expect(album.map(\.id) == ["qq:fixture-a", "qq:fixture-b"])
    #expect(total == 2)
    #expect(QQMusicCatalog.parsePlaylist(input).map(\.id) == ["qq:fixture-a", "qq:fixture-b"])
}

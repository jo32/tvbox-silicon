import Foundation
import Testing
@testable import TVCore

/// The reader accepts catalog identities, not just arbitrary titles. Incomplete rows
/// must not borrow metadata from the next complete row.
@Test func kuwoPlaylistMetadataSkipsIncompleteRows() throws {
    let metadata = try #require(JSONValue.parse(#"""
    {"musiclist":[
      {"name":"Missing ID"},
      {"id":"fixture-empty","name":" <em> </em> "},
      {"id":"fixture-kuwo","name":" <em>Sample &amp; Title</em> ","artist":" Sample A &amp; Sample B & ",
       "album":"<em>Test Album</em>","duration":42.5,"albumpic":"http://covers.example.invalid/albumcover/120/sample.jpg"},
      {"id":"fixture-second","name":"Second","artist":"","duration":0}
    ]}
    """#))
    let songs = MusicPlaylistReader.kuwoSongs(metadata)
    #expect(songs.map(\.title) == ["Sample & Title", "Second"])
    let first = try #require(songs.first)
    #expect(first.track?.ids[.kuwo] == "fixture-kuwo")
    #expect(first.artists == ["Sample A", "Sample B"])
    #expect(first.album == "Test Album")
    #expect(first.duration == 42.5)
    #expect(first.track?.artwork?.absoluteString == "https://covers.example.invalid/albumcover/500/sample.jpg")
    #expect(songs.last?.artists == [])
    #expect(songs.last?.duration == nil)
}

@Test func miguPlaylistMetadataRequiresBothIdentityFields() throws {
    let metadata = try #require(JSONValue.parse(#"""
    {"list":[
      {"contentId":"fixture-content","songName":"Missing copyright"},
      {"copyrightId":"fixture-copyright","songName":"Missing content"},
      {"contentId":"fixture-content","copyrightId":"fixture-copyright","songName":" Sample ",
       "artists":[{}],"singer":"Sample A / Sample B","length":"01:07",
       "albumImgs":[{"img":"https://covers.example.invalid/small.jpg"},{} ,{"img":"https://covers.example.invalid/large.jpg"}]},
      {"contentId":"fixture-second","copyrightId":"fixture-other","songName":"Second",
       "artists":[{"name":"Explicit Artist"}],"singer":"Ignored Fallback","length":"invalid"}
    ]}
    """#))
    let songs = MusicPlaylistReader.miguSongs(metadata)
    #expect(songs.map(\.title) == ["Sample", "Second"])
    let first = try #require(songs.first)
    #expect(first.track?.ids[.migu] == "fixture-content_fixture-copyright")
    #expect(first.artists == ["Sample A", "Sample B"])
    #expect(first.duration == 67)
    #expect(first.track?.artwork?.absoluteString == "https://covers.example.invalid/large.jpg")
    #expect(songs.last?.artists == ["Explicit Artist"])
    #expect(songs.last?.duration == nil)
}

@Test func qishuiPlaylistMetadataReadsBothTrackShapesOnly() throws {
    let metadata = try #require(JSONValue.parse(#"""
    {"media_resources":[
      {"type":"banner","entity":{"track":{"name":"Not a track"}}},
      {"type":"track","entity":{"track_wrapper":{"track":{"name":"Wrapped","artists":[{"name":"Sample Artist"}],
        "album":{"name":"Sample Album"},"duration":12500}}}},
      {"type":"track","entity":{"track":{"name":"Direct","duration":2000}}},
      {"type":"track","entity":{"track":{"name":""}}},
      {"type":"track","entity":{}}
    ]}
    """#))
    let songs = MusicPlaylistReader.qishuiSongs(metadata)
    #expect(songs.map(\.title) == ["Wrapped", "Direct"])
    #expect(songs.first?.artists == ["Sample Artist"])
    #expect(songs.first?.album == "Sample Album")
    #expect(songs.first?.duration == 12.5)
    #expect(songs.last?.duration == 2)
    #expect(songs.allSatisfy { $0.track == nil })
}

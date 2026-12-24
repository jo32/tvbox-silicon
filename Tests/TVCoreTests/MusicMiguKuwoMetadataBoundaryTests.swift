import Foundation
import Testing
@testable import TVCore

@Test func miguMetadataKeepsValidRowsAcrossMalformedGroups() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"code":"000000","songResultData":{"resultList":[
      [{"contentId":"content-a","copyrightId":"record-a","songName":"Example A",
        "singerList":[{},{"name":"Sample Artist"}],"duration":123,"img2":"https://example.invalid/a.png"},
       {"contentId":"content-b","copyrightId":"","name":"No identity"}],
      null,
      [{"contentId":"content-c","copyrightId":"record-c","name":"Example C","img1":"https://example.invalid/c.png"},
       {"contentId":"content-d","copyrightId":"record-d","name":""}]
    ]}}
    """#.utf8))
    let tracks = try MiguMusicCatalog.parse(json)
    #expect(tracks.map(\.title) == ["Example A", "Example C"])
    #expect(tracks.map(\.artists) == [["Sample Artist"], []])
    #expect(tracks.map(\.duration) == [123, nil])
    #expect(tracks.map { $0.artwork?.absoluteString } == ["https://example.invalid/a.png", "https://example.invalid/c.png"])
}

@Test func kuwoMetadataDropsMalformedRowsAndBlankArtistComponents() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"abslist":[{"MUSICRID":"MUSIC_a","NAME":"Example A","ARTIST":" Alpha &amp; &amp; Beta ","DURATION":"invalid"},
               {"MUSICRID":"MUSIC_","NAME":"No identity"},
               {"MUSICRID":"MUSIC_b","NAME":""},
               {"MUSICRID":"MUSIC_c","NAME":"Example C","DURATION":"120","web_albumpic_short":"no-path"},
               null]}
    """#.utf8))
    let tracks = try KuwoMusicCatalog.parse(json)
    #expect(tracks.map(\.title) == ["Example A", "Example C"])
    #expect(tracks.map(\.artists) == [["Alpha", "Beta"], []])
    #expect(tracks.map(\.duration) == [nil, 120])
    #expect(tracks.allSatisfy { $0.artwork == nil })
}

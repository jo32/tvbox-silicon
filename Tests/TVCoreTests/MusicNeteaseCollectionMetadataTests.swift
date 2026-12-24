import Foundation
import Testing
@testable import TVCore

@Test func neteaseCollectionMetadataRejectsEmptyIdentityAndTitle() throws {
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
    {"result":{"albums":[{"id":"","name":"Missing identity"},{"id":"   ","name":"Blank identity"},
                        {"id":101,"name":" "},{"id":102,"name":""},
                        {"id":103,"name":"Example Album","size":3,"artist":{"name":"Example Artist"}},
                        {"id":104,"name":"Next Album"}],
               "playlists":[{"id":"","name":"Missing identity"},{"id":"  ","name":"Blank identity"},
                           {"id":201,"name":""},{"id":202,"name":"\n"},
                           {"id":203,"name":"Example List","trackCount":2,"creator":{"nickname":"Example Creator"}},
                           {"id":204,"name":"Next List"}]}}
    """#.utf8))
    let albums = NeteaseMusicCatalog.parseCollections(json, kind: .album)
    #expect(albums.map(\.collectionID) == ["103", "104"])
    #expect(albums.map(\.title) == ["Example Album", "Next Album"])
    #expect(albums.first?.subtitle == "Example Artist")
    #expect(albums.first?.trackCount == 3)
    let playlists = NeteaseMusicCatalog.parseCollections(json, kind: .playlist)
    #expect(playlists.map(\.collectionID) == ["203", "204"])
    #expect(playlists.map(\.title) == ["Example List", "Next List"])
    #expect(playlists.first?.subtitle == "Example Creator")
    #expect(playlists.first?.trackCount == 2)
}

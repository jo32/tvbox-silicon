import Foundation
import Testing
@testable import TVCore

private let songs = ["a", "b"].map { MusicTrack(platform: .qq, songID: $0, title: $0, artists: ["X"], duration: 200) }

@Test func queueKeepsItsPlaylistOrigin() throws {
    #expect(MusicQueue(tracks: songs, source: "Other").playlistOrigin == nil)
    let own = MusicQueue.shuffled(songs, source: "Mine", playlistID: "p1")
    #expect(own.playlistOrigin == .playlist("p1"))
    #expect(own.collection == nil)
    let restored = try JSONDecoder().decode(MusicQueue.self, from: JSONEncoder().encode(own))
    #expect(restored.playlistOrigin == .playlist("p1"))

    let list = MusicCollection(kind: .playlist, platform: .qq, collectionID: "1", title: "Chart")
    #expect(MusicQueue(tracks: songs, collection: list).playlistOrigin == .collection(list))
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "2", title: "Album")
    #expect(MusicQueue(tracks: songs, collection: album).playlistOrigin == nil)
}

@Test func queueSavedWithoutAPlaylistStillReads() throws {
    let data = try JSONEncoder().encode(MusicQueue(tracks: songs))
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["playlistID"] == nil)
    #expect(try JSONDecoder().decode(MusicQueue.self, from: data).playlistOrigin == nil)
}

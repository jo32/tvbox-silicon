import Foundation
import Testing
@testable import TVCore

private func song(_ id: String) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: id, artists: ["X"], duration: 200)
}

/// Up Next's Remove (#3329): only songs after the current one leave the queue.
@Test func removingAnUpcomingSongKeepsTheCurrentOne() {
    var queue = MusicQueue(tracks: [song("a"), song("b"), song("c"), song("d")], start: 1)
    let removed = queue.removeUpcoming(at: 2)
    #expect(removed)
    #expect(queue.tracks.map(\.title) == ["a", "b", "d"])
    #expect(queue.index == 1)
    // The current song, one already played and a position outside the queue stay.
    let current = queue.removeUpcoming(at: 1), played = queue.removeUpcoming(at: 0), outside = queue.removeUpcoming(at: 9)
    #expect(!current && !played && !outside)
    #expect(queue.tracks.count == 3)
}

/// Cached Songs' queue is known by a mark of its own, not by its name, which a playlist can share (#9913).
@Test func cachedSongsQueueIsKnownByItsMarkNotItsName() throws {
    let songs = [song("a"), song("b"), song("c")]
    let cached = MusicQueue.cachedSongs(songs, start: 1, source: "Cached Songs")
    #expect(cached.fromCachedSongs == true)
    #expect(cached.current?.title == "b")
    #expect(MusicQueue(tracks: songs, source: "Cached Songs").fromCachedSongs == nil)
    // Shuffled, put back in order, and saved for the next launch.
    let reordered = cached.reordered([song("b"), song("c"), song("a")], start: 0)
    #expect(reordered.fromCachedSongs == true)
    #expect(reordered.source == "Cached Songs")
    #expect(reordered.current?.title == "b")
    let reopened = try JSONDecoder().decode(MusicQueue.self, from: JSONEncoder().encode(reordered))
    #expect(reopened == reordered)
}

/// A search result added to a Cached Songs queue isn't one of its songs; a song the list holds already stays one.
@Test func songsAddedToCachedSongsAreNotItsOwn() throws {
    var queue = MusicQueue.cachedSongs([song("a"), song("b")], source: "Cached Songs")
    #expect(queue.playsCachedSong)
    queue.insertNext([song("found"), song("b")])
    queue.append([song("later")])
    #expect(queue.advance()?.title == "found")
    #expect(!queue.playsCachedSong)
    #expect(!queue.reordered(queue.tracks, start: queue.index).playsCachedSong)
    #expect(try !JSONDecoder().decode(MusicQueue.self, from: JSONEncoder().encode(queue)).playsCachedSong)
    #expect(queue.advance()?.title == "b")
    #expect(queue.playsCachedSong)
    #expect(queue.jump(to: queue.tracks.count - 1)?.title == "later")
    #expect(!queue.playsCachedSong)
    var album = MusicQueue(tracks: [song("a")], source: "Album")
    album.append([song("b")])
    #expect(!album.playsCachedSong && album.addedSongs == nil)
}

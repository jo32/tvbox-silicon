import Foundation
import Testing
@testable import TVCore

private func song(_ id: String) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: id, artists: ["X"], duration: 200)
}

private func songs(_ ids: String...) -> [MusicTrack] { ids.map(song) }

/// Up Next lists the whole queue (#7859): the songs played, the one playing and the ones to come, each at its place.
@Test func upNextRowsListTheWholeQueueWithEachSongsState() {
    let queue = MusicQueue(tracks: songs("a", "b", "c", "d"), start: 2)
    let rows = queue.upNextRows()
    #expect(rows.map(\.track.title) == ["a", "b", "c", "d"])
    #expect(rows.map(\.position) == [0, 1, 2, 3])
    #expect(rows.map(\.state) == [.heard, .heard, .current, .upcoming])
    #expect(rows.map(\.id) == rows.map(\.position))
    #expect(queue.upcomingCount == 1)
}

@Test func upNextRowsAtTheStartAndTheEndOfTheQueue() {
    let first = MusicQueue(tracks: songs("a", "b", "c"), start: 0)
    #expect(first.upNextRows().map(\.state) == [.current, .upcoming, .upcoming])
    #expect(first.upcomingCount == 2)
    // On the last song nothing is to come, but the played songs are still there to go back to.
    let last = MusicQueue(tracks: songs("a", "b", "c"), start: 2)
    #expect(last.upNextRows().map(\.state) == [.heard, .heard, .current])
    #expect(last.upcomingCount == 0)
}

/// A song played on its own lists nothing, so the panel still says nothing is up next; a listening source keeps its one chapter.
@Test func aLoneSongListsNothingUnlessAsked() {
    let lone = MusicQueue(tracks: songs("a"))
    #expect(lone.upNextRows().isEmpty)
    #expect(lone.upNextRows(listsLone: true).map(\.state) == [.current])
    #expect(lone.upcomingCount == 0)
    let empty = MusicQueue(tracks: [])
    #expect(empty.upNextRows().isEmpty && empty.upNextRows(listsLone: true).isEmpty)
    #expect(empty.rows().isEmpty && empty.upcomingCount == 0)
    #expect(empty.state(at: 0) == nil)
}

/// Without the played songs, the rows are the old list: only positions after the current one.
@Test func rowsWithoutTheHeardOnesMatchTheOldList() {
    let queue = MusicQueue(tracks: songs("a", "b", "c", "d", "e"), start: 1)
    let old = Array(queue.tracks.enumerated()).filter { $0.offset > queue.index }
    let rows = queue.rows(includingHeard: false)
    #expect(rows.map(\.position) == old.map(\.offset))
    #expect(rows.map(\.track) == old.map(\.element))
    #expect(rows.allSatisfy { $0.state == .upcoming })
    #expect(rows.count == queue.upcomingCount)
}

@Test func stateAtEachPlace() {
    let queue = MusicQueue(tracks: songs("a", "b", "c"), start: 1)
    #expect(queue.state(at: 0) == .heard)
    #expect(queue.state(at: 1) == .current)
    #expect(queue.state(at: 2) == .upcoming)
    #expect(queue.state(at: -1) == nil)
    #expect(queue.state(at: 3) == nil)
}

/// Tapping a played song goes back to it: its row's position is what `jump(to:)` takes, and the rows read again from there.
@Test func jumpingToAPlayedRowPlaysItAndTheRowsFollow() {
    var queue = MusicQueue(tracks: songs("a", "b", "c", "d"), start: 3)
    let played = queue.upNextRows().first { $0.track.title == "b" }
    #expect(played?.state == .heard)
    #expect(queue.jump(to: played?.position ?? -1)?.title == "b")
    #expect(queue.upNextRows().map(\.state) == [.heard, .current, .upcoming, .upcoming])
    #expect(queue.upcomingCount == 2)
    // Next and Previous move the states along; the songs and their order stay.
    queue.advance()
    #expect(queue.upNextRows().map(\.state) == [.heard, .heard, .current, .upcoming])
    queue.back(); queue.back()
    #expect(queue.upNextRows().map(\.state) == [.current, .upcoming, .upcoming, .upcoming])
    #expect(queue.tracks.map(\.title) == ["a", "b", "c", "d"])
}

/// A shuffled queue lists its songs in the order they play, not the album's: the rows only read the queue.
@Test func aShuffledQueueListsItsPlayingOrder() {
    let tracks = songs("a", "b", "c", "d", "e", "f")
    var queue = MusicQueue.shuffled(tracks, first: tracks[3])
    queue.advance(); queue.advance()
    let rows = queue.upNextRows()
    #expect(rows.map(\.track) == queue.tracks)
    #expect(rows.first?.track.title == "d")
    #expect(rows.map(\.state) == [.heard, .heard, .current, .upcoming, .upcoming, .upcoming])
    #expect(queue.upcomingCount == 3)
}

/// Removing a song still to come shifts the places after it; the played songs and the current one keep theirs.
@Test func removingAnUpcomingSongRenumbersTheRows() {
    var queue = MusicQueue(tracks: songs("a", "b", "c", "d"), start: 1)
    let removed = queue.removeUpcoming(at: 2)
    #expect(removed)
    let rows = queue.upNextRows()
    #expect(rows.map(\.track.title) == ["a", "b", "d"])
    #expect(rows.map(\.position) == [0, 1, 2])
    #expect(rows.map(\.state) == [.heard, .current, .upcoming])
    // A played row is listed, but still not the queue's to drop.
    let removedPlayed = queue.removeUpcoming(at: 0)
    #expect(!removedPlayed)
}

/// The same song queued twice gets a row for each place, told apart by position.
@Test func aSongQueuedTwiceHasTwoRows() {
    let queue = MusicQueue(tracks: songs("a", "b", "a"), start: 1)
    let rows = queue.upNextRows()
    #expect(Set(rows.map(\.id)).count == 3)
    #expect(rows.map(\.state) == [.heard, .current, .upcoming])
}

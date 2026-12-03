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

import Foundation
import Testing
@testable import TVCore

// Repeat Off, All and One (#3907): what plays when a song ends, and where Next and Previous go.

private func song(_ id: String) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: id, artists: ["X"], duration: 200)
}

private func queue(_ count: Int, at index: Int) -> MusicQueue {
    MusicQueue(tracks: (0..<count).map { song("s\($0)") }, start: index)
}

@Test func aSongEndingPlaysTheNextInEveryModeButRepeatOne() {
    let middle = queue(3, at: 1)
    #expect(middle.afterSongEnds(repeat: .off) == .play(2))
    #expect(middle.afterSongEnds(repeat: .all) == .play(2))
    #expect(middle.afterSongEnds(repeat: .one) == .replay)
}

@Test func theLastSongEndingStopsWrapsOrRepeatsByMode() {
    let last = queue(3, at: 2)
    #expect(last.afterSongEnds(repeat: .off) == .stop)
    #expect(last.afterSongEnds(repeat: .all) == .play(0))
    #expect(last.afterSongEnds(repeat: .one) == .replay)
}

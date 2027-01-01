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

@Test func aDecodedQueueClampsItsSavedIndex() throws {
    func decoded(_ index: Int, tracks: Int = 2) throws -> MusicQueue {
        var object = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(queue(tracks, at: 0))) as! [String: Any]
        object["index"] = index
        return try JSONDecoder().decode(
            MusicQueue.self, from: JSONSerialization.data(withJSONObject: object))
    }
    #expect(try decoded(1).index == 1)
    #expect(try decoded(99).index == 1)
    #expect(try decoded(-5).index == 0)
    // The crash this prevents: hasNext / insertNext add one to the index.
    let far = try decoded(Int.max)
    #expect(far.index == 1 && !far.hasNext && far.current != nil)
    #expect(try decoded(5, tracks: 0).index == 0)
    // Saves from before the optional fields existed still read.
    let old = try JSONDecoder().decode(MusicQueue.self, from: Data(#"{"tracks":[],"index":3}"#.utf8))
    #expect(old.index == 0 && old.source == nil && old.playlistID == nil)
}

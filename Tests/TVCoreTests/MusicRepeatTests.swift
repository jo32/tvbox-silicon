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

@Test func aSingleSongRepeatsWithRepeatAllOrOne() {
    let single = queue(1, at: 0)
    #expect(single.afterSongEnds(repeat: .off) == .stop)
    #expect(single.afterSongEnds(repeat: .all) == .replay)
    #expect(single.afterSongEnds(repeat: .one) == .replay)
    #expect(MusicQueue(tracks: []).afterSongEnds(repeat: .one) == .stop)
}

/// Repeat One doesn't hold Next back, as in Music: Next moves on, and only Repeat All wraps from the last song.
@Test func nextMovesOnInRepeatOneAndWrapsOnlyInRepeatAll() {
    #expect(queue(3, at: 0).nextIndex(repeat: .one) == 1)
    #expect(queue(3, at: 2).nextIndex(repeat: .one) == nil)
    #expect(queue(3, at: 2).nextIndex(repeat: .off) == nil)
    #expect(queue(3, at: 2).nextIndex(repeat: .all) == 0)
    #expect(queue(1, at: 0).nextIndex(repeat: .all) == nil)
}

@Test func previousGoesBackAndWrapsToTheLastOnlyInRepeatAll() {
    #expect(queue(3, at: 2).previousIndex(repeat: .one) == 1)
    #expect(queue(3, at: 0).previousIndex(repeat: .off) == nil)
    #expect(queue(3, at: 0).previousIndex(repeat: .one) == nil)
    #expect(queue(3, at: 0).previousIndex(repeat: .all) == 2)
    #expect(queue(1, at: 0).previousIndex(repeat: .all) == nil)
    // On the first song, Previous restarts it unless the whole queue repeats and it has only just begun.
    #expect(queue(3, at: 0).restartsOnPrevious(at: 1))
    #expect(!queue(3, at: 0).restartsOnPrevious(at: 1, repeat: .all))
    #expect(queue(3, at: 0).restartsOnPrevious(at: MusicQueue.restartThreshold + 1, repeat: .all))
    #expect(queue(3, at: 0).restartsOnPrevious(at: 1, repeat: .one))
}

/// Walking a queue the way the player does: Repeat All goes round, Repeat One stays on a song until Next.
@Test func playingThroughAQueueFollowsTheMode() {
    func walk(_ mode: MusicRepeatMode, ends: Int) -> [Int] {
        var playing = queue(3, at: 1), played = [1]
        for _ in 0..<ends {
            switch playing.afterSongEnds(repeat: mode) {
            case .replay: played.append(playing.index)
            case .play(let next): playing.jump(to: next); played.append(next)
            case .stop: return played
            }
        }
        return played
    }
    #expect(walk(.off, ends: 5) == [1, 2])
    #expect(walk(.all, ends: 5) == [1, 2, 0, 1, 2, 0])
    #expect(walk(.one, ends: 3) == [1, 1, 1, 1])
}

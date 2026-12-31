import Foundation
import Testing
@testable import TVCore

@Test func playbackEndDecisionPlaysTheNextFileThenTheNextEpisode() {
    // Auto-play Next picks the next file of a list first, then the video's next episode.
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: false) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextEpisode)
}

@Test func playbackEndDecisionRepeatsTheCurrentVideoAheadOfEverything() {
    // Repeat Current Video (#11402) wins over the next file, the next episode, a playlist's next entry and
    // leaving at the end, and needs no Auto-play Next.
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true,
                                 repeatCurrent: true) == .repeatCurrent)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: false, leavesAtEnd: true,
                                 repeatCurrent: true) == .repeatCurrent)
    // Off, the choice is as before.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: false,
                                 repeatCurrent: false) == .nextEpisode)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: false, leavesAtEnd: false) == .stay)
}

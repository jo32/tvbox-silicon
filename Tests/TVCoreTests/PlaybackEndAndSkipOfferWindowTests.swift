import Foundation
import Testing
@testable import TVCore

@Test func playbackEndDecisionPlaysTheNextFileThenTheNextEpisode() {
    // Auto-play Next picks the next file of a list first, then the video's next episode.
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: false) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextEpisode)
}

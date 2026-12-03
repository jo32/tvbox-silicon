import Foundation
import Testing
@testable import TVCore

struct PlaybackInterruptionTests {
    /// Issue #4216: a call or an alarm takes the sound away while the picture plays on. When the system
    /// allows it, the sound must come back — but only if the viewer was playing and did not pause meanwhile.
    @Test func soundComesBackWhenTheSystemAllowsIt() {
        var interruption = PlaybackInterruption()
        interruption.began(playing: true)
        #expect(interruption.ended(shouldResume: true))
        // The decision is one-shot: a second 'ended' (some systems post it twice) does nothing.
        #expect(!interruption.ended(shouldResume: true))
    }

    @Test func aVideoThatWasAlreadyPausedStaysPaused() {
        var interruption = PlaybackInterruption()
        interruption.began(playing: false)
        #expect(!interruption.ended(shouldResume: true))
    }

    @Test func aPauseByTheViewerOverridesTheInterruption() {
        var interruption = PlaybackInterruption()
        interruption.began(playing: true)
        interruption.viewerPaused()
        #expect(!interruption.ended(shouldResume: true))
    }

    @Test func aSystemThatDoesNotAllowResumeStaysSilent() {
        var interruption = PlaybackInterruption()
        interruption.began(playing: true)
        #expect(!interruption.ended(shouldResume: false))
    }
}

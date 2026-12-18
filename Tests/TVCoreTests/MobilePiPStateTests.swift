import Foundation
import Testing
import TVCore

@Suite("Mobile Picture in Picture state")
struct MobilePiPStateTests {
    @Test func automaticBackgroundPiPKeepsPlayerOpenAndReturnsOnAppActive() {
        var state = MobilePiPState()
        state.willStart()
        state.didStart()
        #expect(state.active)
        #expect(!state.startedManually)
        #expect(!state.floating)

        // Switching back to Yingxia via the home bar stops automatic PiP once.
        let first = state.shouldStopOnAppActive()
        #expect(first)
        let second = state.shouldStopOnAppActive()
        #expect(!second)

        state.didStop()
        #expect(!state.active)
        #expect(!state.stopping)
    }

    @Test func automaticPiPReturnButtonAlreadyStoppingDoesNotStopTwice() {
        var state = MobilePiPState()
        state.willStart()
        state.didStart()
        state.willStop()
        let shouldStop = state.shouldStopOnAppActive()
        #expect(!shouldStop)
        state.didStop()
        #expect(!state.active)
    }

    @Test func manualPiPFloatsOverAppAndStaysFloatingOnAppActive() {
        var state = MobilePiPState()
        state.beginManualStart()
        state.willStart()
        state.didStart()
        #expect(state.active)
        #expect(state.startedManually)
        #expect(state.floating)

        // Returning to Yingxia while browsing under manual PiP leaves it floating.
        let shouldStop = state.shouldStopOnAppActive()
        #expect(!shouldStop)

        state.didStop()
        #expect(!state.active)
        #expect(!state.floating)
        #expect(!state.startedManually)
    }

    @Test func swallowedManualStartExpiresBeforeLaterAutomaticPiP() {
        var state = MobilePiPState()
        let tap = Date(timeIntervalSince1970: 1_000)
        state.beginManualStart(at: tap)
        // AVKit neither started nor failed; leaving the app a minute later starts PiP by itself.
        state.willStart(at: tap.addingTimeInterval(60))
        state.didStart()
        #expect(!state.startedManually)
        #expect(!state.floating)
        let shouldStop = state.shouldStopOnAppActive()
        #expect(shouldStop)
    }

    @Test func failedManualStartClearsManualFlagForLaterAutomaticPiP() {
        var state = MobilePiPState()
        state.beginManualStart()
        state.didFailToStart()
        #expect(!state.startedManually)
        #expect(!state.active)

        state.willStart()
        state.didStart()
        #expect(!state.floating)
        let shouldStop = state.shouldStopOnAppActive()
        #expect(shouldStop)
    }
}

@Suite("Floating window return")
struct FloatingReturnTests {
    private func episode(_ number: Int) -> Channel {
        Channel(name: "Show · Episode \(number)", group: "Line", url: URL(string: "https://example.com/\(number).mp4")!)
    }

    /// Back on the episode it floated with: the player links it to the episode list again (#4519). Before, a watch page
    /// kept the window's links, so the queue moved on without the page.
    @Test func sameEpisodeIsLinkedAgain() {
        #expect(FloatingReturn.decide(reached: episode(97), shown: episode(97), playing: episode(97)) == .relink)
    }

    /// The queue moved the window on to episode 98 while the page still shows 97: the page moves on to 98. Linked to 97,
    /// the queue asked for the episode after 97 and queued 98 again behind itself (AVFoundation -11828, #4519).
    @Test func laterEpisodeIsFollowed() {
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: episode(97)) == .follow)
    }

    /// The window's return button already made 98 the episode playing: the player's own change to it links it.
    @Test func laterEpisodeAlreadyPlayingWaitsForThePlayer() {
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: episode(98)) == .wait)
        #expect(FloatingReturn.decide(reached: episode(98), shown: episode(97), playing: nil) == .wait)
    }
}

import Foundation
import Testing
@testable import TVCore

@Test func playbackEndDecisionPlaysTheNextFileThenTheNextEpisode() {
    // Auto-play Next picks the next file of a list first, then the video's next episode.
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: false) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextFile)
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: true, autoPlayNext: true, leavesAtEnd: true) == .nextEpisode)
}

@Test func playbackEndDecisionExitsToTheDetailPageOnAppleTVWhenNothingFollows() {
    // The last episode (or a lone film) ended: Apple TV closes the player back to the detail page (#8293).
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: true) == .exit)
    // The other players stay where they are, as they did before.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: true, leavesAtEnd: false) == .stay)
    // With Auto-play Next off the player stays on every platform, even Apple TV: the viewer did not ask to move on.
    #expect(PlaybackEnd.decision(hasNextFile: false, hasNextEpisode: false, autoPlayNext: false, leavesAtEnd: true) == .stay)
    #expect(PlaybackEnd.decision(hasNextFile: true, hasNextEpisode: true, autoPlayNext: false, leavesAtEnd: true) == .stay)
}

@Test func skipOfferShowsForFifteenSecondsThenGoesAway() {
    let intro = PlaybackSkip(start: 0, end: 90, kind: .intro)
    let outro = PlaybackSkip(start: 3500, end: 3600, kind: .outro)
    let skips = [intro, outro]
    let start = ContinuousClock.now
    var window = PlaybackSkipOfferWindow()
    #expect(PlaybackSkipOfferWindow.duration == 15)

    // Entering the intro offers Skip Intro at once, and it stays through the 15-second window.
    let atStart = window.offer(in: skips, at: 0, now: start + .seconds(0))
    #expect(atStart == intro)
    let at14 = window.offer(in: skips, at: 28, now: start + .seconds(14))
    #expect(at14 == intro)
    let before15 = window.offer(in: skips, at: 14.999, now: start + .seconds(14.999))
    #expect(before15 == intro)
    // At 15 seconds it goes away, long before the 90-second intro ends.
    let at15 = window.offer(in: skips, at: 4, now: start + .seconds(15))
    #expect(at15 == nil)
    let at45 = window.offer(in: skips, at: 45, now: start + .seconds(45))
    #expect(at45 == nil)
    // Seeking back into the intro does not bring the same stretch's offer back this play-through.
    let backAt5 = window.offer(in: skips, at: 5, now: start + .seconds(5))
    #expect(backAt5 == nil)

    // The ending credits have their own window.
    let outroStart = window.offer(in: skips, at: 3500, now: start + .seconds(3500))
    #expect(outroStart == outro)
    let outro14 = window.offer(in: skips, at: 3514.5, now: start + .seconds(3514.5))
    #expect(outro14 == outro)
    let outro15 = window.offer(in: skips, at: 3515, now: start + .seconds(3515))
    #expect(outro15 == nil)
    let outro50 = window.offer(in: skips, at: 3550, now: start + .seconds(3550))
    #expect(outro50 == nil)

    // A new episode or play-through starts the windows again.
    window.reset()
    let again30 = window.offer(in: skips, at: 30, now: start + .seconds(30))
    #expect(again30 == intro)
    let again44 = window.offer(in: skips, at: 44, now: start + .seconds(44))
    #expect(again44 == intro)
    let again45 = window.offer(in: skips, at: 45, now: start + .seconds(45))
    #expect(again45 == nil)
}

@Test func skipOfferWindowHandlesLateEntryShortStretchesAndOddTimes() {
    let intro = PlaybackSkip(start: 10, end: 30, kind: .intro)
    let outro = PlaybackSkip(start: 100, end: 115, kind: .outro)

    // Entering in the middle of a stretch offers it for 15 seconds from then.
    var late = PlaybackSkipOfferWindow()
    let late20 = late.offer(in: [intro], at: 20)
    #expect(late20 == intro)
    let late28 = late.offer(in: [intro], at: 28.9)
    #expect(late28 == intro)
    // Its last second is never offered, as `PlaybackSkip.current` leaves it out.
    let late29 = late.offer(in: [intro], at: 29)
    #expect(late29 == nil)

    // A stretch shorter than the window (12 s here) is offered only until its last second.
    let brief = PlaybackSkip(start: 10, end: 22, kind: .intro)
    var short = PlaybackSkipOfferWindow()
    let short10 = short.offer(in: [brief], at: 10)
    #expect(short10 == brief)
    let short20 = short.offer(in: [brief], at: 20.9)
    #expect(short20 == brief)
    let short21 = short.offer(in: [brief], at: 21)
    #expect(short21 == nil)
    let short100 = short.offer(in: [outro], at: 100)
    #expect(short100 == outro)
    let short113 = short.offer(in: [outro], at: 113.9)
    #expect(short113 == outro)
    let short114 = short.offer(in: [outro], at: 114)
    #expect(short114 == nil)

    // Nothing to offer, and a time that is not a number.
    var empty = PlaybackSkipOfferWindow()
    let none = empty.offer(in: [], at: 5)
    #expect(none == nil)
    let nan = empty.offer(in: [intro], at: .nan)
    #expect(nan == nil)
    let infinite = empty.offer(in: [intro], at: .infinity)
    #expect(infinite == nil)
    let after = empty.offer(in: [intro], at: 5)
    #expect(after == nil)
}

import Testing
@testable import TVCore

@Test func macSwipeRightGoesBackOncePerGesture() {
    // Natural scrolling: fingers moving right report a positive dx. Small moves add up to one Back.
    var pad = SwipeBackTracker()
    #expect(pad.swipe(dx: 0, dy: 0, directionInverted: true, starts: true, momentum: false) == .ignore)
    #expect(pad.swipe(dx: 25, dy: 2, directionInverted: true, starts: false, momentum: false) == .sideways)
    #expect(pad.swipe(dx: 25, dy: 1, directionInverted: true, starts: false, momentum: false) == .sideways)
    #expect(pad.swipe(dx: 25, dy: 0, directionInverted: true, starts: false, momentum: false) == .back)
    // The rest of the same gesture, momentum included, does not pop another page.
    #expect(pad.swipe(dx: 40, dy: 0, directionInverted: true, starts: false, momentum: false) == .sideways)
    #expect(pad.swipe(dx: 40, dy: 0, directionInverted: true, starts: false, momentum: true) == .sideways)

    // The next gesture can go back again.
    #expect(pad.swipe(dx: 70, dy: 0, directionInverted: true, starts: true, momentum: false) == .back)
}

@Test func macSwipeBackNeedsFingersMovingRight() {
    // Without natural scrolling the same finger movement reports a negative dx.
    var pad = SwipeBackTracker()
    #expect(pad.swipe(dx: -70, dy: 0, directionInverted: false, starts: true, momentum: false) == .back)

    // Fingers moving left is Forward, which there is none of: it never goes back, and coming back
    // right has to make up the ground first.
    var left = SwipeBackTracker()
    #expect(left.swipe(dx: -80, dy: 0, directionInverted: true, starts: true, momentum: false) == .sideways)
    #expect(left.swipe(dx: 80, dy: 0, directionInverted: true, starts: false, momentum: false) == .sideways)
    #expect(left.swipe(dx: 70, dy: 0, directionInverted: true, starts: false, momentum: false) == .back)

    // Momentum alone, with no finger movement before it, does not go back.
    var glide = SwipeBackTracker()
    #expect(glide.swipe(dx: 90, dy: 0, directionInverted: true, starts: true, momentum: true) == .sideways)
}

@Test func macVerticalScrollNeverGoesBack() {
    // A gesture that starts up and down keeps scrolling the page, however far it drifts sideways.
    var pad = SwipeBackTracker()
    #expect(pad.swipe(dx: 2, dy: -20, directionInverted: true, starts: true, momentum: false) == .ignore)
    #expect(pad.swipe(dx: 90, dy: -5, directionInverted: true, starts: false, momentum: false) == .ignore)
}

@Test func macScrollWithoutAPhaseStaysThePages() {
    // A mouse smoothed by its driver: precise deltas, no phase, so no event ever starts a gesture (#9462).
    var pad = SwipeBackTracker()
    #expect(pad.swipe(dx: 90, dy: 0, directionInverted: true, starts: false, momentum: false, tracked: false) == .ignore)
    #expect(pad.swipe(dx: 0, dy: -20, directionInverted: true, starts: false, momentum: false, tracked: false) == .ignore)
    // Nor does it go by the axis a trackpad's swipe left behind.
    #expect(pad.swipe(dx: 70, dy: 0, directionInverted: true, starts: true, momentum: false) == .back)
    #expect(pad.swipe(dx: 0, dy: -20, directionInverted: true, starts: false, momentum: false, tracked: false) == .ignore)
}

@Test func macSwipeStartedElsewhereForgetsTheLastOne() {
    var pad = SwipeBackTracker()
    #expect(pad.swipe(dx: 70, dy: 0, directionInverted: true, starts: true, momentum: false) == .back)
    pad.reset()
    #expect(pad.swipe(dx: 1, dy: -20, directionInverted: true, starts: false, momentum: false) == .ignore)
}

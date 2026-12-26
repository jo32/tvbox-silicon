import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// Only a confirmed bottom-edge swipe-up back asks for a tap, and at most once per gesture.
/// These tests pin the decision and the rate limit without a device: ordinary scrolling, page
/// turns, chapter switches, short drags and duplicate callbacks must stay silent.
@Test func novelBackHapticFiresOnceForASingleBack() {
    var haptic = NovelBackHaptic()
    #expect(haptic.shouldFire(at: 10))
    // A duplicate `onEnded` callback or a rapid second gesture must not buzz again.
    #expect(!haptic.shouldFire(at: 10.001))
    #expect(!haptic.shouldFire(at: 10 + NovelBackHaptic.minimumInterval - 0.01))
    // A deliberate second back after the interval gets its own single tap.
    #expect(haptic.shouldFire(at: 10 + NovelBackHaptic.minimumInterval))
}

@Test func novelBackHapticRejectsNonFiniteAndBackwardsTime() {
    var haptic = NovelBackHaptic()
    #expect(!haptic.shouldFire(at: .nan))
    #expect(!haptic.shouldFire(at: .infinity))
    #expect(!haptic.shouldFire(at: -.infinity))
    #expect(haptic.shouldFire(at: 20))
    #expect(!haptic.shouldFire(at: 19.9))
    #expect(haptic.shouldFire(at: 20 + NovelBackHaptic.minimumInterval))
}

@Test func novelBackHapticResetAllowsAnImmediateTap() {
    var haptic = NovelBackHaptic()
    #expect(haptic.shouldFire(at: 3))
    #expect(!haptic.shouldFire(at: 3.1))
    haptic.reset()
    #expect(haptic.shouldFire(at: 3.1))
}

@Test func novelBackHapticDecisionIsOnlyForConfirmedSwipeUpBack() {
    let size = CGSize(width: 390, height: 844)
    let bottomStart = CGPoint(x: 200, y: size.height - 10)
    let middleStart = CGPoint(x: 200, y: 400)

    func asksForTap(start: CGPoint, travel: CGSize, enabled: Bool) -> Bool {
        guard enabled, NovelBackGesture.inBottomEdge(start, in: size),
              NovelBackGesture.isSwipeUpBack(travel) else { return false }
        var haptic = NovelBackHaptic()
        return haptic.shouldFire(at: 1)
    }

    #expect(asksForTap(start: bottomStart, travel: CGSize(width: 10, height: -120), enabled: true))

    // Ordinary vertical scroll, short bottom-edge drag, diagonal drag, downward drag,
    // horizontal page turn / side back, and the disabled setting never ask for a tap.
    #expect(!asksForTap(start: middleStart, travel: CGSize(width: 0, height: -200), enabled: true))
    #expect(!asksForTap(start: bottomStart, travel: CGSize(width: 0, height: -40), enabled: true))
    #expect(!asksForTap(start: bottomStart, travel: CGSize(width: 100, height: -100), enabled: true))
    #expect(!asksForTap(start: bottomStart, travel: CGSize(width: 0, height: 120), enabled: true))
    #expect(!asksForTap(start: bottomStart, travel: CGSize(width: -120, height: 0), enabled: true))
    #expect(!asksForTap(start: bottomStart, travel: CGSize(width: 10, height: -120), enabled: false))
}

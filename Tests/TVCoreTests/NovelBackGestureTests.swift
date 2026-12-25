import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// Reading-page back gestures: the two content gestures (horizontal page turn, vertical scroll) must keep working.
/// These tests pin the arbitration rules without a device: a back only fires for a drag that starts in an edge and
/// travels along that edge's axis, and only after a real distance.
@Test func novelBackGestureSwipeRequiresLeadingEdgeAndRightwardTravel() {
    // A clear rightward drag from the leading edge is a back.
    #expect(NovelBackGesture.inLeadingEdge(CGPoint(x: 0, y: 400)))
    #expect(NovelBackGesture.inLeadingEdge(CGPoint(x: NovelBackGesture.edgeWidth, y: 400)))
    #expect(!NovelBackGesture.inLeadingEdge(CGPoint(x: NovelBackGesture.edgeWidth + 1, y: 400)))
    #expect(NovelBackGesture.isSwipeBack(CGSize(width: 120, height: 0)))

    // Leftward (a forward page turn) and short drags are not a back.
    #expect(!NovelBackGesture.isSwipeBack(CGSize(width: -120, height: 0)))
    #expect(!NovelBackGesture.isSwipeBack(CGSize(width: NovelBackGesture.minTravel - 1, height: 0)))
}

@Test func novelBackGestureTrailingEdgeMirrorsLeadingEdge() {
    let size = CGSize(width: 390, height: 800)
    let trailing = size.width - NovelBackGesture.edgeWidth
    #expect(NovelBackGesture.inTrailingEdge(CGPoint(x: size.width, y: 400), in: size))
    #expect(NovelBackGesture.inTrailingEdge(CGPoint(x: trailing, y: 400), in: size))
    #expect(!NovelBackGesture.inTrailingEdge(CGPoint(x: trailing - 1, y: 400), in: size))
    #expect(NovelBackGesture.isSwipeBackFromTrailing(CGSize(width: -120, height: 0)))

    // The mirror must not claim the leading edge's gesture, a diagonal turn, or a short drag.
    #expect(!NovelBackGesture.isSwipeBackFromTrailing(CGSize(width: 120, height: 0)))
    #expect(!NovelBackGesture.isSwipeBackFromTrailing(CGSize(width: -(NovelBackGesture.minTravel - 1), height: 0)))
    #expect(!NovelBackGesture.isSwipeBackFromTrailing(CGSize(width: -100, height: 100)))
}

@Test func novelBackGestureSwipeUpRequiresBottomEdgeAndUpwardTravel() {
    let size = CGSize(width: 390, height: 800)
    let bottom = size.height - NovelBackGesture.bottomEdgeHeight
    #expect(NovelBackGesture.inBottomEdge(CGPoint(x: 200, y: size.height), in: size))
    #expect(NovelBackGesture.inBottomEdge(CGPoint(x: 200, y: bottom), in: size))
    #expect(!NovelBackGesture.inBottomEdge(CGPoint(x: 200, y: bottom - 1), in: size))
    #expect(NovelBackGesture.isSwipeUpBack(CGSize(width: 0, height: -120)))

    // Downward (scrolling toward earlier text) and short drags are not a back.
    #expect(!NovelBackGesture.isSwipeUpBack(CGSize(width: 0, height: 120)))
    #expect(!NovelBackGesture.isSwipeUpBack(CGSize(width: 0, height: -(NovelBackGesture.minTravel - 1))))
}

@Test func novelBackGestureRejectsDiagonalDragsSoScrollingAndTurningWin() {
    // A drag near the edge that is mostly vertical still scrolls; mostly horizontal still turns the page.
    #expect(!NovelBackGesture.isSwipeBack(CGSize(width: 100, height: 100)))
    #expect(!NovelBackGesture.isSwipeUpBack(CGSize(width: 100, height: -100)))
    #expect(NovelBackGesture.isSwipeBack(CGSize(width: 120, height: 20)))
    #expect(NovelBackGesture.isSwipeUpBack(CGSize(width: 20, height: -120)))
}

@Test func novelBackGestureAxesAreMutuallyExclusive() {
    // The same drag can never be claimed by both gestures: a back travels along exactly one axis.
    let samples = [
        CGSize(width: 120, height: 0), CGSize(width: 0, height: -120),
        CGSize(width: 120, height: 20), CGSize(width: 20, height: -120),
        CGSize(width: 100, height: -100), CGSize(width: -120, height: 0), CGSize(width: -20, height: -120),
    ]
    for travel in samples {
        let swipe = NovelBackGesture.isSwipeBack(travel)
        let trailing = NovelBackGesture.isSwipeBackFromTrailing(travel)
        let pull = NovelBackGesture.isSwipeUpBack(travel)
        #expect(!(swipe && trailing) && !(swipe && pull) && !(trailing && pull))
    }
}

@Test func novelBackGesturePageTurnFromNearTheEdgeIsNotABack() {
    // A page turn starting a thumb's width in from either edge, or flicking a short way from the edge
    // itself, turns the page: it must not close the book (user report, on device).
    let size = CGSize(width: 390, height: 800)
    #expect(!NovelBackGesture.inLeadingEdge(CGPoint(x: 20, y: 400)))
    #expect(!NovelBackGesture.inTrailingEdge(CGPoint(x: size.width - 20, y: 400), in: size))
    #expect(!NovelBackGesture.isSwipeBack(CGSize(width: 100, height: 0)))
    #expect(!NovelBackGesture.isSwipeBackFromTrailing(CGSize(width: -100, height: 0)))
    // A deliberate back still works: from the edge itself, travelling well past a page flick.
    #expect(NovelBackGesture.inLeadingEdge(CGPoint(x: 6, y: 400)))
    #expect(NovelBackGesture.isSwipeBack(CGSize(width: 160, height: 0)))
}

import Testing
@testable import TVCore

@Test func heroGoesRoundOnlyWhenPulledPastItsLastPage() {
    // Five pages 400 points wide: the last one is at 1600.
    #expect(HeroLoop.goesRound(from: 1600, released: 1640, end: 1600))
    #expect(HeroLoop.goesRound(from: 1604, released: 1636, end: 1600))
    // A small pull only bounces, and a swipe back is a swipe back.
    #expect(!HeroLoop.goesRound(from: 1600, released: 1620, end: 1600))
    #expect(!HeroLoop.goesRound(from: 1600, released: 1400, end: 1600))
    // A long swipe from the page before stops at the last one.
    #expect(!HeroLoop.goesRound(from: 1200, released: 1650, end: 1600))
    // One page has nowhere to go.
    #expect(!HeroLoop.goesRound(from: 0, released: 60, end: 0))
}

@Test func heroGoesBackOnlyWhenPulledPastItsFirstPage() {
    // Five pages 400 points wide: the first one is at 0.
    #expect(HeroLoop.goesBack(from: 0, released: -40, end: 1600))
    #expect(HeroLoop.goesBack(from: 4, released: -36, end: 1600))
    #expect(HeroLoop.wrap(from: 0, released: -40, end: 1600) == .last)
    // A small pull only bounces, and a swipe on is a swipe on.
    #expect(!HeroLoop.goesBack(from: 0, released: -20, end: 1600))
    #expect(!HeroLoop.goesBack(from: 0, released: 400, end: 1600))
    // A long swipe from the page after stops at the first one.
    #expect(!HeroLoop.goesBack(from: 400, released: -50, end: 1600))
    // One page has nowhere to go.
    #expect(!HeroLoop.goesBack(from: 0, released: -60, end: 0))
    // Pulling past the last page still goes on to the first, not back.
    #expect(HeroLoop.wrap(from: 1600, released: 1640, end: 1600) == .first)
    #expect(!HeroLoop.goesBack(from: 1600, released: 1640, end: 1600))
}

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

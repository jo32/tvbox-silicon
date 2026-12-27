import Testing
@testable import TVCore

@Test func heroHasACopyAtEachEnd() {
    #expect(HeroLoop.pages(5) == 7)
    #expect(HeroLoop.lead(5) == 1)
    // One page has nowhere to go.
    #expect(HeroLoop.pages(1) == 1)
    #expect(HeroLoop.lead(1) == 0)
    #expect(HeroLoop.pages(0) == 0)
}

@Test func heroPlacesPastTheEndsAreTheOtherEnd() {
    #expect(HeroLoop.title(at: -1, count: 5) == 4)
    #expect(HeroLoop.title(at: 5, count: 5) == 0)
    #expect(HeroLoop.title(at: 2, count: 5) == 2)
    #expect(HeroLoop.title(at: 1, count: 0) == 0)
}

@Test func heroBackdropFollowsTheFingerRoundTheEnds() {
    #expect(HeroLoop.blend(at: 1.25, count: 5) == (1, 2, 0.25))
    // From the last to the first, and from the first back to the last.
    #expect(HeroLoop.blend(at: 4.5, count: 5) == (4, 0, 0.5))
    #expect(HeroLoop.blend(at: -0.25, count: 5) == (4, 0, 0.75))
    // Pulled past a copy it stays that title.
    #expect(HeroLoop.blend(at: 5.3, count: 5) == (0, 1, 0))
    #expect(HeroLoop.blend(at: -1.2, count: 5) == (4, 0, 0))
    #expect(HeroLoop.blend(at: 0.4, count: 1) == (0, 0, 0))
}

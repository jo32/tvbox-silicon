import Testing
@testable import TVCore

/// #6807: a title that fits the card's two lines stays still, and so does one only a rounding error over them.
@Test func titleScrollLeavesATitleThatFitsAlone() {
    #expect(TitleScroll(titleHeight: 72, shownHeight: 72) == nil)
    #expect(TitleScroll(titleHeight: 36, shownHeight: 36) == nil)
    #expect(TitleScroll(titleHeight: 50, shownHeight: 72) == nil)
    #expect(TitleScroll(titleHeight: 72.6, shownHeight: 72) == nil)
}

/// #6807: a title longer than the lines shown moves up by what is hidden, at the reading speed.
@Test func titleScrollMovesByWhatIsHidden() throws {
    // Four lines in two: two lines hidden, 72 pt, three seconds at 24 pt a second.
    let scroll = try #require(TitleScroll(titleHeight: 144, shownHeight: 72))
    #expect(scroll.distance == 72)
    #expect(scroll.duration == 3)
    #expect(scroll.period == TitleScroll.leadIn + 3 + TitleScroll.hold + TitleScroll.back)
    // A longer title takes longer, at the same speed.
    let longer = try #require(TitleScroll(titleHeight: 216, shownHeight: 72))
    #expect(longer.duration == 6)
    // Another speed.
    #expect(TitleScroll(titleHeight: 144, shownHeight: 72, speed: 36)?.duration == 2)
}

/// #6807: a title a few points over doesn't jump: the move takes the shortest time at least.
@Test func titleScrollNeverJumps() throws {
    let scroll = try #require(TitleScroll(titleHeight: 80, shownHeight: 72))
    #expect(scroll.distance == 8)
    #expect(scroll.duration == TitleScroll.shortest)
}

/// #5622: sizes that aren't numbers yet, or an empty box, give no scroll rather than a broken one.
@Test func titleScrollIgnoresSizesThatArentReady() {
    #expect(TitleScroll(titleHeight: .infinity, shownHeight: 72) == nil)
    #expect(TitleScroll(titleHeight: .nan, shownHeight: 72) == nil)
    #expect(TitleScroll(titleHeight: 144, shownHeight: .nan) == nil)
    #expect(TitleScroll(titleHeight: 144, shownHeight: 0) == nil)
    #expect(TitleScroll(titleHeight: 144, shownHeight: -10) == nil)
    #expect(TitleScroll(titleHeight: 144, shownHeight: 72, speed: 0) == nil)
    #expect(TitleScroll(titleHeight: 144, shownHeight: 72, speed: .infinity) == nil)
}

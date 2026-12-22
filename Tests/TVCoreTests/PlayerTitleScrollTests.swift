import Testing
@testable import TVCore

/// #4859: a player title that fits its line stays still, and so does one only a rounding error over it.
@Test func playerTitleThatFitsStaysStill() {
    #expect(TitleScroll(titleWidth: 300, shownWidth: 300) == nil)
    #expect(TitleScroll(titleWidth: 120, shownWidth: 300) == nil)
    #expect(TitleScroll(titleWidth: 300.8, shownWidth: 300) == nil)
}

/// #4859: a longer name moves sideways by what is cut, at the line's speed, with the TV card's rounds.
@Test func playerTitleMovesByWhatIsCut() throws {
    // 520 pt of name in 320 pt of row: 200 pt cut, five seconds at 40 pt a second.
    let scroll = try #require(TitleScroll(titleWidth: 520, shownWidth: 320))
    #expect(scroll.distance == 200)
    #expect(scroll.duration == 5)
    #expect(scroll.period == TitleScroll.leadIn + 5 + TitleScroll.hold + TitleScroll.back)
    // The TV card's own speed is unchanged by the line's.
    #expect(TitleScroll(titleHeight: 520, shownHeight: 320)?.duration == 200 / TitleScroll.speed)
    // A name a few points over takes the shortest time, not a jump.
    #expect(TitleScroll(titleWidth: 326, shownWidth: 320)?.duration == TitleScroll.shortest)
}

/// #5622: widths that aren't numbers yet, or an empty row, give no scroll.
@Test func playerTitleIgnoresWidthsThatArentReady() {
    #expect(TitleScroll(titleWidth: .infinity, shownWidth: 320) == nil)
    #expect(TitleScroll(titleWidth: .nan, shownWidth: 320) == nil)
    #expect(TitleScroll(titleWidth: 520, shownWidth: .nan) == nil)
    #expect(TitleScroll(titleWidth: 520, shownWidth: 0) == nil)
    #expect(TitleScroll(titleWidth: 520, shownWidth: -1) == nil)
    #expect(TitleScroll(titleWidth: 520, shownWidth: 320, speed: 0) == nil)
}

/// #4859: through one round the start is held, the name moves evenly to its end, the end is held, and it goes back.
@Test func playerTitleRoundHoldsMovesAndGoesBack() throws {
    let scroll = try #require(TitleScroll(titleWidth: 520, shownWidth: 320))
    let lead = TitleScroll.leadIn, move = scroll.duration, hold = TitleScroll.hold, back = TitleScroll.back
    #expect(scroll.offset(at: 0) == 0)
    #expect(scroll.offset(at: lead / 2) == 0)
    #expect(scroll.offset(at: lead) == 0)
    #expect(scroll.offset(at: lead + move / 2) == 100)
    #expect(scroll.offset(at: lead + move * 0.9) == 180)
    #expect(scroll.offset(at: lead + move) == 200)
    #expect(scroll.offset(at: lead + move + hold / 2) == 200)
    // Halfway back is half the way.
    #expect(abs(scroll.offset(at: lead + move + hold + back / 2) - 100) < 0.0001)
    // Never past either end.
    for step in 0...200 {
        let moved = scroll.offset(at: scroll.period * Double(step) / 100)
        #expect(moved >= 0 && moved <= 200)
    }
}

/// #4859: the rounds repeat, so time kept across the controls hiding goes on from the same place.
@Test func playerTitleRoundsRepeat() throws {
    let scroll = try #require(TitleScroll(titleWidth: 700, shownWidth: 320))
    for time in [0.4, 2.5, 7.0, scroll.period - 0.1] {
        #expect(abs(scroll.offset(at: time + scroll.period) - scroll.offset(at: time)) < 0.0001)
        #expect(abs(scroll.offset(at: time + 3 * scroll.period) - scroll.offset(at: time)) < 0.0001)
    }
    // The end of one round is the start of the next.
    #expect(scroll.offset(at: scroll.period) == 0)
}

/// Times that aren't usable show the start of the name.
@Test func playerTitleOddTimesShowTheStart() throws {
    let scroll = try #require(TitleScroll(titleWidth: 520, shownWidth: 320))
    #expect(scroll.offset(at: -3) == 0)
    #expect(scroll.offset(at: .nan) == 0)
    #expect(scroll.offset(at: .infinity) == 0)
}

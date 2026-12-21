import Testing
@testable import TVCore

/// iPhone 13 Pro held sideways: the full-screen top row ends about 60 pt down.
private let topRow = 60.0

@Test func theWaitHangsUnderTheTopRowWhileTheBottomRowsShow() {
    // The first load's wait with the seek bar already up, as in #8439, and a stall's: the same place.
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: true, topRowBottom: topRow) == topRow)
}

@Test func theWaitKeepsItsPlaceWhenNothingIsUnderIt() {
    // The controls hidden, or locked: the bottom edge is free.
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: false, bottomRows: true, topRowBottom: topRow) == nil)
    // Still connecting: the bottom row is only its buttons at the end, clear of the words.
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: false, topRowBottom: topRow) == nil)
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: false, bottomRows: false, topRowBottom: topRow) == nil)
}

@Test func anUnmeasuredTopRowLeavesTheWordsAtTheBottom() {
    // Before the top row's first layout its end reads 0: the words would hang from the top edge, over the top row.
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: true, topRowBottom: 0) == nil)
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: true, topRowBottom: -4) == nil)
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: true, topRowBottom: .nan) == nil)
    #expect(PlaybackWaitPlacement.wordsTop(controlsShow: true, bottomRows: true, topRowBottom: .infinity) == nil)
}

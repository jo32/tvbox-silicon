import Testing
@testable import TVCore

@Test func musicSwipeRequiresIntentAndAnAvailableSong() {
    #expect(MusicSwipeTransition.direction(dx: -80, dy: 10, canNext: true, hasPrevious: false) == .next)
    #expect(MusicSwipeTransition.direction(dx: 80, dy: -10, canNext: false, hasPrevious: true) == .previous)
    #expect(MusicSwipeTransition.direction(dx: 80, dy: 10, canNext: true, hasPrevious: false) == nil)
    #expect(MusicSwipeTransition.direction(dx: -80, dy: 10, canNext: false, hasPrevious: true) == nil)
    #expect(MusicSwipeTransition.direction(dx: -60, dy: 0, canNext: true, hasPrevious: true) == nil)
    #expect(MusicSwipeTransition.direction(dx: 80, dy: 40, canNext: true, hasPrevious: true) == nil)
    #expect(MusicSwipeTransition.direction(dx: .nan, dy: 0, canNext: true, hasPrevious: true) == nil)
}

@Test func musicSwipeSlidesOffscreenAndResistsQueueEdges() {
    #expect(MusicSwipeTransition.Direction.next.exitOffset(width: 190, drag: -80) == -190)
    #expect(MusicSwipeTransition.Direction.previous.exitOffset(width: 60, drag: 80) == 120)
    #expect(MusicSwipeTransition.Direction.next.exitOffset(width: 190, drag: -250) == -250)
    #expect(MusicSwipeTransition.dragOffset(dx: -80, dy: 10, canNext: false, hasPrevious: true) == -20)
    #expect(MusicSwipeTransition.dragOffset(dx: 80, dy: 10, canNext: false, hasPrevious: true) == 80)
    #expect(MusicSwipeTransition.dragOffset(dx: 30, dy: 50, canNext: true, hasPrevious: true) == 0)
}

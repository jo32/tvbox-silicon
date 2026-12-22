import Testing
import CoreGraphics
@testable import TVCore

struct MangaTurnStyleTests {
    @Test func slideIsTheDefaultAndEveryStyleHasALabel() {
        #expect(MangaTurnStyle.slide.rawValue == "slide")
        #expect(MangaTurnStyle.allCases.count == 3)
        for style in MangaTurnStyle.allCases {
            #expect(!style.title.isEmpty)
            #expect(!style.symbol.isEmpty)
        }
    }

    @Test func travelIsCappedAtOneScreen() {
        let width: CGFloat = 400
        #expect(MangaTurnDecision.clamped(900, width: width) == width)
        #expect(MangaTurnDecision.clamped(-900, width: width) == -width)
        #expect(MangaTurnDecision.clamped(120, width: width) == 120)
        #expect(MangaTurnDecision.clamped(10, width: 0) == 0)
        #expect(MangaTurnDecision.progress(distance: 900, width: width) == 1)
        #expect(MangaTurnDecision.progress(distance: 100, width: width) == 0.25)
    }

    @Test func aLongDragTurnsAndAShortSlowOneSpringsBack() {
        let width: CGFloat = 400
        #expect(MangaTurnDecision.shouldTurn(distance: 100, velocity: 0, width: width))
        #expect(MangaTurnDecision.shouldTurn(distance: 40, velocity: 300, width: width))
        #expect(!MangaTurnDecision.shouldTurn(distance: 40, velocity: 0, width: width))
        #expect(!MangaTurnDecision.shouldTurn(distance: -100, velocity: 0, width: width))
        #expect(!MangaTurnDecision.shouldTurn(distance: 100, velocity: 0, width: 0))
    }

    @Test func rightToLeftReversesTheGesture() {
        #expect(MangaTurnDecision.step(translation: -80, rightToLeft: false) == 1)
        #expect(MangaTurnDecision.step(translation: 80, rightToLeft: false) == -1)
        #expect(MangaTurnDecision.step(translation: 80, rightToLeft: true) == 1)
        #expect(MangaTurnDecision.step(translation: -80, rightToLeft: true) == -1)
    }

    @Test func neighboursAreKnownBeforeTheTurn() {
        let ends = MangaTurnDecision.neighbours(at: 0, count: 3)
        #expect(ends.previous == nil)
        #expect(ends.next == 1)
        let middle = MangaTurnDecision.neighbours(at: 1, count: 3)
        #expect(middle.previous == 0)
        #expect(middle.next == 2)
        let end = MangaTurnDecision.neighbours(at: 3, count: 3)
        #expect(end.previous == 2)
        #expect(end.next == nil)
        let empty = MangaTurnDecision.neighbours(at: 0, count: 0)
        #expect(empty.previous == nil && empty.next == nil)
    }
}

import Testing
@testable import TVCore

struct MangaTurnStyleTests {
    @Test func slideIsTheDefaultAndEveryStyleHasALabel() {
        #expect(MangaTurnStyle.slide.rawValue == "slide")
        #expect(MangaTurnStyle.allCases.count == 2)
        for style in MangaTurnStyle.allCases {
            #expect(!style.title.isEmpty)
            #expect(!style.symbol.isEmpty)
        }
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

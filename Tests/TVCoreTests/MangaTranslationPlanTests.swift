import Testing
@testable import TVCore

@Suite struct MangaTranslationPlanTests {
    typealias Spot = MangaTranslationPlan.Spot
    private func spot(_ chapter: Int, _ page: Int) -> Spot { Spot(chapter: chapter, page: page) }

    @Test func theVerticalReaderReadsTheTopmostPageOnScreen() {
        // The last row to appear is the one coming in at the bottom: the reader is still on the one above.
        let onScreen: Set = [spot(0, 4), spot(0, 5)]
        #expect(MangaTranslationPlan.reading(position: spot(0, 5), onScreen: onScreen, paged: false) == spot(0, 4))
        #expect(MangaTranslationPlan.reading(position: spot(0, 5), onScreen: Set<Spot>(), paged: false) == spot(0, 5))
        // The paged reader builds its neighbours off screen: the page turned to is the one read.
        let built: Set = [spot(0, 4), spot(0, 5), spot(0, 6)]
        #expect(MangaTranslationPlan.reading(position: spot(0, 5), onScreen: built, paged: true) == spot(0, 5))
    }

    @Test func thePageReadComesFirstThenTheNextFew() {
        let wanted = MangaTranslationPlan.wanted(reading: spot(0, 4), onScreen: [spot(0, 4)], chapters: [(0, 40)])
        #expect(wanted == [spot(0, 4), spot(0, 5), spot(0, 6), spot(0, 7)])
    }

    @Test func pagesScrolledPastAreNotWanted() {
        // Fast scrolling used to queue every page that went by; the page on screen waited behind them all.
        let wanted = MangaTranslationPlan.wanted(reading: spot(0, 20), onScreen: [spot(0, 19), spot(0, 20), spot(0, 21)],
                                                 chapters: [(0, 40)])
        #expect(!wanted.contains(spot(0, 19)))
        #expect(wanted.first == spot(0, 20))
        #expect(!wanted.contains { $0.page < 20 })
    }

    @Test func pagesOnScreenGoBeforeThoseAheadAndTheFewAheadCountFromTheLastOnScreen() {
        // Short webtoon strips: three on screen at once, then three more past the last of them.
        let wanted = MangaTranslationPlan.wanted(reading: spot(0, 2), onScreen: [spot(0, 4), spot(0, 2), spot(0, 3)],
                                                 chapters: [(0, 40)])
        #expect(wanted == [spot(0, 2), spot(0, 3), spot(0, 4), spot(0, 5), spot(0, 6), spot(0, 7)])
    }

    @Test func readingAheadGoesOnIntoTheNextLoadedChapterAndStopsAtTheEnd() {
        let chapters: [(index: Int, count: Int)] = [(3, 10), (4, 0), (5, 2)]
        #expect(MangaTranslationPlan.wanted(reading: spot(3, 8), onScreen: [Spot](), chapters: chapters)
                == [spot(3, 8), spot(3, 9), spot(5, 0), spot(5, 1)])
        #expect(MangaTranslationPlan.wanted(reading: spot(5, 1), onScreen: [Spot](), chapters: chapters) == [spot(5, 1)])
        // A page in a chapter that isn't loaded any more has nothing after it.
        #expect(MangaTranslationPlan.wanted(reading: spot(9, 0), onScreen: [Spot](), chapters: chapters) == [spot(9, 0)])
    }

    @Test func theMostUrgentItemIsPickedAndUnwantedOnesAreSkipped() {
        let wanted = [spot(0, 4), spot(0, 5), spot(0, 6)]
        let items = [("behind", spot(0, 1)), ("ahead", spot(0, 6)), ("next", spot(0, 5)), ("next half", spot(0, 5))]
        #expect(MangaTranslationPlan.first(items, in: wanted) { $0.1 }?.0 == "next")
        #expect(MangaTranslationPlan.first([("behind", spot(0, 1))], in: wanted) { $0.1 } == nil)
        #expect(MangaTranslationPlan.first(["unknown"], in: wanted) { _ in nil } == nil)
    }

    @Test func longPagesSplitIntoRequestsTheWayTheEngineBatches() {
        // The owner's 45-line page: 40 went in the first batch and the last 5 were never translated.
        let lines = (0..<45).map { "line \($0)" }
        #expect(MangaTranslationPlan.chunks(lines) == [0..<40, 40..<45])
        #expect(MangaTranslationPlan.chunks(Array(lines.prefix(40))) == [0..<40])
        #expect(MangaTranslationPlan.chunks([]) == [])
        // Characters count too, and a single line longer than the limit still goes, alone.
        #expect(MangaTranslationPlan.chunks(["aaaa", "bbbb", "cccc"], size: 40, characters: 8) == [0..<2, 2..<3])
        #expect(MangaTranslationPlan.chunks(["aaaaaaaaaaaa", "b"], size: 40, characters: 8) == [0..<1, 1..<2])
        #expect(MangaTranslationPlan.chunks(["a", "b", "c"], size: 2, characters: 100) == [0..<2, 2..<3])
    }

    @Test func progressNamesTheMostUrgentPageInWorkAndCountsTheRestNotDone() {
        let wanted = [spot(0, 4), spot(0, 5), spot(0, 6), spot(0, 7)]
        let progress = MangaTranslationPlan.progress(wanted: wanted, working: [spot(0, 5), spot(0, 6)], settled: [spot(0, 4)]) { spot in
            spot == Spot(chapter: 0, page: 5) ? (3, 12) : (0, 0)
        }
        #expect(progress == .init(page: 6, waiting: 2, done: 3, total: 12))
        #expect(progress?.fraction == 0.25)
        #expect(MangaTranslationPlan.progress(wanted: wanted, working: [spot(0, 1)], settled: []) { _ in (0, 0) } == nil)
        #expect(MangaTranslationPlan.Progress(page: 1, waiting: 0, done: 0, total: 0).fraction == 0)
    }

    @Test func aVerticalColumnTurnedToReadMapsBackToItsPlaceOnThePage() {
        // A column at the page's right, a quarter down: turned anticlockwise it is a line a quarter across,
        // near the turned picture's foot.
        let column = CGRect(x: 0.8, y: 0.25, width: 0.05, height: 0.3)
        let turned = CGRect(x: 0.25, y: 0.15, width: 0.3, height: 0.05)
        #expect(MangaTranslationPlan.upright(turned) == column)
        // The same words found both ways are one line; a neighbouring column is another.
        #expect(MangaTranslationPlan.sameLine(column, column.insetBy(dx: 0.005, dy: 0.01)))
        #expect(!MangaTranslationPlan.sameLine(column, column.offsetBy(dx: -0.08, dy: 0)))
        #expect(!MangaTranslationPlan.sameLine(column, CGRect(x: 0.1, y: 0.8, width: 0.6, height: 0.04)))
    }
}

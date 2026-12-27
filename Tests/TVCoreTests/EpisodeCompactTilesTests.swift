import Testing
@testable import TVCore

@Suite struct EpisodeCompactTilesTests {
    @Test func numberedLabelsStayOnSmallTiles() {
        #expect(EpisodeCompactTiles.isShortTitle("第1集"))
        #expect(EpisodeCompactTiles.isShortTitle("第100集"))
        #expect(EpisodeCompactTiles.isShortTitle("第315集"))
        #expect(EpisodeCompactTiles.isShortTitle("第1000集"))
        #expect(EpisodeCompactTiles.isShortTitle("第12话"))
        #expect(EpisodeCompactTiles.isShortTitle("01"))
        #expect(EpisodeCompactTiles.isShortTitle("4K国语"))
    }

    @Test func longNamesLeaveTheSmallTiles() {
        #expect(!EpisodeCompactTiles.isShortTitle("超清国语加长"))
        #expect(!EpisodeCompactTiles.isShortTitle("Show.S01E01.mkv"))
        #expect(!EpisodeCompactTiles.isShortTitle("第100集 加更"))
    }

    @Test func widthReservesTheWatchedCheckForThreeDigitLabels() {
        // A 第315集 title measured at 54 points used to become a 74-point tile (54 + 20). The check and its
        // spacing need about 14 + 6 more, which is why a watched three-digit label truncated (#10284).
        let measured: CGFloat = 54
        let watchMark: CGFloat = 14
        let previous = max(EpisodeCompactTiles.minimum, (measured + EpisodeCompactTiles.chrome).rounded(.up))
        let width = EpisodeCompactTiles.width(measuredText: measured, watchMark: watchMark)
        #expect(previous == 74)
        #expect(width == 94)
        #expect(width > previous)
        #expect(width >= measured + EpisodeCompactTiles.chrome + watchMark + EpisodeCompactTiles.watchSpacing)
    }

    @Test func widthKeepsTheOriginalMinimum() {
        #expect(EpisodeCompactTiles.width(measuredText: 10, watchMark: 12) == EpisodeCompactTiles.minimum)
        #expect(EpisodeCompactTiles.width(measuredText: 80, watchMark: 0) == 106)
    }
}

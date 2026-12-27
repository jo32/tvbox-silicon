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

    @Test func widthKeepsTheOriginalMinimum() {
        #expect(EpisodeCompactTiles.width(measuredText: 10) == 64)
        #expect(EpisodeCompactTiles.width(measuredText: 79.5) == 100)
    }
}

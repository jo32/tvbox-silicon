import Testing
@testable import TVCore

@Suite struct EpisodePagesTests {
    @Test func shortListsHaveNoPages() {
        #expect(EpisodePages.pages(count: 0).isEmpty)
        #expect(EpisodePages.pages(count: 100).isEmpty)
    }

    @Test func longListsGoFiftyToAPage() {
        let pages = EpisodePages.pages(count: 123)
        #expect(pages == [0..<50, 50..<100, 100..<123])
        #expect(pages.map(EpisodePages.title) == ["1–50", "51–100", "101–123"])
    }

    @Test func veryLongListsGoAHundredToAPage() {
        let pages = EpisodePages.pages(count: 1_155)
        #expect(pages.count == 12)
        #expect(pages.last == 1_100..<1_155)
    }

    @Test func opensAtThePageOfTheEpisode() {
        let pages = EpisodePages.pages(count: 300)
        #expect(EpisodePages.page(holding: 0, in: pages) == 0)
        #expect(EpisodePages.page(holding: 149, in: pages) == 2)
        #expect(EpisodePages.page(holding: 150, in: pages) == 3)
        #expect(EpisodePages.page(holding: nil, in: pages) == 0)
        #expect(EpisodePages.page(holding: 999, in: pages) == 0)
    }

    @Test func reversedOpensAtTheLastPage() {
        let pages = EpisodePages.pages(count: 300)
        // No current episode: 倒序 starts from the last episode's page, the source's order from the first (#9078).
        #expect(EpisodePages.openingPage(holding: nil, reversed: true, in: pages) == pages.count - 1)
        #expect(EpisodePages.openingPage(holding: nil, reversed: false, in: pages) == 0)
        #expect(EpisodePages.openingPage(holding: 999, reversed: true, in: pages) == pages.count - 1)
        // A current episode still opens on its own page, whichever way round the list is.
        #expect(EpisodePages.openingPage(holding: 0, reversed: true, in: pages) == 0)
        #expect(EpisodePages.openingPage(holding: 149, reversed: true, in: pages) == 2)
        #expect(EpisodePages.openingPage(holding: 299, reversed: false, in: pages) == pages.count - 1)
        #expect(EpisodePages.openingPage(holding: nil, reversed: true, in: []) == 0)
    }
}

import Foundation
import Testing
@testable import TVCore

struct ShortsFeedTests {
    private func video(_ id: String) -> FavoriteItem {
        .video(FavoriteVideo(origin: URL(string: "https://example.com")!, sourceKey: "s", sourceName: "S",
                             videoID: id, videoName: "Title \(id)", poster: nil, posterHeaders: [:], year: nil))
    }

    @Test func feedStepsAcrossTitlesAndStopsAtBothEnds() throws {
        var feed = try #require(ShortsFeed(items: [video("1"), video("2"), video("3")]))
        #expect(feed.current == video("1"))
        #expect(!feed.hasPrevious)
        #expect(feed.step(back: true) == nil)
        #expect(feed.step(back: false) == video("2"))
        #expect(feed.neighbor(back: false) == video("3"))
        #expect(feed.step(back: false) == video("3"))
        #expect(feed.step(back: false) == nil)
        #expect(feed.current == video("3"))
        #expect(feed.step(back: true) == video("2"))
    }

    @Test func feedStartsWhereAskedAndDropsRepeats() throws {
        let feed = try #require(ShortsFeed(items: [video("1"), video("2"), video("2"), video("3")], startingAt: 3))
        #expect(feed.items.count == 3)
        #expect(feed.current == video("3"))
    }

    @Test func feedNeedsTwoTitles() {
        #expect(ShortsFeed(items: []) == nil)
        #expect(ShortsFeed(items: [video("1")]) == nil)
        #expect(ShortsFeed(items: [video("1"), video("1")]) == nil)
    }

    @Test func feedIsBounded() throws {
        let feed = try #require(ShortsFeed(items: (0..<500).map { video("\($0)") }))
        #expect(feed.items.count == ShortsFeed.maxItems)
    }
}

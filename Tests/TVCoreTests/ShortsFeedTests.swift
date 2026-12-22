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

    @Test func feedStartsAtThePickedTitleKeepingListOrder() throws {
        var feed = try #require(ShortsFeed(items: [video("1"), video("2"), video("3"), video("4")], startingAt: 2))
        #expect(feed.current == video("3"))
        #expect(feed.items == [video("1"), video("2"), video("3"), video("4")])
        // Forward from the pick, and back through the titles before it; neither end wraps.
        #expect(feed.step(back: false) == video("4"))
        #expect(feed.step(back: false) == nil)
        #expect(feed.step(back: true) == video("3"))
        #expect(feed.step(back: true) == video("2"))
        #expect(feed.step(back: true) == video("1"))
        #expect(feed.step(back: true) == nil)
    }

    @Test func feedNeedsTwoTitlesUnlessASingleTitleIsAskedFor() throws {
        #expect(ShortsFeed(items: []) == nil)
        #expect(ShortsFeed(items: [video("1")]) == nil)
        #expect(ShortsFeed(items: [video("1"), video("1")]) == nil)
        // A title's own page: its episodes alone are the feed.
        let single = try #require(ShortsFeed(items: [video("1")], allowSingleTitle: true))
        #expect(single.current == video("1"))
        #expect(!single.hasNext && !single.hasPrevious)
    }

    @Test func feedIsBoundedAroundThePickedTitle() throws {
        let items = (0..<500).map { video("\($0)") }
        let fromFirst = try #require(ShortsFeed(items: items))
        #expect(fromFirst.items.count == ShortsFeed.maxItems)
        #expect(fromFirst.current == video("0"))
        // Picked past the bound: the window holds the pick, not the list's first titles.
        let fromMiddle = try #require(ShortsFeed(items: items, startingAt: 300))
        #expect(fromMiddle.items.count == ShortsFeed.maxItems)
        #expect(fromMiddle.current == video("300"))
        #expect(fromMiddle.items.first == video("300"))
        let fromLast = try #require(ShortsFeed(items: items, startingAt: 499))
        #expect(fromLast.current == video("499"))
        #expect(fromLast.items.last == video("499"))
    }

    @Test func swipeStepsByEpisodeBeforeCrossingTitles() {
        // Mid-title: episodes either way, titles untouched.
        #expect(ShortsFeed.target(back: false, episodeIndex: 1, episodeCount: 12,
                                   hasNextTitle: true, hasPreviousTitle: true) == .nextEpisode)
        #expect(ShortsFeed.target(back: true, episodeIndex: 1, episodeCount: 12,
                                   hasNextTitle: true, hasPreviousTitle: true) == .previousEpisode)
        // The title's last episode ends into the next title; its first swipes back to the previous title.
        #expect(ShortsFeed.target(back: false, episodeIndex: 11, episodeCount: 12,
                                   hasNextTitle: true, hasPreviousTitle: true) == .nextTitle)
        #expect(ShortsFeed.target(back: true, episodeIndex: 0, episodeCount: 12,
                                   hasNextTitle: true, hasPreviousTitle: true) == .previousTitle)
        // A one-episode title is crossed in one swipe either way.
        #expect(ShortsFeed.target(back: false, episodeIndex: 0, episodeCount: 1,
                                   hasNextTitle: true, hasPreviousTitle: false) == .nextTitle)
        #expect(ShortsFeed.target(back: true, episodeIndex: 0, episodeCount: 1,
                                   hasNextTitle: false, hasPreviousTitle: true) == .previousTitle)
        // The feed's very ends stay: the last episode of the last title, the first of the first.
        #expect(ShortsFeed.target(back: false, episodeIndex: 11, episodeCount: 12,
                                   hasNextTitle: false, hasPreviousTitle: true) == .none)
        #expect(ShortsFeed.target(back: true, episodeIndex: 0, episodeCount: 12,
                                   hasNextTitle: true, hasPreviousTitle: false) == .none)
        // No episode list known (a cloud file): straight to the neighboring title.
        #expect(ShortsFeed.target(back: false, episodeIndex: nil, episodeCount: 0,
                                   hasNextTitle: true, hasPreviousTitle: false) == .nextTitle)
        #expect(ShortsFeed.target(back: true, episodeIndex: nil, episodeCount: 0,
                                   hasNextTitle: false, hasPreviousTitle: false) == .none)
    }
}

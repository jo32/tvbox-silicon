import Foundation
import Testing
@testable import TVCore

@Test @MainActor func sourceOrderPersistsAndKeepsSourcesItDoesNotList() throws {
    let suite = "order." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let origin = URL(string: "https://example.com/sub")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/a"},{"key":"b","name":"B","type":1,"api":"https://example.com/b"},{"key":"c","name":"C","type":1,"api":"https://example.com/c"},{"key":"d","name":"D","type":1,"api":"https://example.com/d"}]}"#.utf8), origin: origin)
    let sites = config.sites
    let order = SourceOrder(defaults: defaults)
    #expect(order.isEmpty && !order.enabled)
    #expect(order.arrange(sites, origin: origin).map(\.key) == ["a", "b", "c", "d"])
    order.save([sites[2], sites[0], sites[1]], origin: origin)
    order.enabled = true
    // "d" is new: it follows, in the order given.
    #expect(order.arrange(sites, origin: origin).map(\.key) == ["c", "a", "b", "d"])
    let reloaded = SourceOrder(defaults: defaults)
    #expect(reloaded.enabled)
    #expect(reloaded.arrange(sites, origin: origin).map(\.key) == ["c", "a", "b", "d"])
    // Saving only some sources (another subscription turned off) keeps the rest after them.
    reloaded.save([sites[1], sites[0]], origin: origin)
    #expect(reloaded.arrange(sites, origin: origin).map(\.key) == ["b", "a", "c", "d"])
    // Keys are subscription-qualified: another subscription's "a" is not this one's.
    #expect(reloaded.arrange(sites, origin: URL(string: "https://other.example/sub")!).map(\.key) == ["a", "b", "c", "d"])
}

/// Recently Watched First puts the latest watched sources ahead and leaves the rest and the pins alone (#10932).
@Test @MainActor func recentSourceOrderLeadsWithTheLatestWatched() throws {
    let origin = URL(string: "https://example.com/sub")!
    let config = try Subscription.parse(Data(#"{"sites":[{"key":"a","name":"A","type":1,"api":"https://example.com/a"},{"key":"b","name":"B","type":1,"api":"https://example.com/b"},{"key":"c","name":"C","type":1,"api":"https://example.com/c"},{"key":"d","name":"D","type":1,"api":"https://example.com/d"}]}"#.utf8), origin: origin)
    let sites = config.sites
    func watched(_ source: String, _ video: String, at seconds: TimeInterval) -> PlaybackHistoryEntry {
        let context = PlaybackHistoryContext(origin: origin, sourceKey: source, sourceName: source, videoID: video, videoName: video,
                                             episodeID: "1", episodeName: "1", episodeFlag: "line")
        return PlaybackHistoryEntry(context: context, position: 60, duration: 600, updatedAt: Date(timeIntervalSince1970: seconds))
    }
    let order = RecentSourceOrder([watched("c", "1", at: 10), watched("d", "2", at: 20), watched("c", "3", at: 30)])
    #expect(order.arrange(sites, origin: origin).map(\.key) == ["c", "d", "a", "b"])
    #expect(RecentSourceOrder([]).arrange(sites, origin: origin).map(\.key) == ["a", "b", "c", "d"])
    let groups = order.arrange([SourceGroup(kind: .pinned, title: "P", sites: sites), SourceGroup(kind: .subscription("s"), title: "S", sites: sites)], origin: origin)
    #expect(groups.map { $0.sites.map(\.key) } == [["a", "b", "c", "d"], ["c", "d", "a", "b"]])

    let suite = "order.recent." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let saved = SourceOrder(defaults: defaults)
    #expect(!saved.recentFirst)
    saved.recentFirst = true
    #expect(SourceOrder(defaults: defaults).recentFirst)
}

import Foundation
import Testing
@testable import TVCore

private let feed = URL(string: "https://example.com/show.xml")!
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 24 * 3600

private func show(_ address: URL = feed, title: String = "Show", enabled: Bool? = nil) -> PodcastShow {
    PodcastShow(feed: address, title: title, enabled: enabled)
}

/// Episodes `guids`, the first newest, a day apart from `newest`.
private func episodes(_ guids: [String], feed address: URL = feed, newest: Date = now) -> [PodcastEpisode] {
    guids.enumerated().map { item in
        PodcastEpisode(feed: address, guid: item.element, title: "Episode \(item.element)",
                       published: newest.addingTimeInterval(-Double(item.offset) * day),
                       audio: URL(string: "https://example.com/\(item.offset).mp3")!)
    }
}

@Test func podcastUpdatesFirstLookOnlyWritesTheBaseline() {
    let first = episodes(["3", "2", "1"])
    let result = PodcastUpdates.evaluate(shows: [show()], episodes: [feed.absoluteString: first], baseline: [:], now: now)
    // A new subscription, or the first check after an update, announces nothing already out.
    #expect(result.updates.isEmpty)
    #expect(Set(result.baseline[PodcastUpdates.key(feed.absoluteString)].map { Array($0.episodes.keys) } ?? []) == Set(["1", "2", "3"].map(PodcastUpdates.key)))
}

@Test func podcastUpdatesReportsNewEpisodesOnce() {
    let shows = [show()]
    let before = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: episodes(["2", "1"], newest: now - day)],
                                         baseline: [:], now: now - day).baseline
    let later = episodes(["4", "3", "2", "1"], newest: now)
    let result = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: later], baseline: before, now: now)
    #expect(result.updates.count == 1)
    #expect(result.updates.first?.show == "Show")
    #expect(result.updates.first?.episodes.map(\.guid) == ["4", "3"])
    // The same episodes looked at again say nothing.
    let again = PodcastUpdates.evaluate(shows: shows, episodes: [feed.absoluteString: later], baseline: result.baseline, now: now)
    #expect(again.updates.isEmpty)
}

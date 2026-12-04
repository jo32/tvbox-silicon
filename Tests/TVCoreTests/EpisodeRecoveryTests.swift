import Foundation
import Testing
@testable import TVCore

private struct Stale: Error {}

private func context(for episode: Episode) -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: URL(string: "https://example.com/config.json")!, sourceKey: "s", sourceName: "Source",
                           videoID: "v", videoName: "Series", episodeID: episode.id, episodeName: episode.name, episodeFlag: episode.flag)
}

private let poster = URL(string: "https://img.example/v.jpg")!

@Test func recoveryPlaysTheEpisodeFromFreshDetailsFirst() async throws {
    let stale = Episode(id: "1", name: "第 2 集", address: "old-2", flag: "夸克")
    let video = Video(id: "v", name: "Series", poster: poster, episodes: [stale, Episode(id: "1", name: "第 2 集", address: "old-b", flag: "UC")])
    let freshEpisode = Episode(id: "1", name: "第 2 集", address: "new-2", flag: "夸克")
    let fresh = Video(id: "v", name: "Series", episodes: [freshEpisode, Episode(id: "1", name: "第 2 集", address: "new-b", flag: "UC")])
    var tried: [String] = []
    let recovered = try await EpisodeRecovery.recover(context(for: stale), in: video, details: { fresh }) { episode in
        tried.append(episode.address)
        guard episode.address.hasPrefix("new") else { throw Stale() }
        return episode.address
    }
    #expect(tried == ["new-2"])
    #expect(recovered?.episode == freshEpisode)
    #expect(recovered?.video.episodes == fresh.episodes)
    // The detail answer had no poster: the one already shown stays.
    #expect(recovered?.video.poster == poster)
}

@Test func recoveryFallsBackToOtherLinesOfTheFreshDetails() async throws {
    let stale = Episode(id: "1", name: "第 2 集", address: "old-2", flag: "夸克")
    let video = Video(id: "v", name: "Series", episodes: [stale])
    let other = Episode(id: "1", name: "第 2 集", address: "new-b", flag: "UC")
    let fresh = Video(id: "v", name: "Series", episodes: [Episode(id: "1", name: "第 2 集", address: "new-2", flag: "夸克"), other])
    var tried: [String] = []
    let recovered = try await EpisodeRecovery.recover(context(for: stale), in: video, details: { fresh }) { episode in
        tried.append(episode.address)
        guard episode.flag == "UC" else { throw Stale() }
        return episode.address
    }
    #expect(tried == ["new-2", "new-b"])
    #expect(recovered?.episode == other)
    #expect(recovered?.played == "new-b")
}

@Test func recoveryTriesTheKnownLinesWhenDetailsFail() async throws {
    let stale = Episode(id: "1", name: "第 2 集", address: "old-2", flag: "夸克")
    let other = Episode(id: "1", name: "第 2 集", address: "old-b", flag: "UC")
    let video = Video(id: "v", name: "Series", episodes: [stale, other])
    var tried: [String] = []
    let recovered = try await EpisodeRecovery.recover(context(for: stale), in: video, details: { throw Stale() }) { episode in
        tried.append(episode.address)
        return episode.address
    }
    #expect(tried == ["old-b"])
    #expect(recovered?.episode == other)
    #expect(recovered?.video == video)
}

@Test func recoveryGivesUpWhenNothingPlays() async throws {
    let stale = Episode(id: "1", name: "第 2 集", address: "old-2", flag: "夸克")
    let video = Video(id: "v", name: "Series", episodes: [stale, Episode(id: "1", name: "第 2 集", address: "old-b", flag: "UC")])
    var tried = 0
    let recovered: EpisodeRecovery.Recovered<String>? = try await EpisodeRecovery.recover(context(for: stale), in: video, details: { video }) { _ in
        tried += 1
        throw Stale()
    }
    #expect(recovered == nil)
    #expect(tried == 2)
}

@Test func recoveryLeavesOutLinesItMayNotStartOnItsOwn() async throws {
    let stale = Episode(id: "1", name: "Episode 2", address: "old-2", flag: "A")
    let video = Video(id: "v", name: "Series", episodes: [stale, Episode(id: "1", name: "Episode 2", address: "old-b", flag: "B"),
                                                           Episode(id: "1", name: "Episode 2", address: "old-c", flag: "C")])
    var tried: [String] = []
    let recovered = try await EpisodeRecovery.recover(context(for: stale), in: video, otherLine: { $0.flag != "B" },
                                                      details: { throw Stale() }) { episode in
        tried.append(episode.address)
        return episode.address
    }
    #expect(tried == ["old-c"])
    #expect(recovered?.played == "old-c")
    let none = try await EpisodeRecovery.recover(context(for: stale), in: video, otherLine: { _ in false },
                                                 details: { throw Stale() }) { $0.address }
    #expect(none == nil)
}

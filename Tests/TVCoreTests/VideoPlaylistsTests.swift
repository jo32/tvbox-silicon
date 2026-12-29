import Foundation
import Testing
@testable import TVCore

// Video playlists (#6024, #4690): titles, episodes and Cloud Files videos the viewer picks, kept per profile, played in
// their own order.

private let origin = URL(string: "https://one.example/a.json")!

private func title(_ id: String, _ name: String = "Title", origin: URL = origin) -> FavoriteVideo {
    FavoriteVideo(origin: origin, sourceKey: "src", sourceName: "Source", videoID: id, videoName: name, poster: nil, posterHeaders: [:], year: nil)
}

private func show(_ id: String, origin: URL = origin) -> FavoriteItem { .video(title(id, origin: origin)) }

private func episode(_ id: String, _ name: String, line: String = "Line 1", origin: URL = origin) -> FavoriteItem {
    .episode(FavoriteEpisode(video: title(id, origin: origin), episodeFlag: line, episodeName: name, episodeID: id + "-" + name))
}

private func file(_ id: String, drive: String = "drive") -> FavoriteItem {
    .cloud(FavoriteCloudFile(driveKey: drive, folderID: "folder", folderName: "Folder", fileID: id, fileName: id + ".mkv", size: 1))
}

/// What the player reports for an episode of a title it plays.
private func playing(_ id: String, _ name: String = "E1", line: String = "Line 1", origin: URL = origin) -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source", videoID: id, videoName: "Title", poster: nil,
                           episodeID: id + "-" + name, episodeName: name, episodeFlag: line)
}

@MainActor private func withPlaylists(compresses: Bool = false, _ body: (VideoPlaylists, UserDefaults) throws -> Void) throws {
    let suite = "video.playlists." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(VideoPlaylists(defaults: defaults, compresses: compresses), defaults)
}

@MainActor @Test func videoPlaylistsHoldTitlesEpisodesAndFilesInTheirOrder() throws {
    try withPlaylists { lists, _ in
        let id = try #require(lists.create(named: "  Weekend\nfilms ", fallback: "Video Playlist"))
        #expect(lists.playlist(id: id)?.name == "Weekend films")
        #expect(lists.add(show("1"), to: id) == .added)
        #expect(lists.add(episode("2", "E3"), to: id) == .added)
        #expect(lists.add(file("f"), to: id) == .added)
        // Added at the end, each once.
        #expect(lists.add(show("1"), to: id) == .alreadyThere)
        #expect(lists.playlist(id: id)?.items == [show("1"), episode("2", "E3"), file("f")])
        // Live channels and songs have their own lists.
        let channel = Channel(name: "News", group: "TV", url: URL(string: "https://live.example/1.m3u8")!)
        #expect(lists.add(.live(channel), to: id) == .unsupported)
        #expect(!VideoPlaylists.accepts(.live(channel)))
        #expect(lists.add(show("9"), to: "missing") == .notSaved)
        #expect(lists.contains(episode("2", "E3"), in: id))
        lists.remove(episode("2", "E3").key, from: id)
        #expect(lists.playlist(id: id)?.items == [show("1"), file("f")])
    }
}

@MainActor @Test func videoPlaylistsReadWhatTheyCanAndKeepTheSavedCopy() throws {
    try withPlaylists { _, defaults in
        let good = try String(data: JSONEncoder().encode(show("1")), encoding: .utf8)!
        // One playlist with an entry this build can't read (a newer kind) beside a good one, one damaged playlist,
        // and a repeated entry.
        let json = """
        [{"id":"p1","name":"Mine","created":0,"items":[\(good),{"future":{"x":1}},\(good)]},{"id":"p2","name":3},
         {"id":"p3","name":"Other","created":0,"items":[]}]
        """
        defaults.set(Data(json.utf8), forKey: VideoPlaylists.storageKey)
        let lists = VideoPlaylists(defaults: defaults, compresses: false)
        #expect(lists.playlists.map(\.id) == ["p1", "p3"])
        #expect(lists.playlist(id: "p1")?.items == [show("1")])
        // The saved copy is kept as it was, before a change here replaces the list.
        #expect(defaults.data(forKey: VideoPlaylists.unreadableKey) == Data(json.utf8))
        lists.rename("p3", to: "Renamed")
        #expect(defaults.data(forKey: VideoPlaylists.unreadableKey) == Data(json.utf8))
        // Something that isn't a list at all reads as none, and is kept too.
        let otherSuite = "video.playlists.bad." + UUID().uuidString, cleanSuite = "video.playlists.clean." + UUID().uuidString
        defer { [otherSuite, cleanSuite].forEach { UserDefaults().removePersistentDomain(forName: $0) } }
        let other = try #require(UserDefaults(suiteName: otherSuite))
        other.set(Data("not json".utf8), forKey: VideoPlaylists.storageKey)
        #expect(VideoPlaylists(defaults: other, compresses: false).playlists.isEmpty)
        #expect(other.data(forKey: VideoPlaylists.unreadableKey) == Data("not json".utf8))
        // A clean list keeps no copy.
        let clean = try #require(UserDefaults(suiteName: cleanSuite))
        let made = VideoPlaylists(defaults: clean, compresses: false)
        _ = made.create(named: "A", fallback: "B", with: [show("1")])
        _ = VideoPlaylists(defaults: clean, compresses: false)
        #expect(clean.object(forKey: VideoPlaylists.unreadableKey) == nil)
    }
}

@MainActor @Test func videoPlaylistsFollowASubscriptionsNewAddress() throws {
    try withPlaylists { lists, _ in
        let new = URL(string: "https://two.example/a.json")!
        let id = try #require(lists.create(named: "Moved", fallback: "Video Playlist",
                                           with: [show("1"), episode("2", "E1"), show("1", origin: new), file("f")]))
        _ = lists.start(id, at: 1)
        lists.moveOrigin(from: origin, to: new)
        // The old address's title became the one already there: kept once, where the first of them was.
        #expect(lists.playlist(id: id)?.items == [show("1", origin: new), episode("2", "E1", origin: new), file("f")])
        // The run follows its entry under the new key.
        #expect(lists.run?.itemKey == episode("2", "E1", origin: new).key)
        let list = try #require(lists.playlist(id: id)), current = try #require(lists.run?.itemKey)
        #expect(VideoPlaylists.step(in: list, current: current, ending: playing("2", "E1", origin: new), hasNextEpisode: true) == .next(file("f")))
    }
}

@Test func playbackEndPlaysThePlaylistsNextEntry() {
    func decide(_ step: VideoPlaylistStep, file: Bool = false, episode: Bool = false, auto: Bool = true, leaves: Bool = false) -> PlaybackEndDecision {
        PlaybackEnd.decision(hasNextFile: file, hasNextEpisode: episode, autoPlayNext: auto, leavesAtEnd: leaves, playlist: step)
    }
    #expect(decide(.next(show("1")), file: true, episode: true) == .nextInPlaylist)
    // A done playlist stays, or closes on Apple TV, instead of playing the title's next episode or the next file.
    #expect(decide(.finished, file: true, episode: true) == .stay)
    #expect(decide(.finished, episode: true, leaves: true) == .exit)
    // Within a whole title, and with no playlist at all, the end is the usual one.
    #expect(decide(.withinItem, episode: true) == .nextEpisode)
    #expect(decide(.notPlaylist, file: true, episode: true) == .nextFile)
    #expect(decide(.notPlaylist, leaves: true) == .exit)
    // Auto-play Next off: the player stays, playlist or not.
    #expect(decide(.next(show("1")), auto: false) == .stay)
}

private extension VideoPlaylist {
    /// `VideoPlaylists.step(in:)` with the entry at `current` playing.
    static func step(_ list: VideoPlaylist, current: Int, ending: PlaybackHistoryContext?, next: Bool) -> VideoPlaylistStep {
        VideoPlaylists.step(in: list, current: list.items[current].key, ending: ending, hasNextEpisode: next)
    }
}

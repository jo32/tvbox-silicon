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

/// What the player reports for a Cloud Files file (`PlaybackHistoryContext.favoriteItem()` reads the same fields).
private func playingFile(_ id: String, drive: String = "drive") -> PlaybackHistoryContext {
    PlaybackHistoryContext(origin: origin, sourceKey: CloudFiles.sourceKey, sourceName: "Drive", videoID: "folder", videoName: "Folder",
                           poster: nil, episodeID: id, episodeName: id + ".mkv", episodeFlag: drive)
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

@MainActor @Test func videoPlaylistsMoveEntriesByHand() throws {
    try withPlaylists { lists, _ in
        let id = try #require(lists.create(named: "Queue", fallback: "Video Playlist", with: [show("a"), show("b"), show("c")]))
        @MainActor func ids() -> [String] {
            (lists.playlist(id: id)?.items ?? []).map { item in
                guard case .video(let video) = item else { return "" }
                return video.videoID
            }
        }
        #expect(lists.move(show("c").key, in: id, to: 0))
        #expect(ids() == ["c", "a", "b"])
        #expect(lists.move(show("c").key, in: id, by: 1))
        #expect(ids() == ["a", "c", "b"])
        // Past either end is the end; no move is no change.
        #expect(lists.move(show("a").key, in: id, to: 99))
        #expect(ids() == ["c", "b", "a"])
        #expect(!lists.move(show("c").key, in: id, by: -1))
        #expect(!lists.move(show("zzz").key, in: id, to: 0))
        #expect(ids().count == 3)
    }
}

@MainActor @Test func videoPlaylistsNameBlankOnesAndKeepTheirLimits() throws {
    try withPlaylists { lists, _ in
        let first = try #require(lists.create(named: "   ", fallback: "Video Playlist"))
        let second = try #require(lists.create(named: "", fallback: "Video Playlist"))
        #expect(lists.playlist(id: first)?.name == "Video Playlist")
        #expect(lists.playlist(id: second)?.name == "Video Playlist 2")
        // Names are one line of at most 40 characters; a blank rename keeps the old name.
        lists.rename(first, to: String(repeating: "长", count: 60))
        #expect(lists.playlist(id: first)?.name.count == VideoPlaylists.maxNameLength)
        lists.rename(first, to: "  ")
        #expect(lists.playlist(id: first)?.name.count == VideoPlaylists.maxNameLength)
        // At most `maxPlaylists` playlists.
        while lists.playlists.count < VideoPlaylists.maxPlaylists { #expect(lists.create(named: "", fallback: "List") != nil) }
        #expect(lists.create(named: "One more", fallback: "List") == nil)
        #expect(lists.playlists.count == VideoPlaylists.maxPlaylists)
        // At most `maxItems` entries in one.
        let full = try #require(lists.playlists.last?.id)
        for index in 0..<VideoPlaylists.maxItems { #expect(lists.add(file("f\(index)"), to: full) == .added) }
        #expect(lists.add(file("more"), to: full) == .full)
        #expect(lists.playlist(id: full)?.items.count == VideoPlaylists.maxItems)
    }
}

@MainActor @Test func videoPlaylistsAreKeptPerDefaultsAndComeBack() throws {
    let suites = ["video.playlists.a." + UUID().uuidString, "video.playlists.b." + UUID().uuidString]
    let one = try #require(UserDefaults(suiteName: suites[0])), two = try #require(UserDefaults(suiteName: suites[1]))
    defer { suites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
    for compresses in [false, true] {
        one.removePersistentDomain(forName: suites[0]); two.removePersistentDomain(forName: suites[1])
        let lists = VideoPlaylists(defaults: one, compresses: compresses)
        let id = try #require(lists.create(named: "Mine", fallback: "Video Playlist", with: [show("1"), episode("1", "E2"), file("f")]))
        // Another profile's defaults see none of it.
        #expect(VideoPlaylists(defaults: two, compresses: compresses).playlists.isEmpty)
        let again = VideoPlaylists(defaults: one, compresses: compresses)
        #expect(again.playlists == lists.playlists)
        #expect(again.playlist(id: id)?.items.count == 3)
        // Apple TV keeps them compressed under their own key, the others as JSON.
        #expect((one.data(forKey: VideoPlaylists.compressedKey) != nil) == compresses)
        #expect((one.data(forKey: VideoPlaylists.storageKey) != nil) == !compresses)
        // Nothing goes to the standard defaults.
        #expect(UserDefaults.standard.object(forKey: VideoPlaylists.storageKey) == nil)
        // Deleting leaves nothing behind.
        again.delete(id)
        #expect(VideoPlaylists(defaults: one, compresses: compresses).playlists.isEmpty)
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

@Test func videoPlaylistEntriesKnowWhatPlaysThem() {
    // A whole title is any of its episodes, a saved episode that episode on any line, a file that file of its drive.
    #expect(show("1").plays(playing("1", "E5")))
    #expect(!show("1").plays(playing("2")))
    #expect(!show("1").plays(playing("1", origin: URL(string: "https://other.example/x.json")!)))
    #expect(episode("1", "E2").plays(playing("1", "E2", line: "Line 2")))
    #expect(!episode("1", "E2").plays(playing("1", "E3")))
    #expect(file("f").plays(playingFile("f")))
    #expect(!file("f").plays(playingFile("f", drive: "other")))
    #expect(!file("f").plays(playing("f")))
}

@Test func videoPlaylistStepsThroughItsEntries() {
    let list = VideoPlaylist(name: "Order", items: [episode("1", "E1"), show("2"), file("f"), episode("3", "E9")])
    // An episode goes on to the next entry, even when its title has a next episode.
    #expect(VideoPlaylist.step(list, current: 0, ending: playing("1", "E1"), next: true) == .next(show("2")))
    // A whole title plays its episodes first, and the next entry after its last.
    #expect(VideoPlaylist.step(list, current: 1, ending: playing("2", "E4"), next: true) == .withinItem)
    #expect(VideoPlaylist.step(list, current: 1, ending: playing("2", "E8"), next: false) == .next(file("f")))
    // The last entry finishes the playlist.
    #expect(VideoPlaylist.step(list, current: 3, ending: playing("3", "E9"), next: true) == .finished)
    // Something else ended: not the playlist's business.
    #expect(VideoPlaylist.step(list, current: 0, ending: playing("7"), next: false) == .notPlaylist)
    #expect(VideoPlaylist.step(list, current: 0, ending: nil, next: false) == .notPlaylist)
    // An entry that can't play (its source is gone) is passed over; none left finishes.
    #expect(VideoPlaylists.step(in: list, current: list.items[0].key, ending: playing("1", "E1"), hasNextEpisode: false,
                                isPlayable: { $0 != show("2") }) == .next(file("f")))
    #expect(VideoPlaylists.step(in: list, current: list.items[1].key, ending: playing("2"), hasNextEpisode: false,
                                isPlayable: { _ in false }) == .finished)
}

@MainActor @Test func videoPlaylistRunMovesOnAndStops() throws {
    try withPlaylists { lists, _ in
        let id = try #require(lists.create(named: "Run", fallback: "Video Playlist", with: [episode("1", "E1"), show("2"), file("f")]))
        #expect(lists.start(id, at: 5) == nil)
        #expect(lists.run == nil)
        #expect(lists.start(id) == episode("1", "E1"))
        let token = try #require(lists.run?.token)
        // An episode entry keeps the player from queueing its title's next episode; a whole title doesn't.
        #expect(lists.endsAtItem(playing("1", "E1")))
        #expect(!lists.endsAtItem(playing("9")))
        #expect(lists.step(afterEnding: playing("1", "E1"), hasNextEpisode: true) == .next(show("2")))
        #expect(!lists.endsAtItem(playing("2", "E1")))
        #expect(lists.step(afterEnding: playing("2", "E1"), hasNextEpisode: true) == .withinItem)
        #expect(lists.step(afterEnding: playing("2", "E9"), hasNextEpisode: false) == .next(file("f")))
        #expect(lists.endsAtItem(playingFile("f")))
        // Moving entries while it plays keeps its place.
        #expect(lists.move(file("f").key, in: id, to: 0))
        #expect(lists.step(afterEnding: playingFile("f"), hasNextEpisode: false) == .next(episode("1", "E1")))
        #expect(lists.isCurrent(token))
        // Playing something else ends the run; so does starting again, which gets a new token.
        #expect(lists.step(afterEnding: playing("7"), hasNextEpisode: false) == .notPlaylist)
        #expect(lists.run == nil)
        _ = lists.start(id, at: 2)
        #expect(!lists.isCurrent(token))
        // Deleting the playlist stops it.
        lists.delete(id)
        #expect(lists.run == nil)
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

/// The app's side can't run in a unit test, so this reads its source: every place a title, an episode or a file has
/// a Like menu offers Add to Video Playlist, the Favorites page shows the playlists, and the player's end goes on to
/// the next entry and doesn't queue past an episode entry.
@Test func videoPlaylistsAreReachableAndPlayOn() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }
    let controls = try source("App/FavoriteControls.swift")
    let menu = try #require(controls.range(of: "struct FavoriteMenuButton: View {"))
    let menuEnd = try #require(controls.range(of: "\n}\n", range: menu.upperBound..<controls.endIndex))
    #expect(controls[menu.upperBound..<menuEnd.lowerBound].contains("VideoPlaylistMenuItems(item: item)"))
    #expect(try source("App/SitesView.swift").contains(".contextMenu { VideoPlaylistMenuItems(item: videoFavorite()) }"))
    #expect(try source("App/CatalogPlaybackActions.swift").contains("VideoPlaylistMenuItems(item: context.favoriteItem())"))
    let favorites = try source("App/LiveView.swift")
    #expect(favorites.contains("VideoPlaylistSection(playlist: playlist"))
    #expect(favorites.contains("store.videoPlaylists.playlists.isEmpty"))
    let player = try source("App/PlayerView.swift")
    #expect(player.contains("store.videoPlaylists.step(afterEnding: channel.historyContext"))
    #expect(player.contains("case .nextInPlaylist: if case .next(let item) = playlist { store.playPlaylistEntry(item) }"))
    #expect(player.contains("store?.videoPlaylists.endsAtItem(channel.historyContext) != true"))
    // Kept per profile, beside the favorites, and moved with a subscription's new address.
    let store = try source("App/Store.swift")
    #expect(store.components(separatedBy: "videoPlaylists = VideoPlaylists(defaults: Self.qaLibraryDefaults(base:").count - 1 == 2)
    #expect(store.contains("videoPlaylists.moveOrigin(from: old, to: new)"))
}

@MainActor @Test func videoPlaylistsSayWhichHoldWhatPlays() throws {
    try withPlaylists { lists, _ in
        let item = playingFile("7").favoriteItem()
        #expect(lists.holding(item).isEmpty)
        let first = try #require(lists.create(named: "One", fallback: "Video Playlist", with: [item]))
        let second = try #require(lists.create(named: "Two", fallback: "Video Playlist", with: [show("1")]))
        #expect(lists.holding(item).map(\.id) == [first])
        #expect(lists.add(item, to: second) == .added)
        #expect(lists.holding(item).map(\.id) == [first, second])
        lists.remove(item.key, from: first)
        #expect(lists.holding(item).map(\.id) == [second])
    }
}

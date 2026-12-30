import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!
private let other = URL(string: "https://two.example/b.json")!

private func channel(_ name: String, url: String = "https://example.com/a.m3u8") -> Channel {
    Channel(name: name, group: "TV", url: URL(string: url)!)
}

private func video(_ id: String, origin: URL) -> FavoriteVideo {
    FavoriteVideo(origin: origin, sourceKey: "src", sourceName: "Source", videoID: id, videoName: id, poster: nil, posterHeaders: [:], year: nil)
}

private func episode(_ id: String, flag: String, name: String, episodeID: String) -> FavoriteEpisode {
    FavoriteEpisode(video: video(id, origin: origin), episodeFlag: flag, episodeName: name, episodeID: episodeID)
}

@Test @MainActor func legacyChannelFavoritesKeepTheirOrderAsLiveItems() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let saved = [channel("First"), channel("Second")]
    defaults.set(try JSONEncoder().encode(saved), forKey: "favorites")
    let favorites = Favorites(defaults: defaults)
    #expect(favorites.liveChannels.map(\.name) == ["First", "Second"])
    favorites.waitForPendingWrites()
    let document = try JSONDecoder().decode(FavoriteDocument.self, from: try #require(defaults.data(forKey: "favorites")))
    #expect(document.version == 2)
    #expect(Favorites(defaults: defaults).liveChannels.map(\.name) == ["First", "Second"])
}

/// Shows saved by the earlier list (`videoFavorites`, written by `VideoFavorite`) join Favorites once, newest first,
/// without their episode addresses; one unfavorited afterwards stays removed.
@Test @MainActor func showsFromTheEarlierListAreAdoptedOnce() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let site = Site(key: "movies", name: "Movies", type: 1, api: "https://api.example/movies", raw: ["key": .string("movies")])
    let other = Site(key: "shows", name: "Shows", type: 1, api: "https://api.example/shows", raw: ["key": .string("shows")])
    let video = Video(id: "42", name: "Series", poster: URL(string: "https://img.example/42.jpg"), year: "2024", remarks: "更新至10集",
                      synopsis: "Plot", episodes: [Episode(id: "0-0", name: "第1集", address: "https://cdn.example/1.m3u8?sign=x", flag: "line")])
    // Newest first, as the earlier list kept them.
    let earlier = [VideoFavorite(origin: origin, site: other, video: video), VideoFavorite(origin: origin, site: site, video: video)]
    defaults.set(try JSONEncoder().encode(earlier), forKey: "videoFavorites")

    let favorites = Favorites(defaults: defaults)
    let shows = favorites.items.compactMap { item -> FavoriteVideo? in if case .video(let show) = item { show } else { nil } }
    #expect(shows.map(\.sourceKey) == ["shows", "movies"])
    #expect(shows.allSatisfy { $0.videoName == "Series" && $0.year == "2024" && $0.poster == video.poster })
    favorites.waitForPendingWrites()
    #expect(String(decoding: try #require(defaults.data(forKey: "favorites")), as: UTF8.self).contains("m3u8") == false)

    favorites.toggle(.video(shows[0]))
    #expect(Favorites(defaults: defaults).items.count == 1)
}

@Test @MainActor func removingLiveSourcesDropsTheirFavoritesOnly() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let favorites = Favorites(defaults: defaults)
    var gone = channel("Gone", url: "https://example.com/gone.m3u8"); gone.sourceID = "removed"
    var kept = channel("Kept", url: "https://example.com/kept.m3u8"); kept.sourceID = "other"
    let legacy = channel("Legacy", url: "https://example.com/legacy.m3u8"), legacyKept = channel("LegacyKept", url: "https://example.com/legacykept.m3u8")
    for item in [gone, kept, legacy, legacyKept] { favorites.toggle(.live(item)) }
    favorites.removeLive(sourceIDs: ["removed"], channelIDs: [legacy.id])
    #expect(Set(favorites.liveChannels.map(\.name)) == ["Kept", "LegacyKept"])
}

@Test @MainActor func togglingAFavoriteInsertsItFirstAndRemovesTheSameItem() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let favorites = Favorites(defaults: defaults)
    let film = FavoriteItem.video(video("show", origin: origin))
    let song = FavoriteItem.music(MusicTrack(platform: .qq, songID: "9", title: "Song", artists: ["A"]))
    favorites.toggle(film)
    favorites.toggle(song)
    #expect(favorites.items.map(\.key) == [song.key, film.key])
    favorites.toggle(FavoriteItem.video(video("show", origin: origin)))
    #expect(!favorites.contains(film))
    #expect(favorites.contains(song))
    #expect(!favorites.contains(FavoriteItem.video(video("show", origin: other))))
}

private struct LegacyCloudFavorite: Decodable {
    let driveKey: String
    let folderID: String
    let folderName: String
    let fileID: String
    let fileName: String
    let size: Int64
}

@Test @MainActor func cloudFolderFavoritesStayDistinctAndRoundTrip() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    // Old backup/synced entries lack the optional field. Their old identity and kind stay unchanged.
    let legacy = Data(#"{"driveKey":"alist.server","folderID":"parent","folderName":"Parent","fileID":"same","fileName":"Movie.mp4","size":10}"#.utf8)
    let file = try JSONDecoder().decode(FavoriteCloudFile.self, from: legacy)
    #expect(file.isFolder == nil)
    #expect(FavoriteItem.cloud(file).key == "cloud|alist.server|same")
    #expect(!file.cloudFile.isFolder)
    #expect(VideoPlaylists.accepts(.cloud(file)))
    let folder = FavoriteCloudFile(driveKey: file.driveKey, folderID: file.folderID, folderName: file.folderName,
                                   fileID: "folder-entry", fileName: "Movie.mp4", size: 0, isFolder: true)
    let item = FavoriteItem.cloud(folder)
    #expect(item.kind == .cloud)
    #expect(item.key == "cloud|alist.server|folder-entry")
    var oldReader = folder
    oldReader.isFolder = nil
    #expect(item.matches(.cloud(oldReader)), "Older builds must compute the same iCloud and folder membership key")
    #expect(!item.matches(.cloud(file)))
    #expect(folder.cloudFile.isFolder)
    #expect(folder.cloudFile.kind == .folder)
    #expect(!folder.cloudFile.isPlayable)
    let legacyReader = try JSONDecoder().decode(LegacyCloudFavorite.self, from: JSONEncoder().encode(folder))
    #expect(legacyReader.driveKey == folder.driveKey)
    #expect(legacyReader.fileID == folder.fileID)
    #expect(!VideoPlaylists.accepts(item))
    var other = folder
    other.driveKey = "alist.other"
    #expect(!item.matches(.cloud(other)))
    let favorites = Favorites(defaults: defaults)
    favorites.toggle(.cloud(file))
    favorites.toggle(item)
    let first = try #require(favorites.createFolder(named: "First", with: [item]))
    let second = try #require(favorites.createFolder(named: "Second"))
    favorites.setItem(item, inFolder: first, false)
    favorites.setItem(item, inFolder: second, true)
    let restored = Favorites(defaults: defaults)
    #expect(restored.items.contains(item))
    #expect(restored.contains(.cloud(file)))
    #expect(!restored.isInFolder(item, first))
    #expect(restored.isInFolder(item, second))
    restored.toggle(item)
    #expect(restored.contains(.cloud(file)))
    #expect(!restored.contains(item))
}

/// Change Source on a dead favorite (#4775): the new source's copy takes the old one's place, pin and
/// folder included, and a copy already favorited elsewhere folds into that place instead of doubling.
@Test @MainActor func replacingAFavoriteKeepsItsPlacePinAndFolder() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let favorites = Favorites(defaults: defaults)
    let first = FavoriteItem.video(video("first", origin: origin))
    let dead = FavoriteItem.video(video("show", origin: origin))
    let last = FavoriteItem.video(video("last", origin: origin))
    for item in [last, dead, first] { favorites.toggle(item) }
    favorites.pin(dead)
    let folder = try #require(favorites.createFolder(named: "Anime", with: [dead]))
    let moved = FavoriteItem.video(video("show", origin: other))
    #expect(favorites.replace(dead, with: moved))
    #expect(favorites.items.map(\.key) == [first.key, moved.key, last.key])
    #expect(favorites.pins == [moved.key])
    #expect(favorites.folder(id: folder)?.keys == [moved.key])
    #expect(Favorites(defaults: defaults).items.map(\.key) == [first.key, moved.key, last.key])
    // The same copy favorited elsewhere folds into the replaced place; a stranger replaces nothing.
    favorites.toggle(first)
    favorites.toggle(first)
    #expect(favorites.replace(moved, with: first))
    #expect(favorites.items.map(\.key) == [first.key, last.key])
    #expect(!favorites.replace(dead, with: last))
    #expect(!favorites.replace(first, with: first))
}

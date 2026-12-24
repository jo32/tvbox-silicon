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

@Test @MainActor func videoAndEpisodeFavoritesStayIndependentAndIgnoreEpisodeIndex() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    let film = FavoriteItem.video(video("show", origin: origin))
    let first = FavoriteItem.episode(episode("show", flag: "m3u8", name: "第1集", episodeID: "0-0"))
    let renamedIndex = FavoriteItem.episode(episode("show", flag: "m3u8", name: "第1集", episodeID: "4-2"))
    let otherEpisode = FavoriteItem.episode(episode("show", flag: "m3u8", name: "第2集", episodeID: "0-1"))
    favorites.toggle(film)
    favorites.toggle(first)
    #expect(favorites.contains(film))
    #expect(favorites.contains(renamedIndex))
    #expect(!favorites.contains(otherEpisode))
    favorites.toggle(renamedIndex)
    #expect(favorites.contains(film))
    #expect(!favorites.contains(first))
}

@Test @MainActor func musicAndCloudFavoritesUseTheirOwnIdentity() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    let song = MusicTrack(platform: .qq, songID: "9", title: "Song", artists: ["A"])
    var retitled = song
    retitled.title = "Other title"
    favorites.toggle(.music(song))
    #expect(favorites.contains(.music(retitled)))
    let file = FavoriteCloudFile(driveKey: "quark", folderID: "folder", folderName: "Folder", fileID: "file", fileName: "a.mp4", size: 10)
    var resized = file
    resized.size = 99
    favorites.toggle(.cloud(file))
    #expect(favorites.contains(.cloud(resized)))
    var otherDrive = file
    otherDrive.driveKey = "uc"
    #expect(!favorites.contains(.cloud(otherDrive)))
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

@Test @MainActor func roomFavoritesMatchByAddress() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    let room = channel("Host", url: "bilibili-live://room/42")
    let renamed = Channel(name: "New title", group: "TV", url: URL(string: "bilibili-live://room/42")!)
    favorites.toggle(.live(room))
    #expect(favorites.contains(.live(renamed)))
}

@Test func historyFavoriteIsTheVideoOrTheCloudFile() {
    var context = PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "show", videoName: "Show", poster: nil, episodeID: "0-0", episodeName: "第1集", episodeFlag: "m3u8")
    let entry = PlaybackHistoryEntry(context: context, position: 12, duration: 0, updatedAt: Date())
    let item = entry.favoriteItem()
    #expect(item.matches(.video(video("show", origin: origin))))
    // Moving on to another episode or line of the same show keeps matching the same video favorite.
    let later = PlaybackHistoryEntry(
        context: PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "show", videoName: "Show", poster: nil, episodeID: "1-4", episodeName: "第5集", episodeFlag: "other"),
        position: 30, duration: 100, updatedAt: Date()
    )
    #expect(later.favoriteItem().matches(item))
    context = PlaybackHistoryContext(origin: URL(string: "tvbox-files://quark")!, sourceKey: CloudFiles.sourceKey, sourceName: "Quark", videoID: "folder", videoName: "Folder", poster: nil, episodeID: "file", episodeName: "a.mp4", episodeFlag: "quark")
    let cloud = PlaybackHistoryEntry(context: context, position: 1, duration: 0, updatedAt: Date()).favoriteItem()
    #expect(cloud.kind == .cloud)
}

@Test func episodeResumeUsesOnlyTheMatchingHistoryEpisode() {
    let saved = episode("show", flag: "m3u8", name: "第1集", episodeID: "0-0")
    let matching = PlaybackHistoryEntry(context: saved.historyContext(), position: 40, duration: 100, updatedAt: Date())
    var otherContext = saved.historyContext()
    otherContext = PlaybackHistoryContext(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "show", videoName: "Show", poster: nil, episodeID: "0-1", episodeName: "第2集", episodeFlag: "m3u8")
    let other = PlaybackHistoryEntry(context: otherContext, position: 80, duration: 100, updatedAt: Date())
    #expect(saved.resumePosition(in: [matching]) == 40)
    #expect(saved.resumePosition(in: [other]) == 0)
    let finished = PlaybackHistoryEntry(context: saved.historyContext(), position: 100, duration: 100, updatedAt: Date())
    #expect(saved.resumePosition(in: [finished]) == 0)
}

@Test @MainActor func likedSongsListNewestFirstAndSurviveAReload() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let favorites = Favorites(defaults: defaults)
    let first = MusicTrack(platform: .qq, songID: "1", title: "First", artists: ["A"])
    let second = MusicTrack(platform: .netease, songID: "2", title: "Second", artists: ["B"])
    favorites.toggle(.music(first))
    favorites.toggle(.music(second))
    #expect(favorites.musicTracks.map(\.title) == ["Second", "First"])
    #expect(Favorites(defaults: defaults).musicTracks.map(\.id) == [second.id, first.id])
    favorites.toggle(.music(second))
    #expect(favorites.musicTracks.map(\.title) == ["First"])
}

@Test @MainActor func emptyKindsStayEmptyUntilSomethingIsSaved() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    favorites.toggle(.video(video("show", origin: origin)))
    #expect(favorites.items(.video).count == 1)
    #expect(favorites.items(.episode).isEmpty)
    #expect(favorites.items(.music).isEmpty)
    #expect(favorites.items(.cloud).isEmpty)
    #expect(favorites.items(.live).isEmpty)
}

@Test @MainActor func filterKindsAreThoseSavedInSectionOrder() {
    let favorites = Favorites(defaults: UserDefaults(suiteName: "favorites." + UUID().uuidString)!)
    #expect(favorites.kinds.isEmpty)
    favorites.toggle(.music(MusicTrack(platform: .qq, songID: "9", title: "Song", artists: ["A"])))
    favorites.toggle(.video(video("show", origin: origin)))
    favorites.toggle(.live(channel("News")))
    favorites.toggle(.video(video("other", origin: origin)))
    #expect(favorites.kinds == [.live, .video, .music])
    favorites.toggle(.live(channel("News")))
    #expect(favorites.kinds == [.video, .music])
}

@Test func listingVideoKeepsPosterTransportHeaders() throws {
    let poster = URL(string: "https://img.example/art/@2x.jpg")!
    let headers = ["Referer": "https://cdn.example/", "User-Agent": "Example Agent", "Cookie": "id=1"]
    let saved = FavoriteVideo(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "show", videoName: "Show", poster: poster, posterHeaders: headers, year: "2024")
    let listing = try #require(saved.listingVideo())
    let plain = try #require(PosterResource(address: poster.absoluteString, origin: origin))
    #expect(listing.poster == plain.url)
    #expect(listing.posterHeaders == headers)
    #expect(listing.id == "show")
    #expect(listing.name == "Show")
    #expect(listing.year == "2024")
    let bare = FavoriteVideo(origin: origin, sourceKey: "src", sourceName: "Source", videoID: "show", videoName: "Show", poster: poster, posterHeaders: [:], year: nil)
    let withoutHeaders = try #require(bare.listingVideo())
    #expect(withoutHeaders.poster == plain.url)
    #expect(withoutHeaders.posterHeaders.isEmpty)
}

/// Liked albums and playlists (#720) keep their own list, newest first, and survive a relaunch. The favorites
/// document stays as it was, so an older build still reads it.
@Test @MainActor func likedAlbumsAndPlaylistsAreKeptApartFromTheFavoritesDocument() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "a1", title: "Album", subtitle: "Artist")
    let playlist = MusicCollection(kind: .playlist, platform: .netease, collectionID: "p1", title: "Playlist")
    let favorites = Favorites(defaults: defaults)
    favorites.toggle(.live(channel("News")))
    favorites.toggle(album)
    favorites.toggle(playlist)
    #expect(favorites.musicCollections.map(\.id) == [playlist.id, album.id])
    #expect(favorites.contains(album))

    let reopened = Favorites(defaults: defaults)
    #expect(reopened.musicCollections.map(\.id) == [playlist.id, album.id])
    #expect(reopened.items.count == 1)
    let document = try JSONDecoder().decode(FavoriteDocument.self, from: try #require(defaults.data(forKey: "favorites")))
    #expect(document.items.count == 1)

    reopened.toggle(album)
    #expect(Favorites(defaults: defaults).musicCollections.map(\.id) == [playlist.id])
    #expect(!Favorites(defaults: defaults).contains(album))
}

/// A song liked without a cover gets the one found when it plays (#3865): Liked Songs and later launches show it, the
/// list keeps its order and its synced values, and the copy goes when the song is unliked.
@Test @MainActor func likedSongsKeepTheCoverFoundForThemOnThisDevice() throws {
    let suite = "favorites." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let favorites = Favorites(defaults: defaults)
    let bare = MusicTrack(platform: .qq, songID: "00471z", title: "传奇", artists: ["李健"], album: "似水流年", duration: 294)
    let other = MusicTrack(platform: .qq, songID: "1", title: "Other", artists: ["A"])
    favorites.toggle(.music(bare))
    favorites.toggle(.music(other))
    let synced = favorites.syncValues

    var wider = bare
    wider.ids[.netease] = "167850"
    wider.artwork = URL(string: "https://p1.music.126.net/a.jpg?param=300y300")
    #expect(favorites.widen(wider))
    #expect(!favorites.widen(wider), "nothing new the second time")
    #expect(favorites.musicTracks.map(\.id) == [other.id, bare.id])
    #expect(favorites.musicTracks.last?.artwork == wider.artwork)
    #expect(favorites.liked(bare).ids[.netease] == "167850")
    #expect(favorites.syncValues == synced, "not a change for iCloud, which would move it to the top elsewhere")
    #expect(Favorites(defaults: defaults).liked(bare).artwork == wider.artwork)

    // A song that isn't liked keeps nothing.
    var stranger = MusicTrack(platform: .qq, songID: "x", title: "X", artists: ["B"])
    stranger.artwork = wider.artwork
    #expect(!favorites.widen(stranger))

    favorites.toggle(.music(bare))
    favorites.toggle(.music(bare))
    #expect(favorites.liked(bare).artwork == nil, "liked again, it starts from the saved copy")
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

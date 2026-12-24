import Foundation
import Testing
@testable import TVCore

private func shelfVideo(_ id: String, title: String, source: String) -> FavoriteVideo {
    FavoriteVideo(origin: URL(string: "https://example.invalid/catalog.json")!, sourceKey: source,
                  sourceName: source, videoID: id, videoName: title, poster: nil, posterHeaders: [:], year: nil)
}

@Test func favoriteShelfWatchedTiesAndUnknownPinsKeepListOrder() throws {
    let video = shelfVideo("1", title: "First", source: "B")
    let episode = FavoriteItem.episode(FavoriteEpisode(video: video, episodeFlag: "main", episodeName: "A chapter", episodeID: "2"))
    let title = FavoriteItem.video(video)
    let other = FavoriteItem.video(shelfVideo("2", title: "Other", source: "A"))
    let items = [episode, title, other]
    let scope = try #require(episode.watchScope)
    #expect(title.watchScope == scope)
    let watched = [scope: Date(timeIntervalSince1970: 100)]
    #expect(Favorites.arranged(items, sort: .watched, watched: watched) == items)
    #expect(Favorites.arranged(items, sort: .watched, pins: ["missing", other.key, other.key], watched: watched) == [other, episode, title])
    #expect(Favorites.matching(items, "A chapter") == [episode])
}

@Test func favoriteSourceGroupsKeepFirstSeenGroupAndItemOrder() {
    let first = FavoriteItem.video(shelfVideo("1", title: "First", source: "B"))
    let second = FavoriteItem.video(shelfVideo("2", title: "Second", source: "A"))
    let third = FavoriteItem.video(shelfVideo("3", title: "Third", source: "B"))
    let groups = FavoriteSourceGroup.make([first, second, third])
    #expect(groups.map(\.name) == ["B", "A"])
    #expect(groups.map(\.items) == [[first, third], [second]])
    #expect(FavoriteSourceGroup.make([]).isEmpty)
}

@Test func mergingFavoriteFoldersPrefersIDToNameAndKeepsEmptyNewFolders() {
    let date = Date(timeIntervalSince1970: 100)
    let sameName = FavoriteFolder(id: "a", name: "Old name", created: date, keys: ["a"])
    let sameID = FavoriteFolder(id: "b", name: "New name", created: date, keys: ["b", "common"])
    let backup = FavoriteFolder(id: "b", name: "Old name", created: .distantPast, keys: ["common", "c"])
    let empty = FavoriteFolder(id: "c", name: "Empty", created: date)
    let merged = Favorites.mergedFolders([sameID, sameName], [backup, empty])
    #expect(merged == [sameName, FavoriteFolder(id: "b", name: "New name", created: date, keys: ["b", "common", "c"]), empty])
    #expect(Favorites.cleanFolderName(" \n" + String(repeating: "界", count: 41) + "\t").count == 40)
    #expect(Favorites.cleanFolderName(" \n\t").isEmpty)
}


@Test func mergingFavoriteFoldersDeduplicatesOnlyNewKeys() {
    let date = Date(timeIntervalSince1970: 100)
    let local = FavoriteFolder(id: "folder", name: "Local", created: date, keys: ["A"])
    let backup = FavoriteFolder(id: "folder", name: "Backup", created: .distantPast, keys: ["B", "B", "A", "C", "B"])
    let expected = FavoriteFolder(id: "folder", name: "Local", created: date, keys: ["A", "B", "C"])
    #expect(Favorites.mergedFolders([local], [backup]) == [expected])
    // Existing entries are not cleaned up as a side effect of importing new keys.
    var existing = local
    existing.keys = ["A", "A"]
    var expectedExisting = expected
    expectedExisting.keys = ["A", "A", "B", "C"]
    #expect(Favorites.mergedFolders([existing], [backup]) == [expectedExisting])
    // A completely new folder is still added exactly as supplied.
    #expect(Favorites.mergedFolders([], [backup]) == [backup])
}

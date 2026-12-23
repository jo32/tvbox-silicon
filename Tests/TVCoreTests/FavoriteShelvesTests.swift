import Foundation
import Testing
@testable import TVCore

private let origin = URL(string: "https://one.example/a.json")!

private func show(_ id: String, _ name: String, source: String = "Source", origin: URL = origin) -> FavoriteItem {
    .video(FavoriteVideo(origin: origin, sourceKey: source.lowercased(), sourceName: source, videoID: id, videoName: name, poster: nil, posterHeaders: [:], year: nil))
}

@MainActor private func withFavorites(_ body: (Favorites, UserDefaults) throws -> Void) throws {
    let suite = "favorites.shelves." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(Favorites(defaults: defaults), defaults)
}

/// Pinned favorites lead every order, the latest pinned first; the rest follow the chosen order (#7190, #4657).
@Test func favoritesArrangePinsFirstThenBySort() {
    let a = show("1", "Banana", source: "Zed"), b = show("2", "apple", source: "Alpha"), c = show("3", "Cherry", source: "Alpha")
    let items = [a, b, c] // newest first
    #expect(Favorites.arranged(items, sort: .added).map(\.title) == ["Banana", "apple", "Cherry"])
    #expect(Favorites.arranged(items, sort: .name).map(\.title) == ["apple", "Banana", "Cherry"])
    #expect(Favorites.arranged(items, sort: .source).map(\.title) == ["apple", "Cherry", "Banana"])
    #expect(Favorites.arranged(items, sort: .name, pins: [c.key, a.key]).map(\.title) == ["Cherry", "Banana", "apple"])
    // Watched titles first, the latest on top; never-watched ones keep the list's order after them.
    let watched = [c.watchScope!: Date(timeIntervalSince1970: 100), b.watchScope!: Date(timeIntervalSince1970: 200)]
    #expect(Favorites.arranged(items, sort: .watched, watched: watched).map(\.title) == ["apple", "Cherry", "Banana"])
}

/// The page's search finds titles as typed, and by pinyin or initials as the Sources page's search does (#7271).
@Test func favoritesSearchByTitleAndPinyin() {
    let items = [show("1", "玩偶姐姐"), show("2", "三体"), show("3", "Friends")]
    #expect(Favorites.matching(items, "").count == 3)
    #expect(Favorites.matching(items, "三").map(\.title) == ["三体"])
    #expect(Favorites.matching(items, "santi").map(\.title) == ["三体"])
    #expect(Favorites.matching(items, "wo").map(\.title) == ["玩偶姐姐"])
    #expect(Favorites.matching(items, "friend").map(\.title) == ["Friends"])
    #expect(Favorites.matching(items, "zzz").isEmpty)
}

/// Pins and folders are saved under their own keys: the favorites list an older build reads stays exactly as it was.
@Test @MainActor func pinsAndFoldersLiveApartFromTheFavoritesList() throws {
    try withFavorites { favorites, defaults in
        let a = show("1", "A"), b = show("2", "B")
        favorites.toggle(a); favorites.toggle(b)
        let before = try #require(defaults.data(forKey: "favorites"))
        var pinChanges = 0, folderChanges = 0
        favorites.onPinsChange = { pinChanges += 1 }
        favorites.onFoldersChange = { folderChanges += 1 }

        favorites.pin(a)
        let id = try #require(favorites.createFolder(named: "  Anime  ", with: [b]))
        favorites.setItem(a, inFolder: id, true)
        #expect(favorites.isPinned(a))
        #expect(favorites.folder(id: id)?.name == "Anime")
        #expect(favorites.folder(id: id)?.keys == [b.key, a.key])
        #expect(pinChanges == 1 && folderChanges == 2)
        #expect(defaults.data(forKey: "favorites") == before)
        // An older build's decoder sees the same document.
        let document = try JSONDecoder().decode(FavoriteDocument.self, from: try #require(defaults.data(forKey: "favorites")))
        #expect(document.items.map(\.key) == [b.key, a.key])

        let reopened = Favorites(defaults: defaults)
        #expect(reopened.pins == [a.key])
        #expect(reopened.folders.map(\.name) == ["Anime"])

        // Unliking takes it out of its pin and folders; the folder stays.
        favorites.toggle(a)
        #expect(favorites.pins.isEmpty)
        #expect(favorites.folder(id: id)?.keys == [b.key])
        favorites.renameFolder(id, to: "Shows")
        favorites.deleteFolder(id)
        #expect(favorites.folders.isEmpty)
        #expect(favorites.items.map(\.key) == [b.key])
        #expect(favorites.createFolder(named: "   ") == nil)
    }
}

/// A subscription's new address moves its favorites' pins and folder places too (#982).
@Test @MainActor func movingAnOriginRekeysPinsAndFolders() throws {
    try withFavorites { favorites, _ in
        let moved = URL(string: "https://new.example/a.json")!
        let a = show("1", "A")
        favorites.toggle(a)
        favorites.pin(a)
        let id = try #require(favorites.createFolder(named: "F", with: [a]))
        favorites.moveOrigin(from: origin, to: moved)
        let renamed = show("1", "A", origin: moved)
        #expect(favorites.pins == [renamed.key])
        #expect(favorites.folder(id: id)?.keys == [renamed.key])
    }
}

/// iCloud: folders arrive in the order they were made; pins in their places.
@Test @MainActor func foldersAndPinsAdoptSyncedValues() throws {
    try withFavorites { favorites, _ in
        let early = FavoriteFolder(id: "x", name: "Early", created: Date(timeIntervalSince1970: 1), keys: ["k"])
        let late = FavoriteFolder(id: "y", name: "Late", created: Date(timeIntervalSince1970: 2))
        var changes = 0
        favorites.onFoldersChange = { changes += 1 }
        favorites.adoptFolders([late, early])
        #expect(favorites.folders.map(\.id) == ["x", "y"])
        #expect(changes == 0)
        favorites.adoptPins(["b", "a"])
        #expect(favorites.pinSyncValues == ["b": 0, "a": 1])
    }
}

/// Backups carry folders and pins; Merge adds a backup's to this device's, Replace takes the backup's, and a backup
/// from before them leaves this device's alone.
@Test @MainActor func backupsKeepFoldersAndPins() throws {
    try withFavorites { favorites, _ in
        let a = show("1", "A"), b = show("2", "B")
        favorites.toggle(a); favorites.toggle(b)
        let local = try #require(favorites.createFolder(named: "Mine", with: [a], now: Date(timeIntervalSince1970: 10)))
        favorites.pin(a)
        let backupFolders = [FavoriteFolder(id: "other", name: "Mine", created: Date(timeIntervalSince1970: 5), keys: [b.key]),
                             FavoriteFolder(id: "new", name: "New", created: Date(timeIntervalSince1970: 20))]
        favorites.restoreShelves(folders: nil, pins: nil, replace: true)
        #expect(favorites.folders.count == 1 && favorites.pins == [a.key])
        favorites.restoreShelves(folders: backupFolders, pins: [b.key], replace: false)
        #expect(favorites.folders.map(\.name) == ["Mine", "New"])
        #expect(favorites.folder(id: local)?.keys == [a.key, b.key])
        #expect(favorites.pins == [a.key, b.key])
        favorites.restoreShelves(folders: backupFolders, pins: [], replace: true)
        #expect(favorites.folders.map(\.id) == ["other", "new"])
        #expect(favorites.pins.isEmpty)

        var backup = ProfileBackup(id: "main", name: "Main")
        backup.favoriteFolders = backupFolders
        backup.favoritePins = [b.key]
        let decoded = try JSONDecoder().decode(ProfileBackup.self, from: try JSONEncoder().encode(backup))
        #expect(decoded.favoriteFolders == backupFolders && decoded.favoritePins == [b.key])
        let older = try JSONDecoder().decode(ProfileBackup.self, from: Data(#"{"id":"main","name":"Main"}"#.utf8))
        #expect(older.favoriteFolders == nil && older.favoritePins == nil)
    }
}

/// Several favorites go in a folder, leave it, or leave the list as one change each (#8922, #8885).
@Test @MainActor func favoritesChangeTogether() throws {
    try withFavorites { favorites, _ in
        let a = show("1", "A"), b = show("2", "B"), c = show("3", "C")
        for item in [a, b, c] { favorites.toggle(item) }
        let id = try #require(favorites.createFolder(named: "F", with: [b]))
        favorites.pin(a)
        var changes = 0, folderChanges = 0
        favorites.onChange = { changes += 1 }
        favorites.onFoldersChange = { folderChanges += 1 }
        favorites.add([a, b, c], toFolder: id)
        #expect(favorites.folder(id: id)?.keys == [b.key, a.key, c.key] && folderChanges == 1)
        favorites.add([a], toFolder: id)
        #expect(folderChanges == 1)
        favorites.take([c], outOfFolder: id)
        #expect(favorites.folder(id: id)?.keys == [b.key, a.key] && favorites.items.count == 3)
        favorites.remove([a, c])
        #expect(favorites.items.map(\.key) == [b.key] && changes == 1)
        #expect(favorites.pins.isEmpty && favorites.folder(id: id)?.keys == [b.key])
        favorites.remove([a])
        #expect(changes == 1)
    }
}

/// Watch Now's row shows the chosen folder's favorites (#8396), and everything again without it or when it is empty.
@Test @MainActor func watchNowShowsTheChosenFolder() throws {
    try withFavorites { favorites, defaults in
        let a = show("1", "A"), b = show("2", "B")
        favorites.toggle(a); favorites.toggle(b)
        let id = try #require(favorites.createFolder(named: "F", with: [a]))
        #expect(Favorites.home(favorites.items, folder: favorites.homeFolder).count == 2)
        favorites.setHomeFolder(id)
        #expect(Favorites.home(favorites.items, folder: favorites.homeFolder).map(\.key) == [a.key])
        #expect(Favorites(defaults: defaults).homeFolder?.id == id)
        favorites.take([a], outOfFolder: id)
        #expect(Favorites.home(favorites.items, folder: favorites.homeFolder).count == 2)
        favorites.deleteFolder(id)
        #expect(favorites.homeFolderID == nil)
    }
}

/// The source's category says what a title is; a genre with 剧 in its name doesn't make it a series.
@Test func favoriteTypesFromCategories() {
    let cases: [(String, FavoriteType?)] = [
        ("国产剧", .series), ("电视剧,剧情,爱情", .series), ("韓劇", .series), ("动作片", .movie), ("电影,动画", .movie), ("剧情片", .movie),
        ("喜剧片", .movie), ("日韩动漫", .anime), ("剧场版", .movie), ("大陆综艺", .variety), ("纪录片", .documentary), ("短剧", .short),
        ("剧情,喜剧", nil), ("2024,大陆,连续剧", .series), ("TV Series", .series), ("", nil), ("folder", nil),
    ]
    for (category, type) in cases { #expect(FavoriteType(category: category) == type, "\(category)") }
    #expect(FavoriteType(category: nil) == nil)
}

/// By Type: the types in their own order, what isn't known last; types follow a subscription to its new address.
@Test @MainActor func favoritesGroupByType() throws {
    try withFavorites { favorites, defaults in
        let a = show("1", "A"), b = show("2", "B"), c = show("3", "C")
        for item in [a, b, c] { favorites.toggle(item) }
        favorites.setTypes([a.watchScope!: .movie, c.watchScope!: .series, "gone": .anime])
        #expect(favorites.types.count == 2)
        let groups = FavoriteTypeGroup.make(favorites.items, types: favorites.types)
        #expect(groups.map(\.type) == [.series, .movie, nil])
        #expect(groups.map { $0.items.map(\.title) } == [["C"], ["A"], ["B"]])
        #expect(Favorites(defaults: defaults).types == favorites.types)
        favorites.moveOrigin(from: origin, to: URL(string: "https://two.example/a.json")!)
        #expect(FavoriteTypeGroup.make(favorites.items, types: favorites.types).map(\.type) == [.series, .movie, nil])
    }
}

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

/// Watch Now's row has Discover's favorites too (#11881): many saved videos don't push them out, and a title in both shows once.
@Test func homeRowTakesTurnsBetweenSourceAndDiscoverFavorites() {
    let saved = [show("1", "A"), show("2", "B"), show("3", "C")]
    let row = HomeFavorite.row(saved, movies: [FollowedTitle(id: 7, name: "B"), FollowedTitle(id: 8, name: "M")], series: [FollowedShow(id: 8, name: "S")])
    #expect(row.map(\.id) == [saved[0].id, "discover|movie:8", "discover|tv:8", saved[1].id, saved[2].id])
}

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

/// Unliking by any path leaves the pin and the folders too, as `toggle` and `remove` already did:
/// a live channel dropped with its subscription, a song unstarred by its server (`setLiked`), and
/// songs unliked in bulk. Kept favorites keep theirs.
@Test @MainActor func everyUnlikePathForgetsPinsAndFolders() throws {
    try withFavorites { favorites, _ in
        var gone = Channel(name: "Gone", group: "TV", url: URL(string: "https://example.com/gone.m3u8")!)
        gone.sourceID = "removed"
        var kept = Channel(name: "Kept", group: "TV", url: URL(string: "https://example.com/kept.m3u8")!)
        kept.sourceID = "other"
        let liveGone = FavoriteItem.live(gone), liveKept = FavoriteItem.live(kept)
        let starred = MusicTrack(platform: .qq, songID: "1", title: "Starred", artists: ["A"])
        let bulk = MusicTrack(platform: .qq, songID: "2", title: "Bulk", artists: ["A"])
        let songKept = MusicTrack(platform: .qq, songID: "3", title: "Kept Song", artists: ["A"])
        favorites.toggle(liveGone); favorites.toggle(liveKept)
        favorites.setLiked(starred, true)
        _ = favorites.like([bulk, songKept])
        let all = [liveGone, liveKept, .music(starred), .music(bulk), .music(songKept)]
        for item in all { favorites.pin(item) }
        let folder = try #require(favorites.createFolder(named: "F", with: all))
        #expect(favorites.pins.count == 5 && favorites.folder(id: folder)?.keys.count == 5)

        favorites.removeLive(sourceIDs: ["removed"])
        favorites.setLiked(starred, false)
        #expect(favorites.unlike([bulk]) == 1)

        let remaining = [liveKept.key, FavoriteItem.music(songKept).key]
        #expect(Set(favorites.pins) == Set(remaining))
        #expect(Set(favorites.folder(id: folder)?.keys ?? []) == Set(remaining))
        #expect(Set(favorites.items.map(\.key)) == Set(remaining))
    }
}

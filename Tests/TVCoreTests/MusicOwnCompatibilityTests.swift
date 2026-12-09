import Foundation
import Testing
@testable import TVCore

/// Liked songs of the listener's own servers and folders (#4817, #4860) against what an older build reads: the
/// favorites list on the device, its iCloud copy and backups. The `Old…` types below read JSON the way a build without
/// the `server` and `local` platforms does (their `MusicPlatform` and `FavoriteItem` as they were), so any own song
/// reaching one of those containers would make the whole container unreadable there.
@MainActor struct MusicOwnCompatibilityTests {
    private enum OldPlatform: String, Codable { case qq, netease, migu, kuwo, ext }

    private struct OldTrack: Decodable {
        var id: String
        var title: String
        var ids: [OldPlatform: String]
    }

    /// Any value, read and dropped: the other favorite kinds, which this test leaves alone.
    private struct Anything: Decodable { init(from decoder: Decoder) throws {} }

    private enum OldItem: Decodable {
        case live(Anything), video(Anything), episode(Anything), music(OldTrack), cloud(Anything)
    }

    private struct OldDocument: Decodable { var version: Int; var items: [OldItem] }
    private struct OldRecord: Decodable { var value: OldItem?; var stamp: Date }
    private struct OldLedger: Decodable { var records: [String: OldRecord] }
    private struct OldBackupProfile: Decodable { var favorites: [OldItem] }

    private let catalog = MusicTrack(platform: .qq, songID: "1", title: "Catalog", artists: ["A"])
    private let older = MusicTrack(platform: .netease, songID: "2", title: "Older", artists: ["B"])
    private let served = MusicTrack(platform: .server, songID: MusicServerRef.encode(server: "S1", id: "tr-1"), title: "Served", artists: ["C"])
    private let file = MusicTrack(platform: .local, songID: "f-1", title: "File", artists: ["D"])

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "own-compat." + UUID().uuidString)! }

    /// The list as liked one by one: the newest at the top.
    private func liked(_ defaults: UserDefaults) -> Favorites {
        let favorites = Favorites(defaults: defaults)
        for track in [older, served, catalog, file] { favorites.toggle(.music(track)) }
        return favorites
    }

    @Test func anOwnSongInTheFavoritesDocumentBreaksAnOlderBuild() throws {
        // What the first version of this branch saved: an older build reads none of the list.
        let mixed = try JSONEncoder().encode(FavoriteDocument(version: 2, items: [.music(catalog), .music(served)]))
        #expect(throws: (any Error).self) { try JSONDecoder().decode(OldDocument.self, from: mixed) }
        let plain = try JSONEncoder().encode(FavoriteDocument(version: 2, items: [.music(catalog)]))
        #expect(try JSONDecoder().decode(OldDocument.self, from: plain).items.count == 1)
    }

    @Test func theDeviceListKeepsOwnSongsApart() throws {
        let store = defaults()
        let favorites = liked(store)
        #expect(favorites.musicTracks.map(\.title) == ["File", "Catalog", "Served", "Older"])
        // An older build (or this device after a downgrade) reads the favorites document whole, without the own songs.
        let old = try JSONDecoder().decode(OldDocument.self, from: try #require(store.data(forKey: "favorites")))
        #expect(old.items.compactMap { if case .music(let track) = $0 { track.title } else { nil } } == ["Catalog", "Older"])
        // They come back between the others, in the order they were liked.
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["File", "Catalog", "Served", "Older"])
        // Unliking the last own song leaves no own list behind.
        favorites.unlike([served, file])
        #expect(store.data(forKey: "favoriteOwnSongs") == nil)
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["Catalog", "Older"])
    }

    @Test func ownSongsSavedInTheListMoveOutOfIt() throws {
        let store = defaults()
        store.set(try JSONEncoder().encode(FavoriteDocument(version: 2, items: [.music(catalog), .music(served), .music(older)])), forKey: "favorites")
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["Catalog", "Served", "Older"])
        _ = try JSONDecoder().decode(OldDocument.self, from: try #require(store.data(forKey: "favorites")))
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["Catalog", "Served", "Older"])
    }

    @Test func theICloudFavoritesKeyHasNoOwnSongs() throws {
        let favorites = liked(defaults())
        var ledger = CloudSyncLedger<FavoriteItem>()
        ledger.note(favorites.syncValues, now: Date())
        let payload = try #require(CloudSync.encode(ledger))
        let json = try #require(try (payload as NSData).decompressed(using: .lzfse) as Data)
        let old = try JSONDecoder().decode(OldLedger.self, from: json)
        #expect(Set(old.records.compactMap { if case .music(let track)? = $0.value.value { track.title } else { nil } }) == ["Catalog", "Older"])
        // The own songs go under their own key, which older builds never ask for.
        #expect(Set(favorites.ownSongSyncValues.values.map(\.title)) == ["Served", "File"])
    }

    @Test func syncKeepsOwnSongsInTheirPlaces() throws {
        let favorites = liked(defaults())
        let now = Date()
        // Another device liked a catalog song since: it goes to the top, the own songs stay where they were.
        let fresh = MusicTrack(platform: .kuwo, songID: "9", title: "Fresh", artists: ["E"])
        favorites.adopt([CloudSyncItem(id: FavoriteItem.music(fresh).key, value: .music(fresh), stamp: now),
                         CloudSyncItem(id: FavoriteItem.music(catalog).key, value: .music(catalog), stamp: now.addingTimeInterval(-60)),
                         CloudSyncItem(id: FavoriteItem.music(older).key, value: .music(older), stamp: now.addingTimeInterval(-120))])
        #expect(favorites.musicTracks.map(\.title) == ["Fresh", "File", "Catalog", "Served", "Older"])
        // Another device liked a song of the same server and unliked the file: the new one at the top.
        let more = MusicTrack(platform: .server, songID: MusicServerRef.encode(server: "S1", id: "tr-2"), title: "More", artists: ["C"])
        favorites.adoptOwnSongs([CloudSyncItem(id: FavoriteItem.music(more).key, value: more, stamp: now),
                                 CloudSyncItem(id: FavoriteItem.music(served).key, value: served, stamp: now.addingTimeInterval(-90))])
        #expect(favorites.musicTracks.map(\.title) == ["More", "Fresh", "Catalog", "Served", "Older"])
    }

    private func library(_ store: UserDefaults) -> BackupLibrary {
        BackupLibrary(defaults: store, playback: store,
                      history: PlaybackHistory(file: FileManager.default.temporaryDirectory.appending(path: "own-\(UUID().uuidString).json"), defaults: store))
    }

    @Test func backupsCarryOwnSongsInAFieldOfTheirOwn() throws {
        let store = defaults()
        _ = liked(store)
        let backup = library(store).snapshot(Profile.main, subscriptions: [])
        let data = try JSONEncoder().encode(backup)
        // An older build reads the favorites without the own songs, which sit in a field it skips.
        let old = try JSONDecoder().decode(OldBackupProfile.self, from: data)
        #expect(old.favorites.count == 2)
        #expect(backup.ownSongs?.map(\.title) == ["File", "Served"])
        // Restored on a fresh device, in their places.
        let fresh = library(defaults())
        _ = fresh.restore(try JSONDecoder().decode(ProfileBackup.self, from: data), subscriptions: [], mode: .replace)
        #expect(fresh.favorites.musicTracks.map(\.title) == ["File", "Catalog", "Served", "Older"])
        // A backup from before own songs were kept leaves this device's own songs, even on Replace.
        var plain = backup
        plain.ownSongs = nil; plain.favoritesOrder = nil
        _ = fresh.restore(plain, subscriptions: [], mode: .replace)
        #expect(Set(fresh.favorites.musicTracks.map(\.title)) == ["File", "Catalog", "Served", "Older"])
    }
}

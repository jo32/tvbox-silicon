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

    @Test func theDeviceListKeepsOwnSongsApart() throws {
        let store = defaults()
        let favorites = liked(store)
        #expect(favorites.musicTracks.map(\.title) == ["File", "Catalog", "Served", "Older"])
        favorites.waitForPendingWrites()
        // An older build (or this device after a downgrade) reads the favorites document whole, without the own songs.
        let old = try JSONDecoder().decode(OldDocument.self, from: try #require(store.data(forKey: "favorites")))
        #expect(old.items.compactMap { if case .music(let track) = $0 { track.title } else { nil } } == ["Catalog", "Older"])
        // They come back between the others, in the order they were liked.
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["File", "Catalog", "Served", "Older"])
        // Unliking the last own song leaves no own list behind.
        favorites.unlike([served, file])
        favorites.waitForPendingWrites()
        #expect(store.data(forKey: "favoriteOwnSongs") == nil)
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["Catalog", "Older"])
    }

    @Test func ownSongsSavedInTheListMoveOutOfIt() throws {
        let store = defaults()
        store.set(try JSONEncoder().encode(FavoriteDocument(version: 2, items: [.music(catalog), .music(served), .music(older)])), forKey: "favorites")
        let favorites = Favorites(defaults: store)
        #expect(favorites.musicTracks.map(\.title) == ["Catalog", "Served", "Older"])
        favorites.waitForPendingWrites()
        _ = try JSONDecoder().decode(OldDocument.self, from: try #require(store.data(forKey: "favorites")))
        #expect(Favorites(defaults: store).musicTracks.map(\.title) == ["Catalog", "Served", "Older"])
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

}

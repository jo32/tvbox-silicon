import Foundation
import Testing
@testable import TVCore

/// The favorites in the profile's `UserDatabase`: copied from their defaults keys once, the keys left as they
/// were, and the keys again when the file can't be opened or read.
@MainActor struct FavoritesDatabaseTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "favorites-db-\(UUID().uuidString)", directoryHint: .isDirectory)
        init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
        var database: URL { UserDatabase.url(folder: url) }
    }

    private final class Suite {
        let name = "favorites-db." + UUID().uuidString
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: name)! }
        deinit { defaults.removePersistentDomain(forName: name) }
    }

    private func channel(_ name: String) -> Channel {
        Channel(name: name, group: "TV", url: URL(string: "https://example.com/\(name).m3u8")!)
    }

    private let catalog = MusicTrack(platform: .qq, songID: "1", title: "Catalog", artists: ["A"])
    private let served = MusicTrack(platform: .server, songID: MusicServerRef.encode(server: "S1", id: "tr-1"), title: "Served", artists: ["C"])

    /// Every defaults key as a build before the database left it, own songs apart with their order.
    private func seedLegacy(_ defaults: UserDefaults) throws {
        let first = FavoriteItem.live(channel("First")), song = FavoriteItem.music(catalog), own = FavoriteItem.music(served)
        defaults.set(try JSONEncoder().encode(FavoriteDocument(version: 2, items: [song, first])), forKey: "favorites")
        defaults.set(try JSONEncoder().encode(FavoriteOwnDocument(tracks: [served], order: [song.key, own.key, first.key])),
                     forKey: "favoriteOwnSongs")
        let album = MusicCollection(kind: .album, platform: .qq, collectionID: "a1", title: "Album")
        defaults.set(try JSONEncoder().encode([album]), forKey: "favoriteMusicCollections")
        defaults.set(try JSONEncoder().encode([album.id]), forKey: "favoriteMusicCollectionsOrder")
        defaults.set(try JSONEncoder().encode([MusicLikedArtist(name: "Adele", liked: Date(timeIntervalSince1970: 10))]),
                     forKey: "favoriteMusicArtists")
        defaults.set([first.key], forKey: "favoritePins")
        defaults.set(try JSONEncoder().encode([FavoriteFolder(id: "f1", name: "Mine", created: Date(timeIntervalSince1970: 5), keys: [first.key])]),
                     forKey: "favoriteFolders")
        defaults.set(["scope": FavoriteType.movie.rawValue], forKey: "favoriteTypes")
        defaults.set("f1", forKey: "favoriteHomeFolder")
    }

    @Test func theDefaultsKeysAreCopiedOnceAndLeftAsTheyWere() throws {
        let folder = Folder(), suite = Suite()
        try seedLegacy(suite.defaults)
        let legacy = suite.defaults.data(forKey: "favorites")

        let favorites = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(favorites.usesDatabase)
        // The own song is back between the others, where its order had it.
        #expect(favorites.items.map(\.key) == [FavoriteItem.music(catalog).key, FavoriteItem.music(served).key,
                                               FavoriteItem.live(channel("First")).key])
        #expect(favorites.musicCollections.map(\.title) == ["Album"])
        #expect(favorites.orderedMusicCollections.map(\.title) == ["Album"])
        #expect(favorites.musicArtists.map(\.name) == ["Adele"])
        #expect(favorites.pins == [FavoriteItem.live(channel("First")).key])
        #expect(favorites.folders.map(\.name) == ["Mine"])
        #expect(favorites.types == ["scope": .movie])
        #expect(favorites.homeFolderID == "f1")
        // An older build still finds its keys, exactly as they were.
        #expect(suite.defaults.data(forKey: "favorites") == legacy)

        // Changes go to the rows, not the keys.
        favorites.toggle(.live(channel("Second")))
        favorites.pin(.live(channel("Second")))
        #expect(suite.defaults.data(forKey: "favorites") == legacy)
        #expect(suite.defaults.stringArray(forKey: "favoritePins")?.count == 1)

        // Not copied again, even when the keys change afterwards (an older build ran in between).
        suite.defaults.set(try JSONEncoder().encode(FavoriteDocument(version: 2, items: [.live(channel("Stale"))])), forKey: "favorites")
        let reopened = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(reopened.liveChannels.map(\.name) == ["Second", "First"])
        #expect(reopened.pins.first == FavoriteItem.live(channel("Second")).key)
        #expect(reopened.musicTracks.map(\.title) == ["Catalog", "Served"])
    }

    @Test func everyListRoundTripsThroughTheRows() throws {
        let folder = Folder(), suite = Suite()
        let favorites = Favorites(defaults: suite.defaults, database: folder.database)
        favorites.toggle(.music(catalog))
        favorites.toggle(.music(served))
        let album = MusicCollection(kind: .album, platform: .qq, collectionID: "a1", title: "Album")
        favorites.toggle(album)
        favorites.toggle(artist: MusicLikedArtist(name: "Adele", liked: Date(timeIntervalSince1970: 10)))
        let mine = try #require(favorites.createFolder(named: "Mine", with: [.music(catalog)]))
        favorites.setHomeFolder(mine)
        favorites.pin(.music(catalog))
        // A fuller copy of the catalog song, kept beside the list.
        var fuller = catalog
        fuller.artwork = URL(string: "https://img.example/cover.jpg")
        #expect(favorites.widen(fuller))
        #expect(favorites.persistenceError == nil)
        #expect(suite.defaults.data(forKey: "favorites") == nil)

        let reopened = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(reopened.items.map(\.key) == favorites.items.map(\.key))
        #expect(reopened.musicCollections == [album])
        #expect(reopened.musicArtists.map(\.name) == ["Adele"])
        #expect(reopened.folders.map(\.id) == [mine])
        #expect(reopened.homeFolderID == mine)
        #expect(reopened.pins == [FavoriteItem.music(catalog).key])
        #expect(reopened.liked(catalog).artwork == fuller.artwork)

        // Unliking the last own song and clearing the home folder take their rows away.
        reopened.toggle(.music(served))
        reopened.setHomeFolder(nil)
        let again = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(again.musicTracks.map(\.title) == ["Catalog"])
        #expect(again.homeFolderID == nil)
    }

    @Test func aKeyThatCannotBeReadKeepsTheFavoritesOnTheirKeys() throws {
        let folder = Folder(), suite = Suite()
        // A document this build can't read whole is not an empty list: nothing is copied or noted.
        suite.defaults.set(Data(#"{"version":3,"items":[{"future":{}}]}"#.utf8), forKey: "favorites")
        let favorites = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(!favorites.usesDatabase)
        #expect(favorites.items.isEmpty)
        favorites.toggle(.live(channel("First")))
        #expect(Favorites(defaults: suite.defaults).liveChannels.map(\.name) == ["First"])
        // The copy is tried again at the next launch, from the keys as they now stand.
        let reopened = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(reopened.usesDatabase)
        #expect(reopened.liveChannels.map(\.name) == ["First"])
    }

    @Test func aFileThatWentIsMadeAgainWithEverythingHeld() throws {
        let folder = Folder(), suite = Suite()
        let favorites = Favorites(defaults: suite.defaults, database: folder.database)
        favorites.toggle(.live(channel("First")))
        favorites.toggle(.music(served))
        // The folder goes (Caches cleared on Apple TV, the profile's folder removed): the next save writes
        // everything held into a new file, instead of the one row that changed.
        try FileManager.default.removeItem(at: folder.url)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        favorites.toggle(.live(channel("Second")))
        #expect(favorites.usesDatabase)
        let reopened = Favorites(defaults: suite.defaults, database: folder.database)
        #expect(reopened.liveChannels.map(\.name) == ["Second", "First"])
        #expect(reopened.musicTracks.map(\.title) == ["Served"])
    }

    @Test func withoutADatabaseTheKeysAreKeptAsBefore() throws {
        let suite = Suite()
        let favorites = Favorites(defaults: suite.defaults)
        #expect(!favorites.usesDatabase)
        favorites.toggle(.music(served))
        favorites.toggle(.music(catalog))
        favorites.waitForPendingWrites()
        #expect(suite.defaults.data(forKey: "favoriteOwnSongs") != nil)
        #expect(Favorites(defaults: suite.defaults).musicTracks.map(\.title) == ["Catalog", "Served"])
    }
}

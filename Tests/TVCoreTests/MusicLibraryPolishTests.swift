import Foundation
import Testing
@testable import TVCore

// Own playlists, likes and the library made easier to manage: several songs at once (#2022, #4486), liked artists
// (#5389), Liked Songs sorted and grouped (#5536), and iCloud sync of all of it (#1982, #4851).

@MainActor private final class PolishCloud: CloudValueStore {
    var values: [String: Data] = [:]
    var dictionaryRepresentation: [String: Any] { values }
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { values[key] = data }
    func synchronize() -> Bool { true }
}

private func defaults() -> UserDefaults { UserDefaults(suiteName: "polish." + UUID().uuidString)! }

private func song(_ title: String, _ id: String, artists: [String] = ["A"], album: String? = nil) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: title, artists: artists, album: album, duration: 200)
}

/// A song as catalogs list them, with IDs and a cover address that don't compress away.
private func catalogSong(_ index: Int) -> MusicTrack {
    func noise(_ length: Int) -> String { String((0..<length).map { _ in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".randomElement()! }) }
    var track = MusicTrack(platform: .qq, songID: noise(14), title: "歌曲名字 \(index)", artists: ["歌手 \(index % 80)", "Guest \(index % 7)"],
                           album: "专辑 \(index % 150)", duration: Double(180 + index % 120),
                           artwork: URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(noise(14)).jpg"))
    track.ids[.netease] = String(Int.random(in: 100_000...99_999_999))
    track.qqSongID = String(Int.random(in: 100_000...999_999_999))
    track.albumIDs = [.qq: noise(14)]
    track.evidence = ["same title", "same artist", "length within 2 s"]
    return track
}

/// One device's playlists and likes, synced as the store wires them.
@MainActor private final class LibraryDevice {
    let playlists: MusicPlaylists
    let favorites: Favorites
    let sync: CloudSync
    init(_ cloud: PolishCloud, budget: Int = MusicPlaylistSync.budget) {
        let store = defaults()
        playlists = MusicPlaylists(defaults: store)
        favorites = Favorites(defaults: store)
        sync = CloudSync(cloud: cloud, directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), defaults: store)
        let playlists = playlists, favorites = favorites
        sync.register("musicPlaylists", current: { playlists.syncValues(budget: budget) }, apply: { playlists.adopt($0) })
        sync.register("musicCollections", current: { favorites.collectionSyncValues }, apply: { favorites.adoptCollections($0) })
        sync.register("musicArtists", current: { favorites.artistSyncValues }, apply: { favorites.adoptArtists($0) })
    }
}

@MainActor @Test func severalSongsLeaveOrMoveBetweenPlaylistsAtOnce() {
    let playlists = MusicPlaylists(defaults: defaults())
    var changes = 0
    playlists.onChange = { changes += 1 }
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3")
    let from = playlists.create(name: "From", fallback: "", tracks: [a, b, c])
    let to = playlists.create(name: "To", fallback: "", tracks: [b])
    #expect(changes == 2)

    // B is already there: only A is added, and both leave the first playlist.
    #expect(playlists.move([a, b], from: from.id, to: to.id) == 1)
    #expect(playlists.playlist(from.id)?.tracks == [c])
    #expect(playlists.playlist(to.id)?.tracks == [b, a])
    #expect(playlists.move([c], from: from.id, to: from.id) == 0)
    #expect(playlists.move([c], from: from.id, to: "missing") == 0)
    #expect(playlists.playlist(from.id)?.tracks == [c])

    #expect(playlists.remove([b.id, a.id, "x"], from: to.id) == 2)
    #expect(playlists.playlist(to.id)?.tracks.isEmpty == true)
    #expect(playlists.remove([b.id], from: to.id) == 0)
    // Every change the listener made, and none that did nothing.
    #expect(changes == 5)
}

@MainActor @Test func severalSongsAreLikedAndUnlikedInOneSave() {
    let favorites = Favorites(defaults: defaults())
    var changes = 0
    favorites.onChange = { changes += 1 }
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3")
    favorites.toggle(.music(b))
    #expect(favorites.like([a, b, c, a]) == 2)
    // New likes at the top, in the order picked; B kept its place.
    #expect(favorites.musicTracks == [a, c, b])
    #expect(favorites.like([b]) == 0)
    #expect(favorites.unlike([a, b, song("X", "9")]) == 2)
    #expect(favorites.musicTracks == [c])
    #expect(favorites.unlike([a]) == 0)
    #expect(changes == 3)
}

@MainActor @Test func likedArtistsAreKeptOnceAndSurviveARestart() {
    let store = defaults()
    let favorites = Favorites(defaults: store)
    var changes = 0
    favorites.onArtistsChange = { changes += 1 }
    favorites.toggle(artist: MusicLikedArtist(name: " 周杰伦 "))
    favorites.toggle(artist: MusicLikedArtist(name: "Taylor Swift"))
    #expect(favorites.contains(artist: "周杰伦"))
    // The same artist however wide or cased their name.
    #expect(favorites.contains(artist: "Ｔａｙｌｏｒ Ｓｗｉｆｔ") && favorites.contains(artist: "taylor swift"))
    let picture = URL(string: "https://example.com/ts.jpg")!
    favorites.setArtwork(picture, forArtist: "Taylor Swift")
    favorites.setArtwork(picture, forArtist: "Taylor Swift")
    let reopened = Favorites(defaults: store)
    #expect(reopened.musicArtists.map(\.name) == ["Taylor Swift", "周杰伦"])
    #expect(reopened.musicArtists.first?.artwork == picture)
    favorites.toggle(artist: MusicLikedArtist(name: "TAYLOR SWIFT"))
    #expect(favorites.musicArtists.map(\.name) == ["周杰伦"])
    #expect(changes == 4)
}

@MainActor @Test func likedArtistsTravelInBackups() throws {
    let favorites = Favorites(defaults: defaults())
    favorites.toggle(artist: MusicLikedArtist(name: "Adele"))
    var backup = ProfileBackup(id: Profile.mainID, name: "")
    backup.musicArtists = favorites.musicArtists
    let decoded = try JSONDecoder().decode(ProfileBackup.self, from: JSONEncoder().encode(backup))
    #expect(decoded.musicArtists?.map(\.name) == ["Adele"])
    // A backup from before liked artists leaves this device's alone.
    let old = try JSONDecoder().decode(ProfileBackup.self, from: Data(#"{"id":"main","name":""}"#.utf8))
    #expect(old.musicArtists == nil)
    favorites.restore([], collections: [], artists: old.musicArtists)
    #expect(favorites.musicArtists.map(\.name) == ["Adele"])
}

@MainActor @Test func playlistsSavedBeforeSyncStillLoad() throws {
    let json = #"[{"id":"p","name":"Old","tracks":[],"created":700000000}]"#
    let decoded = try JSONDecoder().decode([MusicPlaylist].self, from: Data(json.utf8))
    #expect(decoded.first?.name == "Old" && decoded.first?.songsElsewhere == false)
    // And a playlist made here is written as before.
    let written = try String(decoding: JSONEncoder().encode(MusicPlaylist(name: "New")), as: UTF8.self)
    #expect(!written.contains("songsElsewhere"))
}

@MainActor @Test func playlistsReachTheOtherDeviceAndRenamesAndDeletionsFollow() {
    let cloud = PolishCloud()
    let phone = LibraryDevice(cloud), mac = LibraryDevice(cloud)
    let a = song("A", "1"), b = song("B", "2")
    let road = phone.playlists.create(name: "Road", fallback: "", tracks: [a, b])
    phone.sync.flush(); mac.sync.flush()
    #expect(mac.playlists.playlists.map(\.name) == ["Road"])
    #expect(mac.playlists.playlist(road.id)?.tracks == [a, b])
    #expect(mac.playlists.playlist(road.id)?.songsElsewhere == false)

    mac.playlists.rename(road.id, to: "Drive")
    mac.playlists.remove(a, from: road.id)
    let evening = mac.playlists.create(name: "Evening", fallback: "", tracks: [a])
    mac.sync.flush(); phone.sync.flush()
    #expect(phone.playlists.playlists.map(\.name) == ["Evening", "Drive"])
    #expect(phone.playlists.playlist(road.id)?.tracks == [b])

    phone.playlists.delete(evening.id)
    phone.sync.flush(); mac.sync.flush()
    #expect(mac.playlists.playlists.map(\.name) == ["Drive"])
}

@MainActor @Test func aPlaylistTooBigForICloudSendsItsNameAndNeverEmptiesTheOriginal() {
    let cloud = PolishCloud()
    // Room for a few songs only.
    let phone = LibraryDevice(cloud, budget: 900), mac = LibraryDevice(cloud, budget: 900)
    let big = phone.playlists.create(name: "Big", fallback: "", tracks: (0..<20).map { song("S\($0)", "s\($0)") })
    let small = phone.playlists.create(name: "Small", fallback: "", tracks: [song("One", "o1")])
    phone.sync.flush(); mac.sync.flush()
    // The newest fits; the big one comes by name.
    #expect(mac.playlists.playlist(small.id)?.tracks.count == 1)
    #expect(mac.playlists.playlist(big.id)?.tracks.isEmpty == true)
    #expect(mac.playlists.playlist(big.id)?.songsElsewhere == true)

    // Songs added to it on the Mac stay there and don't replace the phone's twenty.
    mac.playlists.add([song("Mac", "m1")], to: big.id)
    mac.playlists.rename(big.id, to: "Huge")
    mac.sync.flush(); phone.sync.flush()
    #expect(phone.playlists.playlist(big.id)?.name == "Huge")
    #expect(phone.playlists.playlist(big.id)?.tracks.count == 20)
    #expect(mac.playlists.playlist(big.id)?.tracks.map(\.title) == ["Mac"])
}

@MainActor @Test func playlistsKeepWithinICloudRoomWhateverTheirSize() throws {
    let playlists = MusicPlaylists(defaults: defaults())
    // 3,000 songs in 12 playlists: more than iCloud takes.
    for list in 0..<12 { playlists.create(name: "List \(list)", fallback: "", tracks: (0..<250).map { catalogSong(list * 250 + $0) }) }
    let values = playlists.syncValues()
    var ledger = CloudSyncLedger<MusicPlaylistSync>()
    ledger.note(values, now: Date())
    let data = try #require(CloudSync.encode(ledger))
    let synced = values.values.compactMap(\.tracks).map(\.count).reduce(0, +)
    #expect(data.count <= CloudSync.valueLimit)
    #expect(values.count == 12)
    #expect(synced >= 1500)
    // Diagnostics are left at home.
    let bare = values.values.compactMap(\.tracks).joined().allSatisfy { $0.evidence.isEmpty }
    #expect(bare)
    print("playlists sync: \(synced) of 3000 songs, \(data.count) bytes compressed")
}

@MainActor @Test func likedAlbumsAndArtistsSyncNewestFirst() {
    let cloud = PolishCloud()
    let phone = LibraryDevice(cloud), tv = LibraryDevice(cloud)
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "1", title: "Fantasy", subtitle: "周杰伦")
    let list = MusicCollection(kind: .playlist, platform: .netease, collectionID: "2", title: "Night")
    phone.favorites.toggle(album)
    phone.favorites.toggle(artist: MusicLikedArtist(name: "周杰伦"))
    phone.sync.flush(); tv.sync.flush()
    tv.favorites.toggle(list)
    tv.favorites.toggle(artist: MusicLikedArtist(name: "Adele"))
    tv.sync.flush(); phone.sync.flush()
    #expect(phone.favorites.musicCollections.map(\.title) == ["Night", "Fantasy"])
    #expect(phone.favorites.musicArtists.map(\.name) == ["Adele", "周杰伦"])
    phone.favorites.toggle(album)
    phone.favorites.toggle(artist: MusicLikedArtist(name: "Adele"))
    phone.sync.flush(); tv.sync.flush()
    #expect(tv.favorites.musicCollections.map(\.title) == ["Night"])
    #expect(tv.favorites.musicArtists.map(\.name) == ["周杰伦"])
}

@Test func likedSongsSortAndGroupByTitleArtistAndAlbum() {
    let tracks = [
        song("晴天", "1", artists: ["周杰伦"], album: "叶惠美"),
        song("Love Story", "2", artists: ["Taylor Swift"], album: "Fearless"),
        song("稻香", "3", artists: ["周杰伦"], album: "魔杰座"),
        song("Anti-Hero", "4", artists: ["Taylor Swift", "Bleachers"]),
        song("Hello", "5", artists: ["Adele"], album: "25"),
    ]
    // As liked: one group, untouched.
    #expect(MusicLikedArrangement.groups(tracks, order: .added).map { $0.tracks.map(\.title) } == [tracks.map(\.title)])
    // By title, Chinese by its pinyin: daoxiang, qingtian.
    #expect(MusicLikedArrangement.groups(tracks, order: .title).first?.tracks.map(\.title) == ["Anti-Hero", "稻香", "Hello", "Love Story", "晴天"])
    let byArtist = MusicLikedArrangement.groups(tracks, order: .artist)
    #expect(byArtist.map(\.title) == ["Adele", "Taylor Swift", "周杰伦"])
    #expect(byArtist.last?.tracks.map(\.title) == ["稻香", "晴天"])
    let byAlbum = MusicLikedArrangement.groups(tracks, order: .album)
    #expect(byAlbum.map(\.title) == ["25", "Fearless", "魔杰座", "叶惠美", L10n.text("Unknown Album")])
    #expect(byAlbum.last?.tracks.map(\.title) == ["Anti-Hero"])
    // Narrowed to one artist, a guest included.
    let bleachers = MusicLikedArtist.key("Bleachers")
    #expect(MusicLikedArrangement.groups(tracks, order: .added, artist: bleachers).first?.tracks.map(\.title) == ["Anti-Hero"])
    #expect(MusicLikedArrangement.groups(tracks, order: .title, artist: "nobody").isEmpty)
    // The artist filter's choices: the most liked first.
    let artists = MusicLikedArrangement.artists(in: tracks)
    #expect(artists.map(\.name) == ["Taylor Swift", "周杰伦", "Adele", "Bleachers"])
    #expect(artists.map(\.count) == [2, 2, 1, 1])
}

/// Apple TV stops an app whose user defaults pass 1 MB, and an 800-song playlist synced from the phone stopped the TV app
/// at every launch (#6152): the TV keeps its playlists compressed, and an older JSON copy moves over on the next save.
@MainActor @Test func appleTVKeepsAnEightHundredSongPlaylistCompressed() throws {
    let store = defaults()
    let songs = (0..<800).map(catalogSong).map(\.syncCopy)
    let json = try JSONEncoder().encode([MusicPlaylist(name: "Old", tracks: songs)])
    store.set(json, forKey: "musicPlaylists")

    // A version before the fix saved JSON: it still opens.
    let tv = MusicPlaylists(defaults: store, compresses: true)
    #expect(tv.playlists.first?.tracks.count == 800)

    tv.create(name: "Imported", fallback: "", tracks: songs)
    let packed = try #require(store.data(forKey: "musicPlaylists.lzfse"))
    #expect(store.data(forKey: "musicPlaylists") == nil)
    // Two 800-song lists: about 0.5 MB as JSON each, far under the limit compressed.
    #expect(json.count > 200_000)
    #expect(packed.count < MusicPlaylists.Storage.compressedLimit / 2)
    print("800 songs: JSON \(json.count) bytes; two lists compressed \(packed.count) bytes")

    let again = MusicPlaylists(defaults: store, compresses: true)
    #expect(again.playlists.map(\.name) == ["Imported", "Old"])
    #expect(again.playlists.allSatisfy { $0.tracks == songs })

    // Elsewhere the playlists stay JSON, as before.
    let phone = defaults()
    MusicPlaylists(defaults: phone, compresses: false).create(name: "Mine", fallback: "", tracks: songs)
    #expect(phone.data(forKey: "musicPlaylists") != nil)
    #expect(phone.data(forKey: "musicPlaylists.lzfse") == nil)
}

/// Liked songs are kept in the favorites list in user defaults, and grow without bound: 4,000 of them are well over 1 MB
/// of JSON, past what tvOS allows an app's defaults in all. Apple TV keeps them compressed like playlists (#6152), and an
/// older JSON copy moves over once, when the list first opens.
@MainActor @Test func appleTVKeepsFourThousandLikedSongsCompressed() throws {
    let store = defaults()
    // Songs as iCloud sync brings them from the phone (`syncCopy`: without the merge notes).
    let songs = (0..<4000).map(catalogSong).map(\.syncCopy)
    let json = try JSONEncoder().encode(FavoriteDocument(version: 2, items: songs.map { .music($0) }))
    store.set(json, forKey: "favorites")
    let bare = song("Bare", "bare-1")
    store.set(try JSONEncoder().encode(FavoriteOwnDocument(tracks: [], order: [])), forKey: "favoriteOwnSongs")

    // A version before the fix saved JSON: it still opens, and moves to the compressed keys at once.
    let tv = Favorites(defaults: store, compresses: true)
    #expect(tv.musicTracks.count == 4000)
    #expect(store.data(forKey: "favorites") == nil)
    #expect(store.data(forKey: "favoriteOwnSongs") == nil)
    let packed = try #require(store.data(forKey: "favorites.lzfse"))
    #expect(json.count > 1_000_000)
    #expect(packed.count < Favorites.Storage.compressedLimit)
    print("4,000 liked songs: JSON \(json.count) bytes; compressed \(packed.count) bytes")

    // Likes and fuller copies made on the TV save compressed too, and read back in their order.
    tv.toggle(.music(bare))
    var fuller = bare
    fuller.artwork = URL(string: "https://example.com/cover.jpg")
    #expect(tv.widen(fuller))
    #expect(store.data(forKey: "favoriteMusicWidened") == nil)
    #expect(store.data(forKey: "favoriteMusicWidened.lzfse") != nil)
    let again = Favorites(defaults: store, compresses: true)
    #expect(again.musicTracks.map(\.id) == [bare.id] + songs.map(\.id))
    #expect(again.musicTracks.first?.artwork == fuller.artwork)

    // Elsewhere favorites stay JSON, as before.
    let phone = defaults()
    Favorites(defaults: phone, compresses: false).like(songs)
    #expect(phone.data(forKey: "favorites") != nil)
    #expect(phone.data(forKey: "favorites.lzfse") == nil)
}

/// Liked albums, their order and liked artists are kept compressed on Apple TV too (#6299): they were the last
/// favorites lists still saved as plain JSON there. An older build's JSON copies move over once, at first open.
@MainActor @Test func appleTVKeepsLikedAlbumsAndArtistsCompressed() throws {
    let store = defaults()
    let album = MusicCollection(kind: .album, platform: .qq, collectionID: "a1", title: "Album", subtitle: "Artist")
    let playlist = MusicCollection(kind: .playlist, platform: .netease, collectionID: "p1", title: "Playlist")
    store.set(try JSONEncoder().encode([playlist, album]), forKey: "favoriteMusicCollections")
    store.set([album.id, playlist.id], forKey: "favoriteMusicCollectionsOrder")
    store.set(try JSONEncoder().encode([MusicLikedArtist(name: "Artist")]), forKey: "favoriteMusicArtists")
    store.set(["video|origin|source|1", "live|https://example.com/room"], forKey: "favoritePins")

    let tv = Favorites(defaults: store, compresses: true)
    #expect(tv.musicCollections.map(\.id) == [playlist.id, album.id])
    #expect(tv.orderedMusicCollections.map(\.id) == [album.id, playlist.id])
    #expect(tv.musicArtists.map(\.name) == ["Artist"])
    #expect(tv.pins == ["video|origin|source|1", "live|https://example.com/room"])
    for key in ["favoriteMusicCollections", "favoriteMusicCollectionsOrder", "favoriteMusicArtists", "favoritePins"] {
        #expect(store.object(forKey: key) == nil)
        #expect(store.data(forKey: key + ".lzfse") != nil)
    }

    // Likes made on the TV save compressed too, and read back.
    tv.toggle(artist: MusicLikedArtist(name: "Second"))
    tv.moveMusicCollectionToTop(playlist)
    let again = Favorites(defaults: store, compresses: true)
    #expect(again.musicArtists.map(\.name) == ["Second", "Artist"])
    #expect(again.orderedMusicCollections.map(\.id) == [playlist.id, album.id])
    #expect(again.pins == tv.pins)
}

/// Liked songs of the listener's own servers are saved apart from the rest (#4817): on Apple TV that list is compressed
/// as well, and keeps its songs' places among the others.
@MainActor @Test func appleTVKeepsOwnLikedSongsCompressed() throws {
    let store = defaults()
    let catalog = song("Catalog", "c-1")
    let served = MusicTrack(platform: .server, songID: MusicServerRef.encode(server: "S1", id: "tr-1"), title: "Served", artists: ["C"])
    let phone = Favorites(defaults: store, compresses: false)
    for track in [catalog, served] { phone.toggle(.music(track)) }
    #expect(store.data(forKey: "favoriteOwnSongs") != nil)

    let tv = Favorites(defaults: store, compresses: true)
    #expect(tv.musicTracks.map(\.title) == ["Served", "Catalog"])
    #expect(store.data(forKey: "favoriteOwnSongs") == nil)
    #expect(store.data(forKey: "favoriteOwnSongs.lzfse") != nil)
    #expect(Favorites(defaults: store, compresses: true).musicTracks.map(\.title) == ["Served", "Catalog"])

    tv.unlike([served])
    #expect(store.data(forKey: "favoriteOwnSongs.lzfse") == nil)
    #expect(Favorites(defaults: store, compresses: true).musicTracks.map(\.title) == ["Catalog"])
}

import Foundation
import Testing
@testable import TVCore

private func song(_ title: String, _ id: String) -> MusicTrack {
    MusicTrack(platform: .qq, songID: id, title: title, artists: ["A"], duration: 200)
}

/// #1568: the listener's own playlists keep their names, their songs in order, and survive a restart.
@MainActor @Test func playlistsAreMadeFilledRenamedAndKept() throws {
    let suite = "playlists-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let playlists = MusicPlaylists(defaults: defaults)
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3")

    // From a song's menu: no name is asked, so it takes the fallback, numbered when taken.
    let first = playlists.create(name: "", fallback: "New Playlist", tracks: [a, a])
    let second = playlists.create(name: "  ", fallback: "New Playlist")
    let named = playlists.create(name: " Road ", fallback: "New Playlist")
    #expect(first.name == "New Playlist" && second.name == "New Playlist 2" && named.name == "Road")
    #expect(first.tracks == [a])
    // Newest first.
    #expect(playlists.playlists.map(\.id) == [named.id, second.id, first.id])

    // A song is in a playlist once; new songs go on top, in the order given (#7862).
    #expect(playlists.add([b, a, c], to: first.id) == 2)
    #expect(playlists.add([b], to: first.id) == 0)
    #expect(playlists.add([b], to: "missing") == 0)
    #expect(playlists.playlist(first.id)?.tracks == [b, c, a])
    // The same recording from another catalog is skipped, as is an entry sharing a catalog ID (#10899);
    // a live version is a different recording and still goes in.
    let elsewhere = MusicTrack(platform: .netease, songID: "99", title: "B", artists: ["A"], duration: 201)
    var sharedID = MusicTrack(platform: .netease, songID: "100", title: "Different", artists: ["Z"], duration: 10)
    sharedID.ids[.qq] = "3"
    let live = MusicTrack(platform: .netease, songID: "101", title: "B (Live)", artists: ["A"], duration: 200)
    #expect(playlists.add([elsewhere, sharedID, live], to: first.id) == 1)
    #expect(playlists.playlist(first.id)?.tracks == [live, b, c, a])
    playlists.remove(live, from: first.id)
    playlists.remove(b, from: first.id)
    #expect(playlists.playlist(first.id)?.tracks == [c, a])

    playlists.rename(first.id, to: " Evening ")
    playlists.rename(second.id, to: "   ")
    #expect(playlists.playlist(first.id)?.name == "Evening" && playlists.playlist(second.id)?.name == "New Playlist 2")
    playlists.delete(second.id)

    let reopened = MusicPlaylists(defaults: defaults)
    #expect(reopened.playlists.map(\.name) == ["Road", "Evening"])
    #expect(reopened.playlist(first.id)?.tracks == [c, a])
}

/// #10903: a playlist's page can also list its songs by title, artist or album, without touching the stored order.
/// Songs sharing an artist or an album stay together in title order, and a song with no album comes last.
@MainActor @Test func playlistSortsByTitleArtistAndAlbum() throws {
    func track(_ title: String, _ id: String, _ artist: String, _ album: String?) -> MusicTrack {
        MusicTrack(platform: .qq, songID: id, title: title, artists: [artist], album: album, duration: 200)
    }
    let b2 = track("Beta", "1", "Zed", "Second")
    let a1 = track("Alpha", "2", "Amy", "First")
    let b1 = track("Alpha", "3", "Zed", "Second")
    let loose = track("Aardvark", "4", "Amy", nil)
    let playlist = MusicPlaylist(name: "Mix", tracks: [b2, a1, b1, loose])

    #expect(playlist.tracks(in: .title) == [loose, a1, b1, b2])
    #expect(playlist.tracks(in: .artist) == [a1, loose, b1, b2])
    #expect(playlist.tracks(in: .album) == [a1, b1, b2, loose])
    // Listing never rearranges the playlist itself.
    #expect(playlist.tracks == [b2, a1, b1, loose])
    #expect(playlist.tracks(in: .custom) == [b2, a1, b1, loose])
}

/// #6236: playlists saved before dates were kept load as they were. Their songs list after the dated ones, the
/// later-added (later in the stored order) first, so Date Added reads newest first from the start.
@MainActor @Test func playlistsSavedBeforeDatesListAfterDatedSongs() throws {
    let suite = "playlists-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3"), d = song("D", "4")
    let old = MusicPlaylist(id: "p", name: "Old", tracks: [a, b, c], created: Date(timeIntervalSinceReferenceDate: 700_000_000))
    let data = try JSONEncoder().encode([old])
    // Undated, it saves exactly as before: no new key.
    #expect(!String(decoding: data, as: UTF8.self).contains("\"added\""))
    defaults.set(data, forKey: MusicPlaylists.Storage.storageKey)

    let playlists = MusicPlaylists(defaults: defaults, compresses: false)
    #expect(playlists.playlist("p")?.tracks == [a, b, c])
    #expect(playlists.playlist("p")?.tracks(in: .added) == [c, b, a])
    // Their own order stays; a song added now goes on top (#7862).
    playlists.add([d], to: "p")
    #expect(playlists.playlist("p")?.tracks == [d, a, b, c])
    #expect(playlists.playlist("p")?.tracks(in: .added) == [d, c, b, a])
}

/// #6236: the dates travel with iCloud sync; a device from before dates sends none, and the dates here stay.
@MainActor @Test func playlistDatesTravelWithSync() throws {
    let suites = ["playlists-" + UUID().uuidString, "playlists-" + UUID().uuidString]
    let phoneDefaults = try #require(UserDefaults(suiteName: suites[0]))
    let macDefaults = try #require(UserDefaults(suiteName: suites[1]))
    defer { suites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3")
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    let phone = MusicPlaylists(defaults: phoneDefaults)
    let list = phone.create(name: "Mix", fallback: "New Playlist", tracks: [a], at: start)
    phone.add([b], to: list.id, at: start + 60)
    let values = phone.syncValues()
    #expect(values[list.id]?.added?[b.id] == start + 60)
    let items = values.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: start) }

    let mac = MusicPlaylists(defaults: macDefaults)
    mac.adopt(items)
    #expect(mac.playlist(list.id)?.tracks(in: .added) == [b, a])

    // An older device sends the songs without dates: the ones known here keep theirs, a new one has none.
    var older = values[list.id]!
    older.tracks = [a, b, c]
    older.added = nil
    mac.adopt([CloudSyncItem(id: list.id, value: older, stamp: start + 120)])
    #expect(mac.playlist(list.id)?.added.keys.sorted() == [a.id, b.id])
    #expect(mac.playlist(list.id)?.tracks(in: .added) == [b, a, c])
}

/// Playlists that can't be decoded are set aside, not read as none and then saved (or synced) over: an empty
/// save writes nothing until the listener makes a playlist again. Deleting the last playlist on a readable
/// list still saves the empty list.
@MainActor @Test func damagedPlaylistsAreSetAsideAndNotOverwrittenByAnEmptyList() throws {
    let suite = "playlists-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let damaged = Data("[{\"id\":\"a\",\"name\":\"Mix\"}".utf8)
    defaults.set(damaged, forKey: "musicPlaylists")
    let playlists = MusicPlaylists(defaults: defaults, compresses: false)
    var changes = 0
    playlists.onChange = { changes += 1 }
    #expect(playlists.playlists.isEmpty)
    playlists.delete("missing")
    playlists.restore([])
    playlists.adopt([])
    #expect(changes == 0 && defaults.data(forKey: "musicPlaylists") == damaged)
    // Making a playlist is the listener's own new list: it saves and syncs.
    let made = playlists.create(name: "Mix", fallback: "New Playlist")
    #expect(changes == 1)
    #expect(MusicPlaylists(defaults: defaults, compresses: false).playlists.map(\.id) == [made.id])
    // Deleting it again is a readable list emptied on purpose: the empty list saves and syncs.
    playlists.delete(made.id)
    #expect(changes == 2)
    #expect(try JSONDecoder().decode([MusicPlaylist].self, from: #require(defaults.data(forKey: "musicPlaylists"))).isEmpty)
}

/// The compressed copy Apple TV keeps: damaged bytes beside an empty plain list are not overwritten by that
/// empty list either.
@MainActor @Test func damagedCompressedPlaylistsAreNotOverwrittenByAnEmptyPlainList() throws {
    let suite = "playlists-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let damaged = Data("not lzfse".utf8)
    defaults.set(damaged, forKey: "musicPlaylists.lzfse")
    defaults.set(Data("[]".utf8), forKey: "musicPlaylists")
    let playlists = MusicPlaylists(defaults: defaults, compresses: true)
    var changes = 0
    playlists.onChange = { changes += 1 }
    #expect(playlists.playlists.isEmpty)
    playlists.delete("missing")
    #expect(changes == 0 && defaults.data(forKey: "musicPlaylists.lzfse") == damaged)
    let made = playlists.create(name: "Mix", fallback: "New Playlist")
    #expect(changes == 1)
    #expect(MusicPlaylists(defaults: defaults, compresses: true).playlists.map(\.id) == [made.id])
}

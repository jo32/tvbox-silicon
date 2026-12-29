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

/// #6236: a playlist's page can list its songs by Date Added, the songs added last first, and keeps that choice per
/// playlist. Custom Order (the stored order, newest added on top since #7862) stays the default.
@MainActor @Test func playlistSortsByDateAddedAndKeepsItsOwnOrder() throws {
    let suite = "playlists-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let playlists = MusicPlaylists(defaults: defaults)
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3"), d = song("D", "4"), e = song("E", "5")
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000.4)

    let list = playlists.create(name: "Mix", fallback: "New Playlist", tracks: [a, b], at: start)
    #expect(playlists.add([c], to: list.id, at: start + 60) == 1)
    #expect(playlists.add([d, e], to: list.id, at: start + 120) == 2)
    let playlist = try #require(playlists.playlist(list.id))
    #expect(playlist.tracks == [d, e, c, a, b])
    #expect(playlist.tracks(in: .custom) == [d, e, c, a, b])
    // Newest first; songs added together keep their order. Dates are kept to the second.
    #expect(playlist.tracks(in: .added) == [d, e, c, a, b])
    #expect(playlist.added[a.id] == Date(timeIntervalSinceReferenceDate: 800_000_000))

    let other = playlists.create(name: "Other", fallback: "New Playlist")
    #expect(playlists.order(for: list.id) == .custom)
    playlists.setOrder(.added, for: list.id)
    let reopened = MusicPlaylists(defaults: defaults)
    #expect(reopened.order(for: list.id) == .added && reopened.order(for: other.id) == .custom)
    #expect(reopened.playlist(list.id)?.tracks == [d, e, c, a, b])
    #expect(reopened.playlist(list.id)?.tracks(in: .added) == [d, e, c, a, b])

    // A song that leaves takes its date along; a deleted playlist takes its choice along.
    reopened.remove(d, from: list.id)
    #expect(reopened.playlist(list.id)?.added[d.id] == nil)
    reopened.setOrder(.custom, for: other.id)
    reopened.delete(list.id)
    #expect(MusicPlaylists(defaults: defaults).orders.isEmpty)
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

/// #7862: Custom Order is the listener's own. Move to Top and Move to Bottom take picked songs there in their order, an
/// arrangement made by dragging is kept, saved and sent with iCloud sync, and Date Added still lists newest first.
@MainActor @Test func playlistSongsAreArrangedByHand() throws {
    let suites = ["playlists-" + UUID().uuidString, "playlists-" + UUID().uuidString]
    let defaults = try #require(UserDefaults(suiteName: suites[0]))
    let macDefaults = try #require(UserDefaults(suiteName: suites[1]))
    defer { suites.forEach { UserDefaults().removePersistentDomain(forName: $0) } }
    let a = song("A", "1"), b = song("B", "2"), c = song("C", "3"), d = song("D", "4"), e = song("E", "5")
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let playlists = MusicPlaylists(defaults: defaults)
    var changes = 0
    playlists.onChange = { changes += 1 }
    let list = playlists.create(name: "Mix", fallback: "New Playlist", tracks: [a, b, c, d, e], at: start)
    changes = 0

    // Picked songs keep their order among themselves wherever they go.
    #expect(playlists.move([d.id, b.id], in: list.id, toOffset: 0))
    #expect(playlists.playlist(list.id)?.tracks == [b, d, a, c, e])
    #expect(playlists.move([b.id, a.id], in: list.id, toOffset: 5))
    #expect(playlists.playlist(list.id)?.tracks == [d, c, e, b, a])
    // Already there, or nothing picked, or no such playlist: no change, nothing saved or synced.
    #expect(!playlists.move([b.id, a.id], in: list.id, toOffset: 99))
    #expect(!playlists.move([], in: list.id, toOffset: 0))
    #expect(!playlists.move([a.id], in: "missing", toOffset: 0))
    #expect(changes == 2)
    // Into the middle: the offset counts places in the order as it was.
    #expect(playlists.move([a.id], in: list.id, toOffset: 1))
    #expect(playlists.playlist(list.id)?.tracks == [d, a, c, e, b])

    // Dragged into place. Unknown IDs are passed over; a song left out (added elsewhere meanwhile) stays on top.
    #expect(playlists.arrange(list.id, as: ["x", e.id, b.id, a.id, c.id, e.id]))
    #expect(playlists.playlist(list.id)?.tracks == [d, e, b, a, c])
    #expect(!playlists.arrange(list.id, as: [d.id, e.id, b.id, a.id, c.id]))
    #expect(changes == 4)

    // Kept across launches; the dates stay, so Date Added still reads newest first.
    let later = song("F", "6")
    playlists.add([later], to: list.id, at: start + 60)
    let reopened = MusicPlaylists(defaults: defaults)
    #expect(reopened.playlist(list.id)?.tracks == [later, d, e, b, a, c])
    #expect(reopened.playlist(list.id)?.tracks(in: .added) == [later, d, e, b, a, c])

    // The order travels with iCloud sync, as the songs do.
    let values = reopened.syncValues()
    #expect(values[list.id]?.tracks == [later, d, e, b, a, c])
    let mac = MusicPlaylists(defaults: macDefaults)
    mac.adopt(values.map { CloudSyncItem(id: $0.key, value: $0.value, stamp: start) })
    #expect(mac.playlist(list.id)?.tracks == [later, d, e, b, a, c])
}

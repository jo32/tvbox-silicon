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

    // A song is in a playlist once, in the order added.
    #expect(playlists.add([b, a, c], to: first.id) == 2)
    #expect(playlists.add([b], to: first.id) == 0)
    #expect(playlists.add([b], to: "missing") == 0)
    #expect(playlists.playlist(first.id)?.tracks == [a, b, c])
    playlists.remove(b, from: first.id)
    #expect(playlists.playlist(first.id)?.tracks == [a, c])

    playlists.rename(first.id, to: " Evening ")
    playlists.rename(second.id, to: "   ")
    #expect(playlists.playlist(first.id)?.name == "Evening" && playlists.playlist(second.id)?.name == "New Playlist 2")
    playlists.delete(second.id)

    let reopened = MusicPlaylists(defaults: defaults)
    #expect(reopened.playlists.map(\.name) == ["Road", "Evening"])
    #expect(reopened.playlist(first.id)?.tracks == [a, c])
}

/// #6236: adding still puts songs at the end; a playlist's page can list them by Date Added, the songs added last first,
/// and keeps that choice per playlist. Custom Order (the stored order) stays the default.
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
    #expect(playlist.tracks == [a, b, c, d, e])
    #expect(playlist.tracks(in: .custom) == [a, b, c, d, e])
    // Newest first; songs added together keep their order. Dates are kept to the second.
    #expect(playlist.tracks(in: .added) == [d, e, c, a, b])
    #expect(playlist.added[a.id] == Date(timeIntervalSinceReferenceDate: 800_000_000))

    let other = playlists.create(name: "Other", fallback: "New Playlist")
    #expect(playlists.order(for: list.id) == .custom)
    playlists.setOrder(.added, for: list.id)
    let reopened = MusicPlaylists(defaults: defaults)
    #expect(reopened.order(for: list.id) == .added && reopened.order(for: other.id) == .custom)
    #expect(reopened.playlist(list.id)?.tracks == [a, b, c, d, e])
    #expect(reopened.playlist(list.id)?.tracks(in: .added) == [d, e, c, a, b])

    // A song that leaves takes its date along; a deleted playlist takes its choice along.
    reopened.remove(d, from: list.id)
    #expect(reopened.playlist(list.id)?.added[d.id] == nil)
    reopened.setOrder(.custom, for: other.id)
    reopened.delete(list.id)
    #expect(MusicPlaylists(defaults: defaults).orders.isEmpty)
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
    playlists.add([d], to: "p")
    #expect(playlists.playlist("p")?.tracks == [a, b, c, d])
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

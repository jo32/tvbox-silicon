import Foundation
import Testing

// A tap on a playlist's song opened its artist's or album's page instead of playing it (#8134): the line under the
// title became two links (#7623), too easy to hit on a phone. A playlist's rows now draw it as plain text.

// The rows are App code, which a unit test can't run, so they are read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

struct MusicPlaylistRowTapTests {
    @Test func aPlaylistsRowsHaveNoBylineLinks() throws {
        let text = try source("App/MusicPlaylistViews.swift")
        #expect(text.contains("removeFromPlaylist: { store.playlists.remove(track, from: id) }, linksByline: false) {"))
        // The queue stays the whole playlist, also when the search field narrows the rows.
        #expect(text.contains("store.music.play(MusicQueue(tracks: tracks, start: tracks.firstIndex(of: track) ?? 0, source: title))"))
    }

    @Test func otherListsKeepTheLinks() throws {
        let text = try source("App/MusicView.swift")
        #expect(text.contains("var linksByline = true\n"))
        #expect(text.contains("linked: linksByline && !picking)"))
    }
}

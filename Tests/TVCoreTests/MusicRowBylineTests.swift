import Foundation
import Testing

// A tap on the line under a song's title opened its artist or album instead of playing it (#8114, #8134): those links
// (#7623) are too easy to hit on a phone. Playback-first lists now draw the same line as plain text. Search keeps the
// links for browsing; every row's menu still offers Go to Artist and Go to Album where those destinations exist.

// The rows are App code, which a unit test can't run, so they are read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

struct MusicRowBylineTests {
    @Test(arguments: [
        ("App/LiveView.swift", "MusicTrackRow(track: track, showsFavoriteMark: false, linksByline: false)"),
        ("App/MusicCommunityViews.swift", "MusicTrackRow(track: track, number: index + 1, linksByline: false)"),
        ("App/MusicDownloadsView.swift", "MusicTrackRow(track: track, picker: picker, pickable: tracks, linksByline: false, export: exportAction(track))"),
        ("App/MusicDownloadsView.swift", "MusicTrackRow(track: track, number: collection.kind == .album ? index + 1 : nil,\n                                      linksByline: false, export: exportAction(track))"),
        ("App/MusicLocalViews.swift", "MusicTrackRow(track: track, picker: picker, pickable: songs, linksByline: false)"),
        ("App/MusicLocalViews.swift", "MusicTrackRow(track: track, picker: picker, pickable: tracks, linksByline: false)"),
        ("App/MusicPlaylistViews.swift", "removeFromPlaylist: { store.playlists.remove(track, from: id) }, linksByline: false)"),
        ("App/MusicView.swift", "MusicTrackRow(track: track, removeFromHistory: { library.remove(entry) }, linksByline: false)"),
        ("App/MusicView.swift", "MusicTrackRow(track: track, picker: picker, pickable: top, linksByline: false, pageArtist: name)"),
        ("App/MusicView.swift", "MusicTrackRow(track: track, picker: picker, pickable: tracks, linksByline: false, pageArtist: name)"),
        ("App/MusicView.swift", "MusicTrackRow(track: track, number: index + 1, picker: picker, pickable: tracks, linksByline: false)"),
        ("App/MusicView.swift", "MusicTrackRow(track: track, picker: picker, pickable: tracks, linksByline: false)"),
    ])
    func playbackRowsHavePlainBylines(path: String, call: String) throws {
        #expect(try source(path).contains(call), "\(path) no longer has the expected playback-row call")
    }

    @Test func bothRecentlyPlayedRowsHavePlainBylines() throws {
        let text = try source("App/MusicView.swift")
        let call = "MusicTrackRow(track: track, removeFromHistory: { library.remove(entry) }, linksByline: false)"
        let found = text.ranges(of: call)
        #expect(found.count == 2)
    }

    @Test func aFilteredPlaylistKeepsTheWholeQueue() throws {
        let text = try source("App/MusicPlaylistViews.swift")
        #expect(text.contains("store.music.play(MusicQueue(tracks: tracks, start: tracks.firstIndex(of: track) ?? 0, source: title))"))
    }

    @Test(arguments: [
        ("App/MusicView.swift", "MusicTrackRow(track: track, picker: picker, pickable: search.results) { playResults(from: track) }"),
        ("App/MusicHomeSourceViews.swift", "MusicTrackRow(track: track) { play(from: track) }"),
        ("App/MusicServerViews.swift", "MusicTrackRow(track: track, picker: picker, pickable: tracks) { store.music.play(MusicQueue(tracks: tracks, start: index, source: source)) }"),
    ])
    func searchRowsKeepBylineLinks(path: String, call: String) throws {
        #expect(try source(path).contains(call), "\(path) no longer has the expected search-row call")
    }

    @Test func onlySearchUsesTheLinkedDefault() throws {
        let text = try source("App/MusicView.swift")
        #expect(text.contains("var linksByline = true\n"))
        #expect(text.contains("linked: linksByline && !picking)"))
    }
}

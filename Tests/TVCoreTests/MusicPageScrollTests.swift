import Foundation
import Testing
@testable import TVCore

// The Music page scrolled down and then back up, and on iOS 17 it would not come back to the top (#7483).
// The page's stack was a LazyVStack around long content: a lazy stack only guesses the height of the rows it
// has not drawn yet, and the guess changed under the scrolled offset as the rows came into view, so the page
// jumped back instead of scrolling up. The Sources page's stack is plain for the same reason (#3747).
//
// The Music page's own stack is therefore plain, while the rows that are long enough to need it keep a lazy
// stack of their own: a search can bring many songs (MusicCollections.collectionTrackLimit), and building them
// all at once would cost more than the page ever showed.

// The kinds are App code, which a unit test can't run, so their order is read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

struct MusicPageScrollTests {
    /// The page's own stack: plain, so its height never changes under the scrolled offset.
    @Test func theMusicPagesStackIsPlain() throws {
        let text = try source("App/MusicView.swift")
        #expect(!text.contains("LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {\n                Color.clear.frame(height: 0).id(Self.pageTop)"))
        #expect(text.contains("VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {\n                Color.clear.frame(height: 0).id(Self.pageTop)"))
    }

    /// The search results keep a lazy stack of their own, so five hundred songs are not all built at once.
    @Test func theSearchResultsKeepALazyStack() throws {
        let text = try source("App/MusicView.swift")
        #expect(text.contains("LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {\n                    ForEach(search.results) { track in"))
        #expect(text.contains("LazyVStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {\n                    ForEach(search.collections) { collection in"))
    }

    /// The page's rows are of a fixed height, so what the page draws does not change its height while scrolling.
    @Test func theMusicPageRowsAreOfAFixedHeight() throws {
        let text = try source("App/MusicView.swift")
        // A track row: the artwork is a fixed square, and both its texts are one line.
        #expect(text.contains("MusicArtwork(url: track.artwork, size: MusicLayout.art)"))
        #expect(text.contains("Text(track.displayTitle).font(.headline).lineLimit(1)"))
        // A collection row: the same fixed artwork and two one-line texts.
        #expect(text.contains("MusicArtwork(url: collection.artwork, size: MusicLayout.art, symbol: collection.kind == .album ? \"square.stack\" : \"music.note.list\")"))
    }
}

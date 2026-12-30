import Foundation
import Testing
@testable import TVCore

// The Music page scrolled down and then back up, and on iOS 17 it would not come back to the top (#7483).
// The page's stack was a LazyVStack around long content: a lazy stack only guesses the height of the rows it
// has not drawn yet, and the guess changed under the scrolled offset as the rows came into view, so the page
// jumped back instead of scrolling up. The Sources page's stack is plain for the same reason (#3747).
//
// The Music page's own stack is therefore plain, while the rows that are long enough to need it keep a lazy
// stack of their own: a search can bring five hundred songs (MusicCollections.trackLimit), and building them
// all at once would cost more than the page ever showed.

// The kinds are App code, which a unit test can't run, so their order is read from the source (as KubaiRowIconTests does).

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private func source(_ path: String) throws -> String { try String(contentsOf: root.appending(path: path), encoding: .utf8) }

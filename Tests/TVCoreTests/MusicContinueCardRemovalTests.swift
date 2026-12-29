import Foundation
import Testing
@testable import TVCore

/// Each of the Music page's two Continue cards can be removed on its own (#10600). The app side can't run in a
/// unit test, so the card's wiring is read from its source.

private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func source(_ path: String) throws -> String {
    try String(contentsOf: root.appending(path: path), encoding: .utf8)
}

@MainActor @Test func continueCardsAreRemovedOneAtATime() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "music-library-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let library = MusicLibrary(file: file)
    let context = PlaybackHistoryContext(origin: NovelListening.origin, sourceKey: "book", sourceName: "", videoID: "b",
                                         videoName: "Book", poster: nil, episodeID: "1", episodeName: "Chapter 1", episodeFlag: "")
    let chapter = MusicTrack(source: context, address: "{}")
    let song = MusicTrack(platform: .qq, songID: "a", title: "A", artists: ["B"], duration: 200)
    let book = MusicResumePoint(queue: MusicQueue(tracks: [chapter]), position: 30, savedAt: Date(timeIntervalSince1970: 1))
    let music = MusicResumePoint(queue: MusicQueue(tracks: [song]), position: 5, savedAt: Date(timeIntervalSince1970: 2))
    library.saveResumePoint(book)
    library.saveResumePoint(music)
    #expect(library.listeningResumePoint == book && library.musicResumePoint == music)

    // Taking away the listening card keeps the songs' card, and the removal survives a relaunch.
    library.removeListeningResumePoint()
    #expect(library.listeningResumePoint == nil && library.musicResumePoint == music)
    #expect(library.resumePoint == music)
    library.flush()
    let reopened = MusicLibrary(file: file)
    #expect(reopened.listeningResumePoint == nil && reopened.musicResumePoint == music)
    reopened.removeListeningResumePoint()
    #expect(reopened.musicResumePoint == music)

    // Taking away the songs' card then leaves nothing to continue.
    reopened.removeMusicResumePoint()
    #expect(reopened.musicResumePoint == nil && reopened.resumePoint == nil)
    reopened.flush()
    #expect(MusicLibrary(file: file).resumePoint == nil)
}

@Test func continueCardsOfferTheirOwnRemoveMenu() throws {
    let view = try source("App/MusicView.swift")
    let start = try #require(view.firstIndex(of: "private struct MusicContinueCard: View {"))
    let end = try #require(view[start...].firstIndex(of: "\nstruct MusicTrackRow: View {"))
    let card = String(view[start..<end])
    #expect(card.contains(".contextMenu"))
    #expect(card.contains("L10n.text(\"Remove\")"))
    #expect(card.contains("store.music.library.removeListeningResumePoint()"))
    #expect(card.contains("store.music.library.removeMusicResumePoint()"))
}

@Test func musicLibraryKeepsEachRemovalSeparate() throws {
    let queue = try source("Sources/TVCore/MusicQueue.swift")
    #expect(queue.contains("public func removeMusicResumePoint()"))
    #expect(queue.contains("public func removeListeningResumePoint()"))
}

import Foundation
import Testing

/// Reading on into the next chapter of a continuously scrolling comic (#10549): a cancelled chapter-end fetch
/// left the viewer at the end of a chapter with no way to swipe on.
@Suite struct MangaChapterContinuationTests {
    private let now: TimeInterval = 100

    private func due(positionPage: Int, pagesInChapter: Int = 30, positionChapter: Int = 4,
                     lastLoaded: Int? = 4, chapterCount: Int = 40, continuous: Bool = true,
                     opening: Bool = false, loading: Bool = false, attempt: Int = 0,
                     retryAfter: TimeInterval = 0, atEnd: Bool = false) -> Bool {
        MangaChapterContinuation.shouldRequest(continuous: continuous, positionChapter: positionChapter,
            positionPage: positionPage, pagesInChapter: pagesInChapter, lastLoaded: lastLoaded,
            chapterCount: chapterCount, opening: opening, loading: loading, attempt: attempt,
            now: now, retryAfter: retryAfter, atEnd: atEnd)
    }

    @Test func asksNearTheEndOfTheLastLoadedChapter() {
        #expect(due(positionPage: 29))
        #expect(due(positionPage: 27))
        #expect(!due(positionPage: 26), "four pages from the end is too early")
        #expect(due(positionPage: 0, atEnd: true), "the chapter-end view always asks")
    }

    @Test func stopsAtTheBookEndAndWhenAlreadyAhead() {
        #expect(!due(positionPage: 29, chapterCount: 5), "no chapter after the last loaded one")
        #expect(!due(positionPage: 29, lastLoaded: nil), "nothing loaded yet")
        #expect(!due(positionPage: 29, lastLoaded: 7), "several chapters already loaded ahead")
        #expect(!due(positionPage: 29, continuous: false), "paged readers turn to a chapter themselves")
    }

    @Test func waitsWhileOpeningLoadingOrBackingOff() {
        #expect(!due(positionPage: 29, opening: true))
        #expect(!due(positionPage: 29, loading: true))
        #expect(!due(positionPage: 29, retryAfter: now + 1))
        #expect(due(positionPage: 29, retryAfter: now))
        #expect(!due(positionPage: 29, pagesInChapter: 0))
    }

    @Test func retriesAreBoundedAndBackOff() {
        #expect(due(positionPage: 29, attempt: 5))
        #expect(!due(positionPage: 29, attempt: MangaChapterContinuation.maxAttempts))
        let delays = (0...6).map { MangaChapterContinuation.retryDelay(attempt: $0) }
        #expect(delays == [0.8, 1.6, 3.2, 6.4, 8, 8, 8])
        #expect(MangaChapterContinuation.retryDelay(attempt: -3) == 0.8)
    }

    @Test func readerUsesTheSharedRequestInsteadOfOneShotFetches() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let reader = try String(contentsOf: root.appending(path: "App/MangaReaderView.swift"), encoding: .utf8)
        #expect(reader.contains("MangaChapterContinuation.shouldRequest"))
        #expect(reader.contains("func requestNextChapter(atEnd: Bool = false)"))
        #expect(reader.contains("MangaChapterContinuation.retryDelay(attempt: nextAttempt)"))
        #expect(reader.components(separatedBy: "model.requestNextChapter(atEnd: true)").count - 1 == 2)
        #expect(reader.contains("        requestNextChapter()"))
        #expect(!reader.contains("if !model.opening, model.loaded.last?.index == chapter { await model.loadNext() }"))
        let pure = try String(contentsOf: root.appending(path: "Sources/TVCore/MangaChapterContinuation.swift"), encoding: .utf8)
        #expect(pure.contains("public static let maxAttempts = 6"))
    }
}

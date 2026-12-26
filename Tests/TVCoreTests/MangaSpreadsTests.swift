import Foundation
import Testing
@testable import TVCore

struct MangaSpreadsTests {
    @Test func theFirstPageStandsAloneThenPagesPair() {
        #expect(MangaSpreads.spreads(count: 6) { _ in false } == [[0], [1, 2], [3, 4], [5]])
        #expect(MangaSpreads.spreads(count: 5) { _ in false } == [[0], [1, 2], [3, 4]])
        #expect(MangaSpreads.spreads(count: 1) { _ in false } == [[0]])
        #expect(MangaSpreads.spreads(count: 0) { _ in false }.isEmpty)
    }

    @Test func aWidePageStandsAloneAndPairingStartsAgainAfterIt() {
        // Page 3 is a double-page picture already.
        #expect(MangaSpreads.spreads(count: 8) { $0 == 3 } == [[0], [1, 2], [3], [4, 5], [6, 7]])
        #expect(MangaSpreads.spreads(count: 6) { $0 == 2 } == [[0], [1], [2], [3, 4], [5]])
        #expect(MangaSpreads.isWide(aspect: 1.4))
        #expect(!MangaSpreads.isWide(aspect: 0.7))
        #expect(!MangaSpreads.isWide(aspect: nil))
    }

    @Test func twoPagesOnlyInALandscapeView() {
        #expect(MangaSpreads.fitsTwo(width: 1920, height: 1080))
        #expect(MangaSpreads.fitsTwo(width: 1194, height: 834))
        #expect(!MangaSpreads.fitsTwo(width: 834, height: 1194))
        #expect(!MangaSpreads.fitsTwo(width: 1000, height: 900))
        #expect(!MangaSpreads.fitsTwo(width: 100, height: 0))
    }

    @Test func newChaptersCountFromWhatTheViewerSaw() {
        var updates = MangaUpdates()
        // Following a comic doesn't make its chapters new.
        updates.found(20, for: "a")
        #expect(updates.newChapters("a") == 0)
        updates.found(23, for: "a")
        #expect(updates.newChapters("a") == 3)
        // Opening its page or reading it sees them.
        updates.saw(23, of: "a")
        #expect(updates.newChapters("a") == 0)
        // A source that lists fewer chapters, or an empty answer, never goes negative or forgets.
        updates.found(0, for: "a")
        updates.found(22, for: "a")
        #expect(updates.newChapters("a") == 0)
        #expect(updates.newChapters("unknown") == 0)
        updates.found(5, for: "b")
        updates.keep(["b"])
        #expect(updates.latest["a"] == nil && updates.seen["a"] == nil && updates.latest["b"] == 5)
    }

    @Test func onlyChaptersBeyondTheLastCheckAndTheViewerAreNews() {
        var updates = MangaUpdates()
        // A first count, an unchanged count and a shrinking list announce nothing.
        #expect(updates.found(20, for: "a") == nil)
        #expect(updates.found(20, for: "a") == nil)
        // Growth past what the viewer saw is announced once, in full.
        #expect(updates.found(23, for: "a") == 3)
        #expect(updates.found(23, for: "a") == nil)
        #expect(updates.found(22, for: "a") == nil)
        // The viewer saw 23 on the comic's page; the next growth counts from there.
        updates.saw(23, of: "a")
        #expect(updates.found(25, for: "a") == 2)
        #expect(updates.found(0, for: "a") == nil)
    }

    @Test func checksAtMostEverySixHours() {
        var updates = MangaUpdates()
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(updates.due(now: now))
        updates.checked = now
        #expect(!updates.due(now: now.addingTimeInterval(3600)))
        #expect(updates.due(now: now.addingTimeInterval(6 * 3600)))
        // A clock set back doesn't stop checks for good.
        #expect(updates.due(now: now.addingTimeInterval(-60)))
    }

    @Test func updatesSurviveAReload() throws {
        var updates = MangaUpdates()
        updates.found(7, for: "x"); updates.found(9, for: "x"); updates.checked = Date(timeIntervalSince1970: 5)
        let decoded = try JSONDecoder().decode(MangaUpdates.self, from: JSONEncoder().encode(updates))
        #expect(decoded == updates)
        #expect(decoded.newChapters("x") == 2)
    }

    @Test func readChaptersAreKeptPerComicAndGoWithIt() throws {
        var read = MangaLibrary.ReadChapters()
        read.mark("c1", of: "a"); read.mark("c2", of: "a"); read.mark("c1", of: "b")
        #expect(read.isRead("c1", of: "a") && read.isRead("c2", of: "a") && read.isRead("c1", of: "b"))
        #expect(!read.isRead("c2", of: "b"))
        read.unmark("c1", of: "b")
        #expect(read.read["b"] == nil)
        // Saved and read back the same.
        #expect(try JSONDecoder().decode(MangaLibrary.ReadChapters.self, from: JSONEncoder().encode(read)) == read)
        // A comic leaving the history takes its marks along.
        read.mark("c9", of: "z")
        let trimmed = read.keep(only: ["a"]), trimmedAgain = read.keep(only: ["a"])
        #expect(trimmed && !trimmedAgain)
        #expect(read.read.keys.sorted() == ["a"])
        let forgot = read.forget("a"), forgotAgain = read.forget("a")
        #expect(forgot && !forgotAgain)
        #expect(read.read.isEmpty)
    }

    @Test func withoutTheFirstPageAloneEveryPagePairs() {
        // #3844: a chapter with no cover page pairs from its first page.
        #expect(MangaSpreads.spreads(count: 6, coverAlone: false) { _ in false } == [[0, 1], [2, 3], [4, 5]])
        #expect(MangaSpreads.spreads(count: 5, coverAlone: false) { _ in false } == [[0, 1], [2, 3], [4]])
        // A wide page still stands alone, and pairing starts again after it.
        #expect(MangaSpreads.spreads(count: 7, coverAlone: false) { $0 == 2 } == [[0, 1], [2], [3, 4], [5, 6]])
        #expect(MangaSpreads.spreads(count: 1, coverAlone: false) { _ in false } == [[0]])
    }

    @Test func twoPagesNeverSplitASpread() {
        // Page 2 is a printed spread: with two pages at a time it shows whole, whatever the split setting.
        let aspect: (Int) -> Double? = { $0 == 2 ? 1.45 : 0.7 }
        let pages = { (alone: Bool) in MangaSpreads.screens(count: 5, twoUp: true, split: true, rightToLeft: true, coverAlone: alone, aspect: aspect) }
        #expect(pages(true) == [[MangaPiece(0)], [MangaPiece(1)], [MangaPiece(2)], [MangaPiece(3), MangaPiece(4)]])
        #expect(pages(false) == [[MangaPiece(0), MangaPiece(1)], [MangaPiece(2)], [MangaPiece(3), MangaPiece(4)]])
        #expect(pages(false).joined().allSatisfy { $0.part == .whole })
        // One page at a time (the switch off, or a portrait view) splits it as before.
        #expect(MangaSpreads.screens(count: 5, twoUp: false, split: true, rightToLeft: true, coverAlone: false, aspect: aspect).count == 6)
    }

    @Test func markAsReadUpToHereMarksTheChaptersBefore() {
        var read = MangaLibrary.ReadChapters()
        let order = ["c1", "c2", "c3", "c4", "c5"]
        read.mark("c5", of: "a")
        let changed1 = read.mark(upTo: "c3", in: order, of: "a")
        #expect(changed1)
        #expect(order.map { read.isRead($0, of: "a") } == [true, true, true, false, true])
        // Nothing new the second time, nor for a chapter not in the list.
        let changed2 = read.mark(upTo: "c3", in: order, of: "a")
        #expect(!changed2)
        let changed3 = read.mark(upTo: "c2", in: order, of: "a")
        #expect(!changed3)
        let changed4 = read.mark(upTo: "missing", in: order, of: "a")
        #expect(!changed4)
        // Other comics keep their own marks; a chapter unmarked after is unread again.
        #expect(!read.isRead("c1", of: "b"))
        read.unmark("c2", of: "a")
        #expect(!read.isRead("c2", of: "a") && read.isRead("c1", of: "a"))
        let changed5 = read.mark(upTo: "c4", in: order, of: "a")
        #expect(changed5)
        #expect(order.allSatisfy { read.isRead($0, of: "a") })
    }

    @Test func bookmarksToggleAndListEachComicOnce() throws {
        let one = MangaComic(id: "1", sourceKey: "s", title: "One"), two = MangaComic(id: "2", sourceKey: "s", title: "Two")
        let start = Date(timeIntervalSince1970: 1000)
        var bookmarks: [MangaLibrary.Bookmark] = []
        let added1 = MangaLibrary.toggle(.init(comic: one, chapterID: "c1", chapterTitle: "Ch 1", chapterIndex: 0, added: start), in: &bookmarks)
        #expect(added1)
        let added2 = MangaLibrary.toggle(.init(comic: two, chapterID: "c1", chapterTitle: "Ch 1", chapterIndex: 0, added: start + 1), in: &bookmarks)
        #expect(added2)
        let added3 = MangaLibrary.toggle(.init(comic: one, chapterID: "c7", chapterTitle: "Ch 7", chapterIndex: 6, added: start + 2), in: &bookmarks)
        #expect(added3)
        #expect(bookmarks.map(\.chapterTitle) == ["Ch 7", "Ch 1", "Ch 1"])
        // The same chapter of the same comic again takes it away; the other comic's chapter of that ID stays.
        let stillThere = MangaLibrary.toggle(.init(comic: one, chapterID: "c1", chapterTitle: "Ch 1", chapterIndex: 0), in: &bookmarks)
        #expect(!stillThere)
        #expect(bookmarks.map(\.id) == ["s@1\nc7", "s@2\nc1"])
        // The shelf: each comic once, under its latest bookmark.
        _ = MangaLibrary.toggle(.init(comic: one, chapterID: "c2", chapterTitle: "Ch 2", chapterIndex: 1, added: start - 5), in: &bookmarks)
        #expect(MangaLibrary.bookmarkedComics(bookmarks).map(\.chapterTitle) == ["Ch 7", "Ch 1"])
        #expect(try JSONDecoder().decode([MangaLibrary.Bookmark].self, from: JSONEncoder().encode(bookmarks)) == bookmarks)
    }
}

@MainActor @Test func switchingProfilesStopsFavoriteRequestsEvenAfterFailure() async {
    let comic = MangaComic(id: "1", sourceKey: "s", title: "One")
    for fails in [true, false] {
        var current = true, calls = 0
        let answers = await MangaUpdates.check([comic, comic], current: { current }) { _ in
            calls += 1
            await Task.yield()
            current = false
            if fails { throw URLError(.notConnectedToInternet) }
            return 12
        } found: { _, _ in Issue.record("Stored a previous profile's answer") }
        #expect(answers == 0)
        #expect(calls == 1)
    }
}

@MainActor @Test func offlineFavoritesKeepTheirCountsAndRemainDue() async {
    var updates = MangaUpdates()
    let comic = MangaComic(id: "1", sourceKey: "s", title: "One")
    updates.found(12, for: comic.identity)
    let answers = await MangaUpdates.check([comic], current: { true }) { _ in
        throw URLError(.notConnectedToInternet)
    } found: { updates.found($1, for: $0.identity) }
    #expect(answers == 0)
    #expect(updates.latest[comic.identity] == 12)
    #expect(updates.due())
}

@Test func automaticReadingSuspendsUntilTheNewChapterOpens() {
    let intervals = [false, true, false].map { MangaAutoAdvance.interval(enabled: true, opening: $0, pagesPerMinute: 4) }
    #expect(intervals == [15, nil, 15])
    #expect(MangaAutoAdvance.interval(enabled: false, opening: false, pagesPerMinute: 4) == nil)
}

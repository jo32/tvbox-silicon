import Foundation
import Testing
@testable import TVCore

private func toc(_ titles: [String], volumes: Set<Int> = []) -> [NovelChapter] {
    titles.enumerated().map { NovelChapter(index: $0, title: $1, url: "u\($0)", isVolume: volumes.contains($0)) }
}

/// Another source's table of contents (#1450): the same chapter by title, whatever its number and punctuation; the one
/// nearest the old number when titles repeat; the old number when no title matches; never a volume heading.
@Test func novelChapterMatchFindsTheSameChapterInAnotherSource() {
    let other = toc(["第一卷", "第1章 开端", "第2章 相遇", "第3章 离别", "番外", "番外"], volumes: [0])
    #expect(NovelChapterMatch.index(title: "第2章　相遇！", index: 7, in: other) == 2)
    #expect(NovelChapterMatch.index(title: "番外", index: 9, in: other) == 5)
    #expect(NovelChapterMatch.index(title: "番外", index: 3, in: other) == 4)
    #expect(NovelChapterMatch.index(title: "没有这一章", index: 3, in: other) == 3)
    #expect(NovelChapterMatch.index(title: "", index: 0, in: other) == 1)
    #expect(NovelChapterMatch.index(title: "没有这一章", index: 40, in: other) == 5)
    #expect(NovelChapterMatch.index(title: "x", index: 0, in: []) == nil)
    // A title that is only its number matches the same number written another way, wherever it sits:
    // the old place (here 1, past a volume heading) is another chapter in this list.
    let numbered = toc(["序章", "第1章 开端", "123 相遇", "第124章 离别"])
    #expect(NovelChapterMatch.index(title: "第123章", index: 1, in: numbered) == 2)
    #expect(NovelChapterMatch.index(title: "123", index: 1, in: numbered) == 2)
    #expect(NovelChapterMatch.index(title: "第一百二十三章", index: 1, in: numbered) == 2)
    #expect(NovelChapterMatch.index(title: "第124章", index: 1, in: numbered) == 3)
    // A numeral too large to be a chapter is no number, not a crash.
    #expect(NovelChapterMatch.index(title: "第一万万万万万万章", index: 1, in: numbered) == 1)
    // A number inside a name isn't a chapter number, and no match still falls back to the old place.
    #expect(NovelChapterMatch.index(title: "第999章", index: 1, in: numbered) == 1)
}

/// Bookmarks stay in reading order, and older shelves without them still load (#1452).
@Test func novelBookmarksKeepReadingOrderAndOldShelvesLoad() throws {
    let book = NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "人")
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "第2章 相遇")
    entry.mark(NovelBookmark(chapterIndex: 3, chapterTitle: "c", position: 0.5, excerpt: "three"))
    entry.mark(NovelBookmark(chapterIndex: 1, chapterTitle: "a", position: 0.9, excerpt: "one"))
    entry.mark(NovelBookmark(chapterIndex: 3, chapterTitle: "c", position: 0.1, excerpt: "early three"))
    #expect(entry.bookmarks.map(\.excerpt) == ["one", "early three", "three"])

    let saved = try JSONDecoder().decode([NovelLibrary.ShelfBook].self, from: JSONEncoder().encode([entry]))
    #expect(saved[0].bookmarks == entry.bookmarks)

    // A shelf written before bookmarks: no `bookmarks` key.
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
    object["bookmarks"] = nil
    let old = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.bookmarks.isEmpty && old.chapterIndex == 2 && old.book == book)
}

/// An audiobook's second is kept when the shelf is read back (#2348).
@Test func novelShelfKeepsWhereListeningStopped() throws {
    let book = NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "人")
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "第2章 相遇", position: 1)
    entry.seconds = 634.5
    let saved = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONEncoder().encode(entry))
    #expect(saved.seconds == 634.5)
}

/// A shelf saved before audiobooks have no `seconds` key (#2348): it still loads, with no second to resume at.
@Test func novelShelfWithoutASecondStillLoads() throws {
    let book = NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "人")
    let entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "第2章 相遇")
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
    object["seconds"] = nil
    let old = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.seconds == nil && old.chapterIndex == 2 && old.book == book)
}

/// Moving to another source keeps the place and every bookmark at the same chapters there, found by title (#1450).
@Test func novelShelfFollowsAnotherSourceWithItsBookmarks() {
    let book = NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "人")
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "第2章 相遇", chapterCount: 3, position: 0.4)
    entry.mark(NovelBookmark(chapterIndex: 1, chapterTitle: "第1章 开端", position: 0.2, excerpt: "x"))
    entry.mark(NovelBookmark(chapterIndex: 2, chapterTitle: "第3章 离别", position: 0.7, excerpt: "y"))
    let moved = NovelBook(sourceKey: "b", url: "https://b/9", name: "书", author: "人")
    let other = toc(["作品相关", "第一卷", "第1章 开端", "第2章 相遇", "第3章 离别"], volumes: [1])
    entry.follow(moved, chapters: other)
    #expect(entry.book == moved)
    #expect(entry.chapterIndex == 3 && entry.chapterTitle == "第2章 相遇" && entry.chapterCount == 5)
    #expect(entry.position == 0.4)
    #expect(entry.bookmarks.map(\.chapterIndex) == [2, 4])
}

/// The shelf entry moves to the new copy where it stood, even when reading the new copy already shelved it under another
/// key (a source that leaves the author out): one entry is left, with the bookmarks.
@Test func novelShelfSwitchReplacesTheCopyTheNewSourceShelved() {
    let old = NovelBook(sourceKey: "a", url: "https://a/1", name: "Star River", author: "")
    let moved = NovelBook(sourceKey: "b", url: "https://b/1", name: "Star River", author: "Ren")
    let other = NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "c", url: "https://c/1", name: "x"))
    var marked = NovelLibrary.ShelfBook(book: old, chapterIndex: 1, chapterTitle: "t1")
    marked.mark(NovelBookmark(chapterIndex: 1, chapterTitle: "t1", position: 0.5, excerpt: "e"))
    let chapters = toc(["t0", "t1", "t2"])
    var shelf = [NovelLibrary.ShelfBook(book: moved), other, marked]
    #expect(NovelLibrary.switchSource(&shelf, from: old, to: moved, chapters: chapters))
    #expect(shelf.map(\.book.sourceKey) == ["c", "b"])
    #expect(shelf[1].bookmarks.count == 1 && shelf[1].chapterIndex == 1)

    var single = [marked]
    #expect(NovelLibrary.switchSource(&single, from: old, to: moved, chapters: chapters))
    #expect(single.count == 1 && single[0].book == moved)
    #expect(!NovelLibrary.switchSource(&single, from: old, to: moved, chapters: chapters))
}

/// A title alone matches a shelf book only when it can be just one: two books of that name stay apart (#2308).
@Test func novelShelfMatchesASpellingOnlyWhenItIsTheOneBook() {
    let shelf = [NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "张三")),
                 NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "a", url: "https://a/2", name: "书", author: "李四"))]
    #expect(NovelLibrary.looseIndex(shelf, for: NovelBook(sourceKey: "b", url: "https://b/1", name: "书", author: "作者：张三")) == 0)
    #expect(NovelLibrary.looseIndex(shelf, for: NovelBook(sourceKey: "b", url: "https://b/2", name: "书", author: "")) == nil)
    #expect(NovelLibrary.looseIndex(Array(shelf.prefix(1)), for: NovelBook(sourceKey: "b", url: "https://b/2", name: "书", author: "")) == 0)
    let twice = [shelf[0], NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "a", url: "https://a/1", name: "书", author: "张三著"))]
    #expect(NovelLibrary.distinct(twice).count == (twice[0].id == twice[1].id ? 1 : 2))
}

@Test func novelShelfOpensAtFirstAdditionOnlyWhenPreviouslyCaughtUp() throws {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书")
    let list = toc(["一", "二", "三", "卷二", "四", "五", "六"], volumes: [3])
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "三", chapterCount: 3, position: 0.72)
    func check(_ chapter: Int, _ position: Double, shelf: Bool = true) {
        let place = entry.readingStart(in: list, fromShelf: shelf)
        #expect(place.chapter == chapter)
        #expect(place.position == position)
    }
    check(2, 0.72)
    var trailingVolume = entry
    trailingVolume.chapterCount = 4
    trailingVolume.found(chapters: list)
    #expect(trailingVolume.readingStart(in: list, fromShelf: true).chapter == 4)
    entry.found(chapters: Array(list.prefix(6)))
    #expect(entry.newChapters == 2)
    entry.found(chapters: list)
    entry.found(chapters: list)
    entry = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONEncoder().encode(entry))
    #expect(entry.newChapters == 3)
    check(4, 0)
    check(2, 0.72, shelf: false)
    // Halfway through the first addition. The remaining badge must not keep skipping a chapter.
    entry.read(list[4], of: book, count: list.count, chapters: list)
    #expect(entry.newChapters == 2)
    entry.position = 0.33
    check(4, 0.33)
    let more = toc(["一", "二", "三", "卷二", "四", "五", "六", "卷三", "七"], volumes: [3, 7])
    entry.found(chapters: more)
    #expect(entry.newChapters == 3)
    entry.read(more[6], of: book, count: more.count, chapters: more)
    #expect(entry.newChapters == 1)
    entry.read(more[8], of: book, count: more.count, chapters: more)
    #expect(entry.newChapters == 0)
}

@Test func novelShelfPreservesEarlierPlacesAndHandlesUnknownCounts() {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书")
    let list = toc(["卷一", "一", "二", "三", "四"], volumes: [0])
    var entry = NovelLibrary.ShelfBook(book: book)
    entry.found(chapters: Array(list.prefix(3)))
    #expect(entry.newChapters == 0)
    entry.found(chapters: list)
    #expect(entry.newChapters == 2)
    #expect(entry.readingStart(in: list, fromShelf: true).chapter == 1)
    entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 1, chapterTitle: "一", chapterCount: 3, position: 0.42)
    entry.found(chapters: list)
    entry.found(chapters: [])
    #expect(entry.newChapters == 2 && entry.chapterCount == 5)
    let start = entry.readingStart(in: list, fromShelf: true)
    #expect(start.chapter == 1 && start.position == 0.42)
    let moved = entry.readingStart(in: toc(["序", "卷一", "一", "二", "三", "四"], volumes: [1]), fromShelf: true)
    #expect(moved.chapter == 2 && moved.position == 0.42)
}

@MainActor @Test func novelShelfChecksShareATapAndIsolateFailures() async {
    let books = (0..<6).map { NovelBook(sourceKey: $0 == 5 ? NovelLibrary.localSourceKey : "s", url: "u\($0)", name: "书\($0)") }
    let shelf = books.map { NovelLibrary.ShelfBook(book: $0, chapterCount: 2) }
    var asked: [String] = [], received: [String] = []
    let list = toc(["一", "二", "三"])
    let checks = NovelShelfChecks(fetch: { book in
        asked.append(book.url)
        if book == books[1] { throw URLError(.timedOut) }
        return list
    }) { book, _ in received.append(book.url) }
    checks.start(Array(shelf.prefix(4)))
    checks.start(shelf)
    // A tap on a queued book moves its check ahead without starting a second request.
    let tapped = await checks.result(for: books[4])
    #expect(tapped == list)
    for book in books { _ = await checks.result(for: book) }
    #expect(asked.sorted() == ["u0", "u1", "u2", "u3", "u4"])
    #expect(received.sorted() == ["u0", "u2", "u3", "u4"])
}

@MainActor @Test func novelShelfCheckOneBookRunsOnceBehindAnOpening() async {
    let book = NovelBook(sourceKey: "s", url: "u", name: "书")
    var asked = 0, received = 0
    let list = toc(["一", "二"])
    let checks = NovelShelfChecks(fetch: { _ in asked += 1; return list }) { _, _ in received += 1 }
    checks.start(book)
    checks.start(book)
    #expect(await checks.result(for: book) == list)
    checks.start(book)
    #expect(asked == 1 && received == 1)
}

@Test func novelShelfKeepsUpdatesWhenSavingAnOlderReader() throws {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书")
    let old = toc(["一", "二", "三"])
    let latest = toc(["一", "二", "三", "四", "五"])
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 1, chapterTitle: "二", chapterCount: 3, position: 0.6)
    entry.found(chapters: latest)
    entry.read(old[1], of: book, count: old.count, chapters: old)
    #expect(entry.chapterCount == 5 && entry.newChapters == 2)
    #expect(entry.readingStart(in: latest, fromShelf: true).chapter == 1)
    // An older shelf file with a pending update can still open the first new chapter.
    let legacy = NovelLibrary.ShelfBook(book: book, chapterIndex: 2, chapterTitle: "三", chapterCount: 5,
                                       position: 0.6, newChapters: 2)
    let restored = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONEncoder().encode(legacy))
    let start = restored.readingStart(in: latest, fromShelf: true)
    #expect(start.chapter == 3 && start.position == 0)
    let offline = restored.readingStart(in: old, fromShelf: true)
    #expect(offline.chapter == 2 && offline.position == 0.6)
}

@Test func novelSyncKeepsLaterBookmarksAcrossSources() {
    let a = NovelBook(sourceKey: "a", url: "https://a/1", name: "Book", author: "A")
    let b = NovelBook(sourceKey: "b", url: "https://b/1", name: "Book", author: "A")
    let mark = NovelBookmark(chapterIndex: 0, chapterTitle: "Start", position: 0.1, excerpt: "x")
    let edited = NovelLibrary.ShelfBook(book: a, bookmarks: [mark])
    let read = NovelLibrary.ShelfBook(book: b, chapterIndex: 2, position: 0.7)
    let merged = edited.takingPlace(of: read)
    #expect(merged.book == b && merged.chapterIndex == 2 && merged.position == 0.7)
    #expect(merged.matchedBookmarks(in: []) == [mark])
    var short = merged
    let missing = NovelBookmark(chapterIndex: 9, chapterTitle: "Later", position: 0.2, excerpt: "y")
    short.mark(missing)
    #expect(short.matchedBookmarks(in: toc(["Start"])).last == missing)
    #expect(merged.matchedBookmarks(in: toc(["Preface", "Start", "End"])).first?.chapterIndex == 1)
}

/// A note on a bookmark (#7935) is kept, and a bookmark saved before notes still loads without one.
@Test func novelBookmarkNoteIsKeptAndOldBookmarksLoad() throws {
    let marked = NovelBookmark(chapterIndex: 3, chapterTitle: "c", position: 0.5, excerpt: "three", note: "伏笔")
    let saved = try JSONDecoder().decode(NovelBookmark.self, from: JSONEncoder().encode(marked))
    #expect(saved == marked && saved.note == "伏笔")

    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(marked)) as? [String: Any])
    object["note"] = nil
    let old = try JSONDecoder().decode(NovelBookmark.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.note == nil && old.excerpt == "three")
}

/// Pulling the shelf to refresh (#10561): every book is asked again, also one this visit already checked, and the pull
/// ends when all of them answered.
@MainActor @Test func novelShelfRestartAsksCheckedBooksAgain() async {
    let books = (0..<5).map { NovelBook(sourceKey: $0 == 4 ? NovelLibrary.localSourceKey : "s", url: "u\($0)", name: "书\($0)") }
    let shelf = books.map { NovelLibrary.ShelfBook(book: $0, chapterCount: 2) }
    var asked: [String] = [], received = 0
    let list = toc(["一", "二"])
    let checks = NovelShelfChecks(fetch: { asked.append($0.url); return list }) { _, _ in received += 1 }
    checks.start(books[0])
    _ = await checks.result(for: books[0])
    await checks.restart(shelf)
    #expect(asked.sorted() == ["u0", "u0", "u1", "u2", "u3"])
    #expect(received == 5)
}

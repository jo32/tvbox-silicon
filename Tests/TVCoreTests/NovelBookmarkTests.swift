import Foundation
import Testing
@testable import TVCore

private func toc(_ titles: [String], volumes: Set<Int> = []) -> [NovelChapter] {
    titles.enumerated().map { NovelChapter(index: $0, title: $1, url: "u\($0)", isVolume: volumes.contains($0)) }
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

@Test func novelShelfPreservesEarlierPlacesAndHandlesUnknownCounts() {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书")
    let list = toc(["卷一", "一", "二", "三", "四"], volumes: [0])
    var entry = NovelLibrary.ShelfBook(book: book)
    entry.found(chapters: Array(list.prefix(3)))
    #expect(entry.chapterCount == 3 && entry.book.lastChapter == "二")
    #expect(entry.newChapters == 0 && entry.newSince == nil)
    entry.found(chapters: list)
    #expect(entry.newChapters == 2)
    #expect(entry.book.lastChapter == "四" && !entry.started)
    #expect(entry.readingStart(in: list, fromShelf: true).chapter == 1)
    entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 1, chapterTitle: "一", chapterCount: 3, position: 0.42)
    entry.found(chapters: list)
    entry.found(chapters: [])
    #expect(entry.newChapters == 2 && entry.chapterCount == 5 && entry.book.lastChapter == "四")
    let start = entry.readingStart(in: list, fromShelf: true)
    #expect(start.chapter == 1 && start.position == 0.42)
    let moved = entry.readingStart(in: toc(["序", "卷一", "一", "二", "三", "四"], volumes: [1]), fromShelf: true)
    #expect(moved.chapter == 2 && moved.position == 0.42)
}

@Test func novelShelfRenamesTheLatestChapterWithoutMovingTheReaderOrRepeatingTheAlert() {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书", lastChapter: "二")
    let read = Date(timeIntervalSince1970: 100), found = read.addingTimeInterval(10)
    var entry = NovelLibrary.ShelfBook(book: book, chapterIndex: 1, chapterTitle: "二", chapterCount: 2, position: 0.6, updated: read)
    entry.found(chapters: toc(["一", "二", "三", "卷二"], volumes: [3]), at: found)
    #expect(entry.book.lastChapter == "三" && entry.newChapters == 1)

    entry.found(chapters: toc(["一", "二", "三 相遇", "卷二"], volumes: [3]), at: found.addingTimeInterval(10))
    #expect(entry.book.lastChapter == "三 相遇")
    #expect(entry.newChapters == 1 && entry.newSince == found)
    #expect(entry.chapterIndex == 1 && entry.chapterTitle == "二" && entry.position == 0.6 && entry.updated == read)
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

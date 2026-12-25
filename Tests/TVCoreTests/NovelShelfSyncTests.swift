import Foundation
import Testing
@testable import TVCore

private func syncChapters(_ count: Int) -> [NovelChapter] {
    (0..<count).map { NovelChapter(index: $0, title: "第\($0)章 红月", url: "u\($0)") }
}

/// #8254: reopening a book, leaving the reader or the app going to the background saves the same place again;
/// that must not make the book look read later. Moving the place does.
@Test func recordingTheSamePlaceKeepsWhenItWasReached() {
    let book = NovelBook(sourceKey: "s", url: "https://s/book", name: "书")
    let chapters = syncChapters(20)
    var entry = NovelLibrary.ShelfBook(book: book, chapterCount: 20)
    let first = Date(timeIntervalSince1970: 1_800_000_000)
    let moved = entry.record(chapters[5], of: book, count: 20, position: 0.42, chapters: chapters, at: first)
    #expect(moved && entry.updated == first && entry.chapterIndex == 5)
    let same = entry.record(chapters[5], of: book, count: 20, position: 0.42, chapters: chapters, at: first.addingTimeInterval(60))
    #expect(!same && entry.updated == first)
    let turned = entry.record(chapters[5], of: book, count: 20, position: 0.6, chapters: chapters, at: first.addingTimeInterval(70))
    #expect(turned && entry.updated == first.addingTimeInterval(70))
    let next = entry.record(chapters[6], of: book, count: 20, position: 0, chapters: chapters, at: first.addingTimeInterval(80))
    #expect(next && entry.updated == first.addingTimeInterval(80) && entry.chapterIndex == 6)
}

/// #8254: the phone reads on, then the Mac only adds a bookmark at its old place with a later clock. The phone's
/// newer place must survive, with the bookmark on both devices.
@Test @MainActor func aMacBookmarkDoesNotRollBackThePhonesNewerReadingPlace() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    phone.shelf = [syncBook(1, chapter: 5, updated: start)]
    mac.shelf = [syncBook(1, chapter: 5, updated: start)]
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.flush(now: start.addingTimeInterval(20))

    phone.shelf = [syncBook(1, chapter: 12, updated: start.addingTimeInterval(100))]
    phone.sync.flush(now: start.addingTimeInterval(110))

    mac.shelf[0].mark(NovelBookmark(chapterIndex: 5, chapterTitle: "第5章 红月", position: 0.2, excerpt: "克莱恩睁开眼睛",
                                    created: start.addingTimeInterval(300)))
    mac.sync.flush(now: start.addingTimeInterval(300))
    #expect(mac.shelf.first?.chapterIndex == 12)
    #expect(mac.shelf.first?.updated == start.addingTimeInterval(100))
    #expect(mac.shelf.first?.bookmarks.map(\.excerpt) == ["克莱恩睁开眼睛"])

    phone.sync.flush(now: start.addingTimeInterval(400))
    #expect(phone.shelf.first?.chapterIndex == 12)
    #expect(phone.shelf.first?.bookmarks.map(\.excerpt) == ["克莱恩睁开眼睛"])
}

/// #8254: the Mac re-saves its old place later (opening, leaving or backgrounding the reader). The place did not
/// move, so the phone's newer place stays on both devices.
@Test @MainActor func savingTheSamePlaceOnAnOlderReaderDoesNotRollBackTheNewerPlace() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let chapters = syncChapters(20)
    phone.shelf = [syncBook(1, chapter: 5, updated: start)]
    mac.shelf = [syncBook(1, chapter: 5, updated: start)]
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.flush(now: start.addingTimeInterval(20))

    let phoneBook = phone.shelf[0].book
    phone.shelf[0].record(chapters[12], of: phoneBook, count: 20, position: 0.3, chapters: chapters, at: start.addingTimeInterval(100))
    phone.sync.flush(now: start.addingTimeInterval(110))

    let macBook = mac.shelf[0].book
    mac.shelf[0].record(chapters[5], of: macBook, count: 20, position: 0.42, chapters: chapters, at: start.addingTimeInterval(300))
    #expect(mac.shelf[0].updated == start)
    mac.sync.flush(now: start.addingTimeInterval(300))
    #expect(mac.shelf.first?.chapterIndex == 12)

    phone.sync.flush(now: start.addingTimeInterval(400))
    #expect(phone.shelf.first?.chapterIndex == 12)
}

/// The regression guard: a place read more recently still wins, forward or deliberately back, however late it is
/// noticed.
@Test @MainActor func theLaterReadingPlaceStillWins() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    phone.shelf = [syncBook(1, chapter: 5, updated: start)]
    mac.shelf = [syncBook(1, chapter: 5, updated: start)]
    phone.sync.flush(now: start.addingTimeInterval(10))
    mac.sync.flush(now: start.addingTimeInterval(20))

    phone.shelf[0].chapterIndex = 12
    phone.shelf[0].chapterTitle = "第12章 红月"
    phone.shelf[0].updated = start.addingTimeInterval(100)
    phone.sync.flush(now: start.addingTimeInterval(110))
    mac.shelf[0].chapterIndex = 15
    mac.shelf[0].chapterTitle = "第15章 红月"
    mac.shelf[0].updated = start.addingTimeInterval(200)
    mac.sync.flush(now: start.addingTimeInterval(210))
    #expect(mac.shelf.first?.chapterIndex == 15)
    phone.sync.flush(now: start.addingTimeInterval(220))
    #expect(phone.shelf.first?.chapterIndex == 15)

    // A bookmark at the newer place still travels.
    phone.shelf[0].mark(NovelBookmark(chapterIndex: 15, chapterTitle: "第15章 红月", position: 0.5, excerpt: "…",
                                      created: start.addingTimeInterval(300)))
    phone.sync.flush(now: start.addingTimeInterval(300))
    mac.sync.flush(now: start.addingTimeInterval(400))
    #expect(mac.shelf.first?.bookmarks.count == 1 && mac.shelf.first?.chapterIndex == 15)

    // Deliberately going back to an earlier chapter is a newer reading place too.
    phone.shelf[0].chapterIndex = 3
    phone.shelf[0].chapterTitle = "第3章 红月"
    phone.shelf[0].updated = start.addingTimeInterval(500)
    phone.sync.flush(now: start.addingTimeInterval(510))
    mac.sync.flush(now: start.addingTimeInterval(520))
    #expect(mac.shelf.first?.chapterIndex == 3)
    #expect(phone.shelf.first?.chapterIndex == 3)
}

@Test @MainActor func idleReaderKeepsAdoptedPlaceAndStableBookmarkStamp() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var reader = NovelLibrary.ReaderProgress()
    let opened = syncBook(1, chapter: 5, updated: start)
    mac.shelf = [opened]
    mac.sync.flush(now: start)
    let initial = reader.moved(to: 5, position: 0.4)
    #expect(initial)
    phone.shelf = [syncBook(1, chapter: 12, updated: start.addingTimeInterval(10))]
    phone.sync.flush(now: start.addingTimeInterval(11))
    mac.sync.flush(now: start.addingTimeInterval(12))
    #expect(mac.shelf[0].chapterIndex == 12)
    let relayout = reader.moved(to: 5, position: 0.398, relayout: true)
    #expect(!relayout)
    let background = reader.moved(to: 5, position: 0.398)
    #expect(!background)
    // A stale local copy with a new bookmark is combined even when the cloud has nothing new.
    mac.shelf = [opened]
    mac.shelf[0].mark(NovelBookmark(chapterIndex: 5, chapterTitle: opened.chapterTitle, position: 0.4, excerpt: "here"))
    mac.sync.flush(now: start.addingTimeInterval(20))
    #expect(mac.shelf[0].chapterIndex == 12)
    let stamped = cloud.values["sync.novelShelf"]
    mac.sync.flush(now: start.addingTimeInterval(30))
    phone.sync.flush(now: start.addingTimeInterval(40))
    #expect(cloud.values["sync.novelShelf"] == stamped)
    #expect(phone.shelf[0].bookmarks == mac.shelf[0].bookmarks && phone.shelf[0].bookmarks.count == 1)
    let backward = reader.moved(to: 5, position: 0.2)
    #expect(backward)
}

/// A picked cover stands over the source's own (#2046); between devices the later choice wins, also when it was to go
/// back to the source's cover, and shelves saved before still decode.
@Test func shelfCoverOverride() throws {
    let book = NovelBook(sourceKey: "a", url: "u", name: "n", cover: "own.jpg")
    var entry = NovelLibrary.ShelfBook(book: book)
    #expect(entry.displayBook.cover == "own.jpg")
    let old = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONEncoder().encode(entry))
    #expect(old.coverOverride == nil && old.coverChosen == nil)
    entry.chooseCover("picked.jpg", at: Date(timeIntervalSince1970: 100))
    #expect(entry.displayBook.cover == "picked.jpg" && entry.book.cover == "own.jpg")
    let untouched = NovelLibrary.ShelfBook(book: book)
    #expect(entry.takingPlace(of: untouched).coverOverride == "picked.jpg")
    #expect(untouched.takingPlace(of: entry).coverOverride == "picked.jpg")
    var restored = entry
    restored.chooseCover(nil, at: Date(timeIntervalSince1970: 200))
    #expect(entry.takingPlace(of: restored).coverOverride == nil)
    #expect(restored.takingPlace(of: entry).coverOverride == nil)
    let elsewhere = NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "b", url: "v", name: "n", cover: "b.jpg"))
    #expect(entry.takingPlace(of: elsewhere).coverOverride == "picked.jpg")
    let decoded = try JSONDecoder().decode(NovelLibrary.ShelfBook.self, from: JSONEncoder().encode(entry))
    #expect(decoded.coverOverride == "picked.jpg" && decoded.coverChosen == entry.coverChosen)
}

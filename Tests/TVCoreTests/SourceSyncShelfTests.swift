import Foundation
import Testing
@testable import TVCore

func syncComic(_ index: Int) -> MangaComic {
    MangaComic(id: "comic-\(index)", sourceKey: "copy_manga", title: "关于我转生变成史莱姆这档事 \(index)", subtitle: "伏濑 / 川上泰树",
               cover: "https://hi77-overseas.mangafuna.xyz/guanyuwozhuanshengbianchengshilaimu/cover/\(1_690_428_316 + index).jpg.328x422.jpg",
               tags: ["奇幻", "冒险", "转生"], description: String(repeating: "史莱姆在异世界的冒险。", count: 30), stars: 9.1)
}

func syncProgress(_ index: Int, chapter: Int, at date: Date) -> MangaLibrary.Progress {
    MangaLibrary.Progress(comic: syncComic(index), chapterID: "8f2d3c1e-4b5a-\(chapter)", chapterTitle: "第\(chapter)话 魔王的觉醒",
                          chapterIndex: chapter, chapterCount: 120, page: 12, pageCount: 40, updated: date)
}

func syncBook(_ index: Int, chapter: Int = 10, updated: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> NovelLibrary.ShelfBook {
    let book = NovelBook(sourceKey: "https://www.biquge.example", url: "https://www.biquge.example/book/\(9000 + index)/", name: "诡秘之主 \(index)",
                         author: "爱潜水的乌贼", kind: "玄幻,连载", intro: String(repeating: "蒸汽与机械的浪潮中，谁能触及非凡？", count: 12),
                         cover: "https://www.biquge.example/files/article/image/9/\(9000 + index)/\(9000 + index)s.jpg", lastChapter: "第一千三百九十四章 完本感言",
                         wordCount: "446.5万字", tocURL: "https://www.biquge.example/book/\(9000 + index)/index.html", variables: ["session": "s3cr3t-\(index)"])
    return NovelLibrary.ShelfBook(book: book, added: updated, chapterIndex: chapter, chapterTitle: "第\(chapter)章 红月", chapterCount: 1394,
                                  position: 0.42, updated: updated)
}

/// #2983: Continue Reading on one device shows where the other stopped, the place read last winning even when the other
/// device uploads later.
@Test @MainActor func theComicPlaceReadLastWins() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), pad = SourceSyncDevice(cloud)
    defer { phone.clean(); pad.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    pad.history = [syncProgress(1, chapter: 5, at: start)]
    phone.history = [syncProgress(1, chapter: 7, at: start.addingTimeInterval(60)), syncProgress(2, chapter: 1, at: start.addingTimeInterval(30))]
    phone.sync.flush(now: start.addingTimeInterval(90))
    pad.sync.flush(now: start.addingTimeInterval(120))
    phone.sync.flush(now: start.addingTimeInterval(150))
    #expect(pad.history.map(\.chapterIndex) == [7, 1])
    #expect(phone.history.map(\.chapterIndex) == [7, 1])
    // Taken off Continue Reading on the pad: gone from the phone too.
    pad.history.removeAll { $0.chapterIndex == 1 }
    pad.sync.flush(now: start.addingTimeInterval(180))
    phone.sync.flush(now: start.addingTimeInterval(210))
    #expect(phone.history.map(\.comic.id) == ["comic-1"])
}

/// #2165: the Mac and the iPhone read the same book. Each had it on its shelf before sync covered books; the place read
/// last wins though the Mac syncs later, and a bookmark (which doesn't move the place) still travels.
@Test @MainActor func theBookPlaceReadLastWinsAndBookmarksTravel() {
    let cloud = SourceSyncCloud(), phone = SourceSyncDevice(cloud), mac = SourceSyncDevice(cloud)
    defer { phone.clean(); mac.clean() }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    mac.shelf = [syncBook(1, chapter: 10, updated: start)]
    phone.shelf = [syncBook(1, chapter: 12, updated: start.addingTimeInterval(600))]
    phone.sync.flush(now: start.addingTimeInterval(700))
    mac.sync.flush(now: start.addingTimeInterval(800))
    phone.sync.flush(now: start.addingTimeInterval(900))
    #expect(mac.shelf.map(\.chapterIndex) == [12])
    #expect(phone.shelf.map(\.chapterIndex) == [12])

    mac.shelf[0].mark(NovelBookmark(chapterIndex: 12, chapterTitle: "第12章 红月", position: 0.5, excerpt: "克莱恩睁开眼睛", created: start.addingTimeInterval(1000)))
    mac.sync.flush(now: start.addingTimeInterval(1000))
    phone.sync.flush(now: start.addingTimeInterval(1100))
    #expect(phone.shelf.first?.bookmarks.map(\.excerpt) == ["克莱恩睁开眼睛"])
    #expect(phone.shelf.first?.chapterIndex == 12)

    phone.shelf = []
    phone.sync.flush(now: start.addingTimeInterval(1200))
    mac.sync.flush(now: start.addingTimeInterval(1300))
    #expect(mac.shelf.isEmpty)
}

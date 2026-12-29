import Foundation
import Testing
@testable import TVCore

@Suite struct NovelBookshelfTests {
    private func entry(_ name: String, audio: Bool = false, source: String = "s", chapter: Int = 0, count: Int = 0, position: Double = 0, new: Int = 0,
                       marks: [NovelBookmark] = []) -> NovelLibrary.ShelfBook {
        .init(book: NovelBook(sourceKey: source, url: name, name: name, isAudio: audio), chapterIndex: chapter, chapterCount: count, position: position,
              bookmarks: marks, newChapters: new)
    }

    @Test func categoriesNarrowTheShelf() {
        let shelf = [entry("b", chapter: 3, count: 10), entry("a", new: 2), entry("c", audio: true), entry("d", source: NovelLibrary.localSourceKey)]
        func names(_ category: NovelBookshelf.Category) -> [String] { NovelBookshelf.entries(shelf, category: category, sort: .title).map(\.book.name) }
        #expect(names(.all) == ["a", "b", "c", "d"])
        #expect(names(.reading) == ["b"])
        #expect(names(.new) == ["a"])
        #expect(names(.books) == ["a", "b", "d"])
        #expect(names(.audiobooks) == ["c"])
        #expect(names(.imported) == ["d"])
        #expect(names(.bookmarks).isEmpty)
    }

    @Test func offersOnlyWhatHelps() {
        #expect(NovelBookshelf.offered([entry("a")]) == [.all, .reading, .new, .bookmarks])
        #expect(NovelBookshelf.offered([entry("a"), entry("b", audio: true)]).contains(.audiobooks))
        #expect(NovelBookshelf.offered([entry("a", source: NovelLibrary.localSourceKey)]).contains(.imported))
    }

    @Test func hiddenAudiobooksLeaveOnlyBooks() {
        let shelf = [entry("a"), entry("b", audio: true), entry("c")]
        #expect(NovelBookshelf.kept(shelf, hidingAudiobooks: false).map(\.book.name) == ["a", "b", "c"])
        let kept = NovelBookshelf.kept(shelf, hidingAudiobooks: true)
        #expect(kept.map(\.book.name) == ["a", "c"])
        #expect(!NovelBookshelf.offered(kept).contains(.audiobooks))
        #expect(NovelBookshelf.kept([entry("b", audio: true)], hidingAudiobooks: true).isEmpty)
    }

    @Test func progressCountsThePlaceInTheChapter() {
        let half = entry("a", chapter: 4, count: 10, position: 0.5)
        #expect(half.count?.read == 5 && half.count?.total == 10)
        #expect(abs(half.fraction - 0.45) < 0.001)
        #expect(entry("a", count: 10).count?.read == 0)
        #expect(entry("a", count: 10).fraction == 0)
        #expect(entry("a", chapter: 3).count == nil)
        // The source dropped chapters since.
        #expect(entry("a", chapter: 12, count: 10).count?.read == 10)
        #expect(entry("a", chapter: 12, count: 10).fraction == 1)
    }
}

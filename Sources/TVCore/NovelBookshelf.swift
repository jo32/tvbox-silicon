import Foundation

/// The novel bookshelf narrowed to one category, in the order chosen.
public enum NovelBookshelf {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case all, reading, new, bookmarks, books, audiobooks, imported
        public var id: String { rawValue }
    }

    /// Whether the Novels page's bookshelf leaves audiobooks to the Audiobooks page (#10740). Off unless chosen.
    public static let hidesAudiobooksKey = "novel.shelfHidesAudiobooks"
    /// The books the Novels page's bookshelf holds. Nothing is removed: the Audiobooks page still lists them all.
    public static func kept(_ shelf: [NovelLibrary.ShelfBook], hidingAudiobooks: Bool) -> [NovelLibrary.ShelfBook] {
        hidingAudiobooks ? shelf.filter { !$0.book.isAudio } : shelf
    }

    public static func entries(_ shelf: [NovelLibrary.ShelfBook], category: Category, sort: NovelLibrary.ShelfSort) -> [NovelLibrary.ShelfBook] {
        NovelLibrary.sorted(shelf, by: sort).filter { holds($0, category) }
    }

    static func holds(_ entry: NovelLibrary.ShelfBook, _ category: Category) -> Bool {
        switch category {
        case .all: true
        case .reading: entry.started
        case .new: entry.newChapters > 0
        case .bookmarks: !entry.bookmarks.isEmpty
        case .books: !entry.book.isAudio
        case .audiobooks: entry.book.isAudio
        case .imported: NovelLibrary.isLocal(entry.book)
        }
    }

    /// The categories worth offering: books and audiobooks apart only on a shelf that has both, imported books only once
    /// there are some.
    public static func offered(_ shelf: [NovelLibrary.ShelfBook]) -> [Category] {
        let audio = shelf.contains(where: \.book.isAudio), text = shelf.contains { !$0.book.isAudio }
        return Category.allCases.filter {
            switch $0 {
            case .books, .audiobooks: audio && text
            case .imported: shelf.contains { NovelLibrary.isLocal($0.book) }
            default: true
            }
        }
    }
}

extension NovelLibrary.ShelfBook {
    /// The chapter being read and how many there are. Nil when the number of chapters isn't known.
    public var count: (read: Int, total: Int)? {
        guard chapterCount > 0 else { return nil }
        return (started ? min(chapterIndex + 1, chapterCount) : 0, chapterCount)
    }
    /// How much of the book is behind the reader, 0 to 1, the place in the chapter counted.
    public var fraction: Double {
        guard started, chapterCount > 0 else { return 0 }
        return min(1, max(0, (Double(chapterIndex) + min(1, max(0, position))) / Double(chapterCount)))
    }
    /// How much of the book is behind the reader in whole percent, 0 to 100, the place in the chapter counted.
    public var percent: Int {
        guard started, chapterCount > 0 else { return 0 }
        return min(100, max(0, Int((fraction * 100 + 1e-9).rounded(.down))))
    }
}

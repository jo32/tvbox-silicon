import SwiftUI
import TVCore

/// A book as a shelf shows it, whichever kind it is: a comic or a novel.
struct ShelfVolume: Identifiable, Hashable {
    enum Cover: Hashable {
        case comic(source: String, url: String)
        case book(NovelBook)
    }
    let id: String
    var title: String
    /// The line under the title: who made it, or where it is from.
    var detail: String
    var cover: Cover
    /// Chapters since the reader last looked: the NEW ribbon.
    var newChapters = 0
    var read: Int?
    var total: Int?
    /// How much of it is read, 0 to 1.
    var fraction = 0.0
    var started = false
    var isAudio = false
    /// Set to show its Bangumi score.
    var scored: ReadingCommunity.Book?
    /// For a novel: the chapter being read, how far it is read in whole percent and what it is about (#10782).
    var chapter = ""
    var blurb = ""
    var percent = 0
    var count: (read: Int, total: Int)? { if let read, let total { (read, total) } else { nil } }
}

@MainActor extension ShelfVolume {
    /// The cover drawn for it when it has no picture.
    var drawn: CGImage? {
        switch cover {
        case .comic: DrawnCover.picture(title: title, author: detail)
        case .book(let book): DrawnCover.picture(title: book.name, author: book.author)
        }
    }
}

@MainActor extension ShelfVolume.Cover {
    nonisolated var key: String {
        switch self {
        case .comic(let source, let url): source + "\n" + url
        case .book(let book): "book\n" + (book.cover.isEmpty ? book.name + "\n" + book.author : book.cover)
        }
    }
    /// No picture to ask for: its colour is its drawn cover's cloth.
    nonisolated var bare: Bool {
        switch self {
        case .comic(_, let url): url.isEmpty
        case .book(let book): book.coverRequest == nil
        }
    }
    /// The picture when it is at hand already.
    var kept: CGImage? {
        switch self {
        case .comic: MangaCoverCache.shared.image(key)
        case .book(let book): book.coverRequest == nil ? DrawnCover.picture(title: book.name, author: book.author) : nil
        }
    }
    func image() async -> CGImage? {
        switch self {
        case .comic(let source, let url): return await MangaCover.image(source: source, url: url)
        case .book(let book):
            guard let request = book.coverRequest else { return kept }
            return await PosterPalette.image(request.url, headers: request.headers, pixels: 720)
        }
    }
    /// For a large place.
    func sharp(width: CGFloat) async -> CGImage? {
        switch self {
        case .comic(let source, let url): return await MangaCover.sharp(source: source, url: url, width: width)
        case .book(let book):
            guard let request = book.coverRequest else { return kept }
            return await PosterPalette.image(request.url, headers: request.headers, pixels: Int(width * 1.5))
        }
    }
}

/// A book's cover; `small` leaves out what can't be read on a spine.
struct ShelfCover: View {
    let entry: ShelfVolume
    var small = false
    /// The drawn cover while the picture loads, too.
    var atOnce = true
    var body: some View {
        switch entry.cover {
        case .comic(let source, let url): MangaCover(source: source, url: url, title: entry.title, author: entry.detail, small: small, atOnce: atOnce)
        case .book(let book):
            if small {
                PosterImage(url: book.coverRequest?.url, headers: book.coverRequest?.headers ?? [:], symbol: "book.closed",
                            drawn: DrawnCover(title: book.name, wordless: true), atOnce: atOnce)
            } else { NovelCover(book: book, atOnce: atOnce) }
        }
    }
}

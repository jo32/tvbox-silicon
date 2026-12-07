import Foundation
import Testing
@testable import TVCore

/// #1816: saved chapter text is kept under a budget; the books changed longest ago go first.
@Test func novelTextTrimDropsTheOldestBooksFirst() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "novel-text-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = FileManager.default
    for (index, name) in ["old", "middle", "new"].enumerated() {
        let book = root.appending(path: name)
        try manager.createDirectory(at: book, withIntermediateDirectories: true)
        try Data(count: 400).write(to: book.appending(path: "1.json"))
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(1_000 * (index + 1)))], ofItemAtPath: book.path)
    }
    // Under the limit: nothing goes.
    NovelBooks.trim(root, limit: 2_000)
    #expect(try manager.contentsOfDirectory(atPath: root.path).sorted() == ["middle", "new", "old"])
    // 1200 bytes over a 1000-byte limit: down to 80% of it, oldest first.
    NovelBooks.trim(root, limit: 1_000)
    #expect(try manager.contentsOfDirectory(atPath: root.path).sorted() == ["middle", "new"])
    NovelBooks.trim(root, limit: 700)
    #expect(try manager.contentsOfDirectory(atPath: root.path).sorted() == ["new"])
}

/// #4387: the cache page lists the saved text and can delete it all; a book's table of contents is
/// space, but not a chapter.
@Test func novelSavedTextCountsChaptersAndClearsAll() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "novel-text-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = FileManager.default
    let book = root.appending(path: "book")
    try manager.createDirectory(at: book, withIntermediateDirectories: true)
    try Data(count: 100).write(to: book.appending(path: "toc.json"))
    try Data(count: 400).write(to: book.appending(path: "0-abc.json"))
    try Data(count: 600).write(to: book.appending(path: "1-def.json"))
    let saved = NovelBooks.savedText(in: root)
    #expect(saved.chapters == 2)
    #expect(saved.bytes == 1_100)
    NovelBooks.clearSavedText(in: root)
    #expect(try manager.contentsOfDirectory(atPath: root.path).isEmpty)
    #expect(NovelBooks.savedText(in: root).chapters == 0)
}

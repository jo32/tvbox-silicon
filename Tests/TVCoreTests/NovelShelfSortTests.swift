import Foundation
import Testing
@testable import TVCore

@Test func novelShelfSorts() {
    func entry(_ name: String, _ author: String, added: TimeInterval, updated: TimeInterval) -> NovelLibrary.ShelfBook {
        var book = NovelLibrary.ShelfBook(book: NovelBook(sourceKey: "s", url: name, name: name, author: author),
                                          added: Date(timeIntervalSince1970: added))
        book.updated = Date(timeIntervalSince1970: updated)
        return book
    }
    let shelf = [entry("Beta", "Zed", added: 1, updated: 30),
                 entry("Alpha", "Zed", added: 3, updated: 10),
                 entry("Gamma", "Amy", added: 2, updated: 20)]
    #expect(NovelLibrary.sorted(shelf, by: .title).map(\.book.name) == ["Alpha", "Beta", "Gamma"])
    #expect(NovelLibrary.sorted(shelf, by: .author).map(\.book.name) == ["Gamma", "Alpha", "Beta"])
    #expect(NovelLibrary.sorted(shelf, by: .added).map(\.book.name) == ["Alpha", "Gamma", "Beta"])
    #expect(NovelLibrary.sorted(shelf, by: .recent).map(\.book.name) == NovelLibrary.shown(shelf).map(\.book.name))
}

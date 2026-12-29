import Foundation
import Testing
@testable import TVCore

/// #10782: a novel on the Cover Flow shelf says how far it is read, the chapter it stopped in and what it is about.

private let shelfRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func shelfSource(_ path: String) throws -> String {
    try String(contentsOf: shelfRoot.appending(path: path), encoding: .utf8)
}

private func shelfEntry(chapter: Int = 0, count: Int = 0, position: Double = 0, title: String = "") -> NovelLibrary.ShelfBook {
    .init(book: NovelBook(sourceKey: "s", url: "book", name: "Book"), chapterIndex: chapter, chapterTitle: title, chapterCount: count, position: position)
}

@Test func percentTellsHowFarANovelIsRead() {
    #expect(shelfEntry().percent == 0)
    #expect(shelfEntry(count: 10).percent == 0)
    #expect(shelfEntry(chapter: 4, count: 10, position: 0.5).percent == 45)
    #expect(shelfEntry(chapter: 1, count: 3).percent == 33)
    #expect(shelfEntry(chapter: 2, count: 4, position: 0.5).percent == 62)
    #expect(shelfEntry(chapter: 12, count: 10).percent == 100)
}

@Test func readPercentLabelIsLocalizedInEveryLanguage() throws {
    for language in ["en", "zh-Hans", "zh-Hant", "ja", "ko"] {
        let strings = try shelfSource("Sources/TVCore/Resources/\(language).lproj/Localizable.strings")
        #expect(strings.contains("\"Read %lld%%\""))
    }
}

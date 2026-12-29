import Foundation
import Testing
@testable import TVCore

/// #10782: a novel on the Cover Flow shelf says how far it is read, the chapter it stopped in and what it is about,
/// with the way back into it. The app's views can't run in a unit test, so their wiring is read from the source.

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

@Test func novelShelfCarriesWhatCoverFlowShows() throws {
    let volume = try shelfSource("App/ShelfVolume.swift")
    #expect(volume.contains("var chapter = \"\""))
    #expect(volume.contains("var blurb = \"\""))
    #expect(volume.contains("var percent = 0"))

    let shelf = try shelfSource("App/NovelBookshelfView.swift")
    #expect(shelf.contains("book.intro.split(whereSeparator: \\.isNewline)"))
    #expect(shelf.contains("chapterTitle.isEmpty ? L10n.text(\"Chapter %lld\", chapterIndex + 1) : chapterTitle"))
    #expect(shelf.contains("chapter = book.lastChapter.trimmingCharacters(in: .whitespacesAndNewlines)"))
    #expect(shelf.contains("chapter: chapter, blurb: blurb, percent: percent"))
}

@Test func coverFlowShowsNovelProgressChapterBlurbAndContinue() throws {
    let stage = try shelfSource("App/BookshelfStage.swift")
    let start = try #require(stage.firstIndex(of: "@ViewBuilder private func flowWords("))
    let end = try #require(stage[start...].firstIndex(of: "@ViewBuilder private func flowCard("))
    let flow = String(stage[start..<end])
    #expect(flow.contains("if case .book = entry.cover"))
    #expect(flow.contains("L10n.text(\"Read %lld%%\", entry.percent)"))
    #expect(flow.contains("ContentText.display(entry.chapter)"))
    #expect(flow.contains("ContentText.display(entry.blurb)"))
    #expect(flow.contains("Task { await read(entry) }"))
    #expect(flow.contains("L10n.text(\"Continue Reading\")"))
    #expect(flow.contains("L10n.text(\"Continue Listening\")"))
    #expect(flow.contains("MangaShelfProgress(entry: entry)"))
    #expect(flow.contains(".accessibilityIdentifier(\"manga.shelf.continue\")"))
}

@Test func readPercentLabelIsLocalizedInEveryLanguage() throws {
    for language in ["en", "zh-Hans", "zh-Hant", "ja", "ko"] {
        let strings = try shelfSource("Sources/TVCore/Resources/\(language).lproj/Localizable.strings")
        #expect(strings.contains("\"Read %lld%%\""))
    }
}

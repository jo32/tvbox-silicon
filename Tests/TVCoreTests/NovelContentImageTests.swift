import Foundation
import Testing
@testable import TVCore

/// Source illustrations (#3584): a light novel chapter's <img> reaches the reader as a marker paragraph
/// with its address beside the text, instead of being stripped. No network: the page is a `data:` address.
@Test func sourceChapterKeepsItsIllustrations() async throws {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("novel-image-tests-\(UUID().uuidString)")
    }
    let key = "https://images-\(UUID().uuidString.prefix(8).lowercased()).example"
    let book = NovelBook(sourceKey: key, url: key + "/book/1", name: "Book", tocURL: key + "/book/1")
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": key, "bookSourceName": "Images",
        "ruleContent": ["content": "id.c@html"],
    ]))
    let html = "<div id=\"c\"><p>Before.</p><p><img src=\"https://cdn.example/pic.jpg\" alt=\"插图\"></p><p>After.</p></div>"
    let chapter = NovelChapter(index: 0, title: "第1章",
                               url: "data:text/html;base64," + Data(html.utf8).base64EncodedString())
    let content = try await NovelRuntime.shared.content(source, book: book, chapter: chapter, next: nil)
    #expect(content.paragraphs == ["Before.", NovelContent.imageMarker, "After."])
    let image = try #require(content.images?.first)
    #expect(content.images?.count == 1)
    #expect(image.url == "https://cdn.example/pic.jpg")
    #expect(image.alt == "插图")
    #expect(!image.file.isEmpty)
    await NovelRuntime.shared.reset(key)
}

/// A chapter saved before source illustrations existed still decodes, with no pictures.
@Test func savedChapterWithoutImagesStillDecodes() throws {
    let saved = try JSONDecoder().decode(NovelContent.self,
                                         from: Data(#"{"title":"t","paragraphs":["a"]}"#.utf8))
    #expect(saved.images == nil)
    let old = try JSONDecoder().decode(NovelContentImage.self,
                                       from: Data(#"{"file":"1.jpg","source":"x","alt":""}"#.utf8))
    #expect(old.url == nil)
}

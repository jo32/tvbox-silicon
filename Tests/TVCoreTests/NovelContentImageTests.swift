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

/// Mixed text/image spellings beyond <img>: Markdown, BBCode and a srcset-only <img> all become
/// marker paragraphs in place, in order.
@Test func mixedImageSpellingsBecomeMarkers() async throws {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("novel-image-tests-\(UUID().uuidString)")
    }
    let key = "https://mixed-\(UUID().uuidString.prefix(8).lowercased()).example"
    let book = NovelBook(sourceKey: key, url: key + "/book/1", name: "Book", tocURL: key + "/book/1")
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": key, "bookSourceName": "Mixed",
        "ruleContent": ["content": "id.c@html"],
    ]))
    let html = "<div id=\"c\"><p>Start.</p><p>![图一](https://cdn.example/a.jpg)</p>"
        + "<p>[img]https://cdn.example/b.jpg[/img]</p>"
        + "<p><img srcset=\"https://cdn.example/c.jpg 1x, https://cdn.example/c2.jpg 2x\" alt=\"图三\"></p>"
        + "<p>End.</p></div>"
    let chapter = NovelChapter(index: 0, title: "第1章",
                               url: "data:text/html;base64," + Data(html.utf8).base64EncodedString())
    let content = try await NovelRuntime.shared.content(source, book: book, chapter: chapter, next: nil)
    #expect(content.paragraphs == ["Start.", NovelContent.imageMarker, NovelContent.imageMarker,
                                    NovelContent.imageMarker, "End."])
    #expect(content.images?.map(\.url) == ["https://cdn.example/a.jpg", "https://cdn.example/b.jpg",
                                            "https://cdn.example/c.jpg"])
    #expect(content.images?.first?.alt == "图一")
    await NovelRuntime.shared.reset(key)
}

/// A picture's address can carry its own headers (`url,{options}`), as Legado sources write them: they are sent over the
/// source's own. Lazy pictures, a `src` beside a `srcset`, inline data and icon-font characters each read right.
@Test func illustrationsKeepTheirHeadersAndOrder() async throws {
    if NovelRuntime.profilesRoot == nil {
        NovelRuntime.profilesRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("novel-image-tests-\(UUID().uuidString)")
    }
    let key = "https://headers-\(UUID().uuidString.prefix(8).lowercased()).example"
    let book = NovelBook(sourceKey: key, url: key + "/book/1", name: "Book", tocURL: key + "/book/1")
    let source = try #require(NovelSource(object: [
        "bookSourceUrl": key, "bookSourceName": "Headers", "header": #"{"X-Site":"1","Referer":"https://site.example/"}"#,
        "ruleContent": ["content": "id.c@html"],
    ]))
    let html = "<div id=\"c\"><p>One\u{E000}.</p>"
        + #"<p><img src='https://cdn.example/a.jpg?x=1&amp;y=2,{"headers":{"Referer":"https://own.example/"}}'></p>"#
        + #"<p>Two.</p><p><img class="lazy" src="/blank.gif" data-original="https://cdn.example/b.jpg"></p>"#
        + #"<p><img src="data:image/png;base64,AAAA"></p>"#
        + #"<p><img srcset="https://cdn.example/c2.jpg 2x" src="https://cdn.example/c.jpg"></p><p>End.</p></div>"#
    let chapter = NovelChapter(index: 0, title: "1", url: "data:text/html;charset=utf-8;base64," + Data(html.utf8).base64EncodedString())
    let content = try await NovelRuntime.shared.content(source, book: book, chapter: chapter, next: nil)
    let marker = NovelContent.imageMarker
    #expect(content.paragraphs == ["One.", marker, "Two.", marker, marker, "End."])
    let images = try #require(content.images)
    #expect(images.map(\.url) == ["https://cdn.example/a.jpg?x=1&y=2", "https://cdn.example/b.jpg", "https://cdn.example/c.jpg"])
    #expect(images[0].headers?["Referer"] == "https://own.example/")
    #expect(images[0].headers?["X-Site"] == "1")
    #expect(images[1].headers?["Referer"] == "https://site.example/")
    #expect(Set(images.map(\.file)).count == 3)
    #expect(images.allSatisfy { $0.file.hasPrefix("web-") && !$0.file.contains("/") })
    await NovelRuntime.shared.reset(key)
}

/// A book's pictures count in the space its saved text takes, and aren't counted as chapters.
@Test func savedPicturesCountAsSpaceNotChapters() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("novel-pictures-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let pictures = root.appendingPathComponent("book/Images", isDirectory: true)
    try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
    try Data(count: 100).write(to: root.appendingPathComponent("book/toc.json"))
    try Data(count: 200).write(to: root.appendingPathComponent("book/0-abc.json"))
    try Data(count: 5_000).write(to: pictures.appendingPathComponent("web-1"))
    let saved = NovelBooks.savedText(in: root)
    #expect(saved.chapters == 1)
    #expect(saved.bytes == 5_300)
    NovelBooks.trim(root, limit: 5_000)
    #expect(NovelBooks.savedText(in: root).bytes == 0)
}

private final class PictureMockProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        // The site answers only a request that comes from its own page, as hotlink protection does.
        let allowed = request.value(forHTTPHeaderField: "Referer") == "https://site.example/"
        let page = request.url!.path == "/page.jpg"
        let response = HTTPURLResponse(url: request.url!, statusCode: allowed ? 200 : 403, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((page ? "<!doctype html><p>gone</p>" : "picture").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Pictures are downloaded with their headers into the book's folder; a refused one, or a web page in its place, is not kept.
@Test func illustrationsDownloadBesideTheText() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PictureMockProtocol.self]
    let http = HTTPClient(session: URLSession(configuration: config))
    let key = "https://pictures-\(UUID().uuidString.prefix(8).lowercased()).example"
    let book = NovelBook(sourceKey: key, url: key + "/book/1", name: "Book", tocURL: key + "/book/1")
    let referer = ["Referer": "https://site.example/"]
    let images = [NovelContentImage(file: "web-a", url: "https://cdn.example/a.jpg", headers: referer),
                  NovelContentImage(file: "web-b", url: "https://cdn.example/b.jpg"),
                  NovelContentImage(file: "web-c", url: "https://cdn.example/page.jpg", headers: referer)]
    #expect(!NovelLibrary.hasImages(book, images))
    await NovelLibrary.fetchImages(book, images, http: http)
    #expect(NovelLibrary.imageData(book, file: "web-a") == Data("picture".utf8))
    #expect(NovelLibrary.imageData(book, file: "web-b") == nil)
    #expect(NovelLibrary.imageData(book, file: "web-c") == nil)
    #expect(NovelLibrary.hasImages(book, [images[0]]))
    await NovelBooks.shared.clear(book)
    #expect(NovelLibrary.imageData(book, file: "web-a") == nil)
}

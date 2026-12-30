import CoreGraphics
import Foundation
import Testing
@testable import TVCore

@Suite struct MangaColoringTests {
    private func image(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }

    @Test func requestAndAnswer() throws {
        let canvas = try #require(MangaColoring.canvas(width: 700, height: 1000))
        let open = MangaColoring.body(MangaColoring.service(for: .apiKey(.openAI))!, canvas: canvas, picture: Data([1]))
        #expect(open["size"]?.string == "1024x1536")
        #expect(open["images"]?.array?.first?["image_url"]?.string == "data:image/jpeg;base64,AQ==")
        let router = MangaColoring.body(MangaColoring.service(for: .apiKey(APIKeyProvider.openRouter.connection!))!, canvas: canvas, picture: Data([1]))
        #expect(router["aspect_ratio"]?.string == "2:3")
        #expect(router["input_references"]?.array?.first?["image_url"]?["url"]?.string == "data:image/jpeg;base64,AQ==")
        #expect(try MangaColoring.picture(in: Data(#"{"data":[{"b64_json":"AQ=="}]}"#.utf8)) == Data([1]))
        #expect(throws: AgentFailure.self) { try MangaColoring.picture(in: Data("{}".utf8)) }
    }

    @Test func keepsPagesWithinTheBudget() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "manga-colors-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        var pages = MangaColoredPages(folder: folder)
        pages.keep(image(40, 60) { _ in }, "a")
        #expect(pages.image("a")?.width == 40)
        #expect(pages.image("b") == nil)
        pages.budget = 1
        pages.trim()
        #expect(pages.image("a") == nil)
    }

    @Test func pagesUnusedForDaysGo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "manga-colors-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = MangaColoredPages(folder: folder, life: 3 * 86_400)
        pages.keep(image(40, 60) { _ in }, "old")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -4 * 86_400)], ofItemAtPath: file.path)
        pages.keep(image(40, 60) { _ in }, "new")
        #expect(!pages.has("old") && pages.has("new"))
        // One a service was paid for stays.
        let paid = MangaColoredPages(folder: folder)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86_400)],
                                              ofItemAtPath: try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first).path)
        paid.trim()
        #expect(paid.has("new"))
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// A page of three bands, top to bottom.
private func bands(_ colors: [(CGFloat, CGFloat, CGFloat)], heights: [Int], width: Int = 8) -> CGImage {
    let height = heights.reduce(0, +)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    var top = 0
    for (color, band) in zip(colors, heights) {
        context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
        context.fill(CGRect(x: 0, y: height - top - band, width: width, height: band))
        top += band
    }
    return context.makeImage()!
}

private func pixel(_ image: CGImage, y: Int) -> [UInt8] {
    let data = image.dataProvider!.data! as Data, at = y * image.bytesPerRow
    return Array(data[at..<at + 3])
}

@Test func anExtensionsPartsPutACutPageBackInOrder() throws {
    // The site sent green, blue, red with red's band the tallest; the extension lists where each belongs.
    let page = bands([(0, 1, 0), (0, 0, 1), (1, 0, 0)], heights: [10, 10, 12])
    let drawing: [String: Any] = ["width": 8, "height": 32, "parts": [[0, 20, 8, 32, 0, 0, 8, 12], [0, 10, 8, 20, 0, 12, 8, 22], [0, 0, 8, 10, 0, 22, 8, 32]]]
    let result = try #require(TachiyomiPage.draw(drawing, page: page))
    #expect(result.width == 8 && result.height == 32)
    #expect(pixel(result, y: 0) == [255, 0, 0] && pixel(result, y: 11) == [255, 0, 0])
    #expect(pixel(result, y: 12) == [0, 0, 255] && pixel(result, y: 21) == [0, 0, 255])
    #expect(pixel(result, y: 22) == [0, 255, 0] && pixel(result, y: 31) == [0, 255, 0])
    #expect(TachiyomiPage.draw(["width": 8, "height": 32, "parts": [[Any]]()], page: page) == nil)
    #expect(TachiyomiPage.draw(["width": 1 << 20, "height": 1 << 20, "parts": [[0, 0, 8, 8, 0, 0, 8, 8]]], page: page) == nil)
}

@Test func anExtensionsPagesDoNotReuseOnesKeptStillCut() {
    let before = MangaImageRequest(source: "s", url: "u", page: true, comic: nil, chapter: nil)
    let now = MangaImageRequest(source: "s", url: "u", page: true, comic: nil, chapter: nil, extensionPage: true)
    #expect(before.key == "page\ns\nu" && now.key != before.key)
}

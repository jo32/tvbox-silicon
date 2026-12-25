import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TVCore

/// Standard maps left to previous/right to next; left-handed reverses both outer regions;
/// both-sides-next turns forward from either side (#8684, #7644) and leaves the centre quiet.
@Test func novelTapTurnModes() {
    let size = CGSize(width: 400, height: 800)
    let left = CGPoint(x: 100, y: 100)
    let right = CGPoint(x: 300, y: 100)
    let middle = CGPoint(x: 200, y: 400)
    #expect(NovelTapTurnHitTest.wakesMenu(location: middle, size: size))
    for point in [left, right, CGPoint(x: 200, y: 100), CGPoint(x: 40, y: 400), CGPoint(x: 200, y: 700)] {
        #expect(!NovelTapTurnHitTest.wakesMenu(location: point, size: size))
    }

    #expect(NovelTapTurnHitTest.pagedDirection(location: left, size: size, mode: .standard) == .previous)
    #expect(NovelTapTurnHitTest.pagedDirection(location: right, size: size, mode: .standard) == .next)
    #expect(NovelTapTurnHitTest.pagedDirection(location: left, size: size, mode: .leftHanded) == .next)
    #expect(NovelTapTurnHitTest.pagedDirection(location: right, size: size, mode: .leftHanded) == .previous)
    #expect(NovelTapTurnHitTest.pagedDirection(location: left, size: size, mode: .bothSidesNext) == .next)
    #expect(NovelTapTurnHitTest.pagedDirection(location: right, size: size, mode: .bothSidesNext) == .next)
    #expect(NovelTapTurnHitTest.pagedDirection(location: middle, size: size, mode: .bothSidesNext) == nil)
    #expect(NovelTapTurnMode(rawValue: "both-sides-next") == .bothSidesNext)
    #expect(NovelTapTurnMode.allCases.count == 3)
    #expect(NovelTapTurnHitTest.pagedDirection(location: middle, size: size, mode: .standard) == nil)
    #expect(NovelTapTurnHitTest.pagedDirection(location: CGPoint(x: 40, y: 400), size: size, mode: .standard) == .previous)
    #expect(NovelTapTurnHitTest.pagedDirection(location: CGPoint(x: 360, y: 400), size: size, mode: .standard) == .next)
    #expect(NovelTapTurnHitTest.pagedDirection(location: right, size: .zero, mode: .standard) == nil)

    #expect(NovelTapTurnHitTest.scrollDirection(location: CGPoint(x: 40, y: 100), size: size) == .previous)
    #expect(NovelTapTurnHitTest.scrollDirection(location: CGPoint(x: 360, y: 700), size: size) == .next)
    #expect(NovelTapTurnHitTest.scrollDirection(location: CGPoint(x: 200, y: 100), size: size) == .previous)
    #expect(NovelTapTurnHitTest.scrollDirection(location: CGPoint(x: 200, y: 700), size: size) == .next)
    #expect(NovelTapTurnHitTest.scrollDirection(location: middle, size: size) == nil)
    #expect(NovelTapTurnHitTest.scrollDirection(location: middle, size: .zero) == nil)
}

/// The curl reader keeps a double-sided leaf. With the edge spine UIKit takes the front alone when the page is
/// set without a turn, and the front with the blank back of the leaf turning away for an animated turn; two
/// without a turn (builds 95 and 97, opening a book) and one with a turn (build 96) both raised
/// NSInvalidArgumentException (#7892, #8149). Measured on the iOS 27.2 simulator with a bare UIPageViewController.
@Test func novelCurlPageSetMatchesTheReaderLeaf() {
    #expect(NovelCurlPageSet.reader == .leafWithBack)
    #expect(NovelCurlPageSet.reader.isDoubleSided)
    #expect(NovelCurlPageSet.reader.viewControllerCount(animated: false) == 1)
    #expect(NovelCurlPageSet.reader.viewControllerCount(animated: true) == 2)
    #expect(NovelCurlPageSet.single.isDoubleSided == false)
    #expect(NovelCurlPageSet.single.viewControllerCount(animated: false) == 1)
    #expect(NovelCurlPageSet.single.viewControllerCount(animated: true) == 1)
}

/// #1007: chapters shown in the script the reader picks, phrases converted as phrases.
@Test func novelScriptConvertsBetweenSimplifiedAndTraditional() {
    #expect(NovelScript.traditional.convert("头发很长，后来我们干杯了") == "頭髮很長，後來我們乾杯了")
    #expect(NovelScript.simplified.convert("頭髮很長，後來我們乾杯了") == "头发很长，后来我们干杯了")
    #expect(NovelScript.original.convert("头发") == "头发")

    let content = NovelContent(title: "第一章 归来", paragraphs: ["他说：“这里发生了什么？”", "", "联系我们"])
    let converted = NovelScript.traditional.convert(content)
    #expect(converted.title == "第一章 歸來")
    #expect(converted.paragraphs == ["他說：“這裡發生了什麼？”", "", "聯繫我們"])
    #expect(NovelScript.original.convert(content) == content)

    // Titles in one pass, the same as one by one; a title holding the separator still comes back in its place.
    let titles = ["第一章 归来", "第二章 后会有期", "", "第三章 \u{1E}发"]
    #expect(NovelScript.traditional.convert(titles) == titles.map(NovelScript.traditional.convert))
}

/// #1265: a picked photo is kept as one upright JPEG no larger than the reader draws.
@Test func novelBackgroundImageIsDownscaledToAJPEG() throws {
    let context = try #require(CGContext(data: nil, width: 4000, height: 3000, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000))
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(destination))

    let jpeg = try #require(NovelBackgroundImage.prepare(png as Data))
    let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    let image = try #require(NovelBackgroundImage.decode(jpeg))
    #expect(image.width == 2048 && image.height == 1536)
    #expect(NovelBackgroundImage.prepare(Data("not an image".utf8)) == nil)
}


/// Black on black and its kin read in the opposite ink; a readable pair is left as chosen (#5016).
@Test func novelContrastKeepsTextReadable() {
    #expect(NovelContrast.readableText(page: 0x1C1C1E, text: 0x1A1A1A) == 0xF2F2F2)
    #expect(NovelContrast.readableText(page: 0xFFFFFF, text: 0xF2F2F2) == 0x1A1A1A)
    #expect(NovelContrast.readableText(page: 0xD6D6D6, text: 0x767676) == 0x767676)
    #expect(NovelContrast.readableText(page: 0xF1E8D0, text: 0x6B4A2A) == 0x6B4A2A)
    #expect(NovelContrast.readableText(page: 0x1C1C1E, text: 0xF2F2F2) == 0xF2F2F2)
    #expect(NovelContrast.ratio(0x000000, 0xFFFFFF) > 20)
}

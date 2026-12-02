import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import TVCore

struct MangaPageLayoutTests {
    // MARK: Screens

    @Test func aSpreadSplitsInReadingOrderOnAPortraitScreen() {
        let aspect: (Int) -> Double? = { $0 == 2 ? 1.45 : 0.7 }
        #expect(MangaSpreads.screens(count: 4, twoUp: false, split: true, rightToLeft: true, aspect: aspect)
                == [[MangaPiece(0)], [MangaPiece(1)], [MangaPiece(2, .right)], [MangaPiece(2, .left)], [MangaPiece(3)]])
        #expect(MangaSpreads.screens(count: 4, twoUp: false, split: true, rightToLeft: false, aspect: aspect)
                == [[MangaPiece(0)], [MangaPiece(1)], [MangaPiece(2, .left)], [MangaPiece(2, .right)], [MangaPiece(3)]])
        // Switched off, or not known yet, a spread shows whole.
        #expect(MangaSpreads.screens(count: 4, twoUp: false, split: false, rightToLeft: true, aspect: aspect) == (0..<4).map { [MangaPiece($0)] })
        #expect(MangaSpreads.screens(count: 3, twoUp: false, split: true, rightToLeft: true) { _ in nil } == (0..<3).map { [MangaPiece($0)] })
        #expect(MangaSpreads.screens(count: 0, twoUp: false, split: true, rightToLeft: true) { _ in nil }.isEmpty)
    }

    @Test func aLandscapeScreenPairsPagesAndKeepsASpreadWhole() {
        let aspect: (Int) -> Double? = { $0 == 3 ? 1.45 : 0.7 }
        #expect(MangaSpreads.screens(count: 6, twoUp: true, split: true, rightToLeft: true, aspect: aspect)
                == [[MangaPiece(0)], [MangaPiece(1), MangaPiece(2)], [MangaPiece(3)], [MangaPiece(4), MangaPiece(5)]])
    }

    @Test func onlyAClearlyWidePageIsASpread() {
        #expect(MangaSpreads.isSpread(aspect: 1.42))
        #expect(!MangaSpreads.isSpread(aspect: 1.05))
        #expect(!MangaSpreads.isSpread(aspect: 0.7))
        #expect(!MangaSpreads.isSpread(aspect: nil))
    }

    @Test func theSamePageStaysOnScreenWhenTheLayoutChanges() {
        // Page 3 is a spread: portrait [0] [1] [2] [3R] [3L] [4] [5], landscape [0] [1 2] [3] [4 5].
        let portrait = MangaSpreads.screens(count: 6, twoUp: false, split: true, rightToLeft: true) { $0 == 3 ? 1.45 : 0.7 }
        let landscape = MangaSpreads.screens(count: 6, twoUp: true, split: true, rightToLeft: true) { $0 == 3 ? 1.45 : 0.7 }
        #expect(MangaSpreads.screen(showing: MangaPiece(3, .left), in: portrait) == 4)
        // Turned to landscape on the spread's second half: the whole spread.
        #expect(MangaSpreads.screen(showing: MangaPiece(3, .left), in: landscape) == 2)
        // Back to portrait on the whole spread: its first half, or its second coming back from the next page.
        #expect(MangaSpreads.screen(showing: MangaPiece(3), in: portrait) == 3)
        #expect(MangaSpreads.screen(showing: MangaPiece(3), in: portrait, last: true) == 4)
        #expect(MangaSpreads.screen(showing: MangaPiece(2), in: landscape) == 1)
        #expect(MangaSpreads.screen(showing: MangaPiece(9), in: portrait) == nil)
    }

    // MARK: Margins

    /// A page `width` × `height` of paper with a picture (varied greys, as art has) at `art`.
    private func page(_ width: Int, _ height: Int, art: [(Range<Int>, Range<Int>)], paper: (Int, Int) -> UInt8 = { _, _ in 255 }) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = paper(x, y) } }
        for (xs, ys) in art { for y in ys { for x in xs { pixels[y * width + x] = UInt8((x * 7 + y * 13) % 180) } } }
        return pixels
    }

    private func content(_ pixels: [UInt8], _ width: Int, _ height: Int, in region: CGRect? = nil) -> CGRect {
        MangaMargins.content(MangaMargins.Gray(pixels: pixels, width: width, height: height), in: region ?? CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test func whiteMarginsAreCroppedLeavingALittle() {
        let pixels = page(400, 560, art: [(40..<360, 60..<500)])
        // 1.2 % kept: 5 px across, 7 px down.
        #expect(content(pixels, 400, 560) == CGRect(x: 35, y: 53, width: 330, height: 454))
    }

    @Test func dustAndJPEGNoiseInTheMarginDoNotStopTheCrop() {
        var seed: UInt32 = 7
        var pixels = page(400, 560, art: [(40..<360, 60..<500)]) { _, _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return UInt8(210 + Int(seed >> 24) % 46)
        }
        for (x, y) in [(3, 3), (380, 520), (381, 520), (380, 521), (381, 521), (200, 20), (12, 300)] { pixels[y * 400 + x] = 20 }
        #expect(content(pixels, 400, 560) == CGRect(x: 35, y: 53, width: 330, height: 454))
    }

    @Test func aStrokeReachingTheEdgeKeepsThatSide() {
        var pixels = page(400, 560, art: [(40..<360, 60..<500)])
        // A hair-thin line from the picture up to the top edge.
        for y in 0..<60 { pixels[y * 400 + 200] = 0 }
        #expect(content(pixels, 400, 560) == CGRect(x: 35, y: 0, width: 330, height: 507))
    }

    @Test func aScannerEdgeIsCroppedWithTheWhiteBehindIt() {
        var pixels = page(400, 560, art: [(40..<360, 60..<500)])
        for y in 0..<560 { for x in 0..<6 { pixels[y * 400 + x] = 8 } }
        #expect(content(pixels, 400, 560) == CGRect(x: 35, y: 53, width: 330, height: 454))
    }

    @Test func blackArtToTheEdgeIsNotAMargin() {
        var pixels = page(400, 560, art: [(40..<360, 60..<500)])
        for y in 0..<150 { for x in 0..<400 { pixels[y * 400 + x] = 0 } }
        #expect(content(pixels, 400, 560) == CGRect(x: 0, y: 0, width: 400, height: 507))
    }

    @Test func fullBleedAndNearlyBlankPagesStayWhole() {
        let whole = CGRect(x: 0, y: 0, width: 400, height: 560)
        #expect(content(page(400, 560, art: [(0..<400, 0..<560)]), 400, 560) == whole)
        #expect(content(page(400, 560, art: [(190..<210, 270..<290)]), 400, 560) == whole)
        #expect(content(page(400, 560, art: []), 400, 560) == whole)
    }

    @Test func eachHalfOfASpreadIsCroppedOnItsOwn() {
        let pixels = page(800, 560, art: [(40..<360, 60..<500), (440..<760, 60..<500)])
        #expect(content(pixels, 800, 560, in: CGRect(x: 0, y: 0, width: 400, height: 560)) == CGRect(x: 35, y: 53, width: 330, height: 454))
        #expect(content(pixels, 800, 560, in: CGRect(x: 400, y: 0, width: 400, height: 560)) == CGRect(x: 435, y: 53, width: 330, height: 454))
    }

    // MARK: Render

    private func png(_ pixels: [UInt8], _ width: Int, _ height: Int) throws -> Data {
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                         decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func aPageIsDecodedTrimmedThenSplit() throws {
        let data = try png(page(800, 560, art: [(40..<360, 60..<500), (440..<760, 60..<500)]), 800, 560)
        #expect(MangaPageRender.aspect(data) == 800.0 / 560.0)
        let right = try #require(MangaPageRender.page(data, width: 400, part: .right, trim: true, key: "test\nspread"))
        #expect(right.pageAspect == 800.0 / 560.0)
        #expect(right.image.width == 330 && right.image.height == 454)
        // Untrimmed, a half is half the page.
        let left = try #require(MangaPageRender.page(data, width: 400, part: .left))
        #expect(left.image.width == 400 && left.image.height == 560)
        let whole = try #require(MangaPageRender.page(data, width: 400))
        #expect(whole.image.width == 400 && whole.image.height == 280)
    }

    @Test func aWebtoonStripKeepsItsPaper() throws {
        let data = try png(page(300, 1000, art: [(30..<270, 100..<300)]), 300, 1000)
        let strip = try #require(MangaPageRender.page(data, width: 300, trim: true))
        #expect(strip.image.width == 300 && strip.image.height == 1000)
    }
}

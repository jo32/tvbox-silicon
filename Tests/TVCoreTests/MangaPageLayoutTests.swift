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

    @Test func fullBleedAndNearlyBlankPagesStayWhole() {
        let whole = CGRect(x: 0, y: 0, width: 400, height: 560)
        #expect(content(page(400, 560, art: [(0..<400, 0..<560)]), 400, 560) == whole)
        #expect(content(page(400, 560, art: [(190..<210, 270..<290)]), 400, 560) == whole)
        #expect(content(page(400, 560, art: []), 400, 560) == whole)
    }

    // MARK: Render

    @Test func aTallStripDecodesSmallForTheSliderAndAtReadingWidthForTheReader() throws {
        let context = try #require(CGContext(data: nil, width: 128, height: 4096, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let strip = try #require(context.makeImage())
        let data = try #require(MangaImages.encode(strip))
        let preview = try #require(MangaImages.bitmap(data, width: 128, maxPixels: 320))
        #expect(preview.height <= 320 && preview.height > preview.width)
        let page = try #require(MangaImages.bitmap(data, width: 128))
        #expect(page.height == strip.height)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// A square picture of `ground` with `middle` drawn in it.
private func cover(_ ground: CGColor, _ middle: CGRect?, side: Int = 200) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(ground)
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    if let middle {
        context.setFillColor(red)
        context.fill(middle)
    }
    return try #require(context.makeImage())
}
private let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1), red = CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1)
private let pale = CGColor(red: 248 / 255.0, green: 230 / 255.0, blue: 240 / 255.0, alpha: 1)

/// The colour at `(x, y)` in a trimmed cover, origin at the top left.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> (UInt8, UInt8, UInt8) {
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let offset = (y * image.width + x) * 4
    return (data[offset], data[offset + 1], data[offset + 2])
}

/// A square with white bars, a pale fringe where a scaled bar meets the cover, and a red middle.
private func coverWithPaleFringe(side: Int = 200, bar: Int = 30, fringe: Int = 1) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(white)
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    context.setFillColor(pale)
    context.fill(CGRect(x: bar, y: 0, width: fringe, height: side))
    context.fill(CGRect(x: side - bar - fringe, y: 0, width: fringe, height: side))
    context.setFillColor(red)
    context.fill(CGRect(x: bar + fringe, y: 0, width: side - 2 * (bar + fringe), height: side))
    return try #require(context.makeImage())
}

@Test func whiteBarsOnBothSidesOfACoverAreCut() throws {
    // #9293: a portrait cover padded into a square.
    let trimmed = try #require(CoverBorders.trimmed(try cover(white, CGRect(x: 30, y: 0, width: 140, height: 200))))
    #expect(trimmed.width == 140 && trimmed.height == 200)
    let left = try pixel(trimmed, 0, 100), right = try pixel(trimmed, trimmed.width - 1, 100)
    #expect(left.0 > 150 && left.1 < 80 && right.0 > 150 && right.1 < 80)
    // A cover's own white ground, all white, white down one side only, and no white at all stay whole.
    #expect(CoverBorders.trimmed(try cover(white, CGRect(x: 50, y: 50, width: 100, height: 100))) == nil)
    #expect(CoverBorders.trimmed(try cover(white, CGRect(x: 50, y: 0, width: 100, height: 100))) == nil)
    #expect(CoverBorders.trimmed(try cover(white, nil)) == nil)
    #expect(CoverBorders.trimmed(try cover(white, CGRect(x: 40, y: 0, width: 160, height: 200))) == nil)
    #expect(CoverBorders.trimmed(try cover(red, nil)) == nil)
    // A thin strip in the middle of white is a drawing, not a padded cover.
    #expect(CoverBorders.trimmed(try cover(white, CGRect(x: 90, y: 0, width: 20, height: 200))) == nil)
}

@Test func paleFringeBesideWhiteBarsIsCutToo() throws {
    // #9996: scaling a padded cover leaves a pale column that is no longer pure white.
    let trimmed = try #require(CoverBorders.trimmed(try coverWithPaleFringe()))
    #expect(trimmed.width == 138 && trimmed.height == 200)
    let left = try pixel(trimmed, 0, 100), right = try pixel(trimmed, trimmed.width - 1, 100)
    #expect(left.0 > 150 && left.1 < 80 && left.2 < 80)
    #expect(right.0 > 150 && right.1 < 80 && right.2 < 80)
}

@Test func aLongFloatingLyricReachesItsEndBeforeTheNextLine() {
    // #9434.
    let slow = LyricLineScroll(overflow: 90, seconds: 10, pace: 90)
    #expect(slow.hold == 1.2 && slow.speed == 90 && slow.shift(at: 1) == 0 && slow.shift(at: 60) == 90)
    let quick = LyricLineScroll(overflow: 600, seconds: 3, pace: 90)
    #expect(quick.duration < 3 && quick.shift(at: quick.duration) == 600)
    #expect(LyricLineScroll(overflow: 180, seconds: nil, pace: 90).duration == 3.2)
    #expect(LyricLineScroll(overflow: 0, seconds: 0, pace: 90).shift(at: 9) == 0)
}

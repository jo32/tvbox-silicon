import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import TVCore

@Test func badgeImageRendersSVGWithTransparentMargins() throws {
    let data = Data("""
    <?xml version="1.0"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100">
      <rect x="50" y="25" width="100" height="50" fill="#ff0000"/>
    </svg>
    """.utf8)
    let image = try #require(BadgeImage.decode(data, maxPixels: 384))
    #expect(image.width == 384)
    #expect(image.height == 192)
    let ink = BadgePack.ink(image)
    #expect(ink.width == 192)
    #expect(ink.height == 96)
}

@Test func badgeImageKeepsBitmapSupport() throws {
    let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
    let original = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, original, nil)
    #expect(CGImageDestinationFinalize(destination))
    let image = try #require(BadgeImage.decode(data as Data, maxPixels: 20))
    #expect(image.width == 20)
    #expect(image.height == 10)
}

@Test func badgeImageKeepsSVGTopAtTheTop() throws {
    let data = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" width="10" height="20">
      <rect width="10" height="10" fill="red"/>
    </svg>
    """.utf8)
    let image = try #require(BadgeImage.decode(data, maxPixels: 20))
    let bytes = try #require(image.dataProvider?.data)
    let pixels = try #require(CFDataGetBytePtr(bytes))
    #expect(pixels[5 * image.bytesPerRow + 5 * 4 + 3] == 255)
    #expect(pixels[15 * image.bytesPerRow + 5 * 4 + 3] == 0)
}

@Test func badgeImageRejectsInvalidDataAndDimensions() {
    #expect(BadgeImage.decode(Data("not an image".utf8), maxPixels: 384) == nil)
    #expect(BadgeImage.decode(Data(), maxPixels: 384) == nil)
    #expect(BadgeImage.decode(Data(), maxPixels: 0) == nil)
}

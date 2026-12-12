import Foundation
import CoreGraphics
import ImageIO
import SwiftDraw

/// Remote badge packs can contain bitmaps or SVGs. Rasterize once, before trimming and caching the badge.
public enum BadgeImage {
    public static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard maxPixels > 0 else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: maxPixels,
               kCGImageSourceShouldCacheImmediately: true,
           ] as CFDictionary) {
            return image
        }
        guard let svg = SVG(data: data), svg.size.width.isFinite, svg.size.height.isFinite,
              svg.size.width > 0, svg.size.height > 0 else { return nil }
        let scale = CGFloat(maxPixels) / max(svg.size.width, svg.size.height)
        let width = max(1, min(maxPixels, Int((svg.size.width * scale).rounded())))
        let height = max(1, min(maxPixels, Int((svg.size.height * scale).rounded())))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(svg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

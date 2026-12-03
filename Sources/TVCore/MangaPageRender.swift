import CoreGraphics
import Foundation
import ImageIO

/// Turns a page's bytes into the bitmap the reader shows: decoded for the width it shows at, its blank margins trimmed,
/// then the half of a double-page spread that is on screen. Anything later that works on what is shown (upscaling, say)
/// takes `page(...)`'s image.
public enum MangaPageRender {
    public struct Page: Sendable {
        /// What to show.
        public let image: CGImage
        /// The whole page's width over its height, before trimming or splitting: what spreads go by.
        public let pageAspect: Double
    }

    /// `part` of the page, cropped to its picture with `trim`, at `width` pixels wide (never scaled up). `key` names the
    /// page (its source and address) so its margins are found once; empty, they are found every time.
    public static func page(_ data: Data, width: CGFloat, part: MangaPiece.Part = .whole, trim: Bool = false, key: String = "") -> Page? {
        let region = trim ? content(data, part: part, key: key) : part.region
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        // Decoded as much wider as the shown part is narrower, so it is still sharp at `width`.
        guard let image = MangaImages.bitmap(data, width: min(width / max(region.width, 0.1), 8000)) else { return nil }
        let pageAspect = Double(image.width) / Double(max(image.height, 1))
        guard region != unit else { return Page(image: image, pageAspect: pageAspect) }
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let x = (region.minX * full.width).rounded(), y = (region.minY * full.height).rounded()
        let rect = CGRect(x: x, y: y, width: (region.maxX * full.width).rounded() - x, height: (region.maxY * full.height).rounded() - y).intersection(full)
        guard !rect.isEmpty, let cropped = image.cropping(to: rect).flatMap(copy) else { return Page(image: image, pageAspect: pageAspect) }
        return Page(image: cropped, pageAspect: pageAspect)
    }

    /// The page's width over its height from its header, without decoding it.
    public static func aspect(_ data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0 else { return nil }
        // Orientations 5 to 8 turn the picture a quarter.
        return ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5 ? height / width : width / height
    }

    /// The picture's part of `part`, in fractions of the page, found on a small copy and kept by page.
    static func content(_ data: Data, part: MangaPiece.Part, key: String) -> CGRect {
        let name = key + "#" + part.rawValue
        if !key.isEmpty, let known = crops.value(name) { return known }
        var found = part.region
        // A half has half the width to look at; a larger copy keeps it as fine as a whole page's.
        if let small = MangaImages.bitmap(data, width: part == .whole ? 480 : 800), let gray = MangaMargins.Gray(small),
           // Webtoon strips space their pictures with blank paper on purpose: they stay as they are.
           Double(gray.width) / Double(gray.height) >= 0.45 {
            let size = CGSize(width: gray.width, height: gray.height)
            let region = CGRect(x: part.region.minX * size.width, y: 0, width: part.region.width * size.width, height: size.height).integral
            let box = MangaMargins.content(gray, in: region)
            found = CGRect(x: box.minX / size.width, y: box.minY / size.height, width: box.width / size.width, height: box.height / size.height)
        }
        if !key.isEmpty { crops.set(name, found) }
        return found
    }

    /// A cropped image shares its whole page's memory; a copy lets the rest go.
    private static func copy(_ image: CGImage) -> CGImage? {
        // Black-and-white pages stay one byte a pixel.
        let gray = image.colorSpace?.model == .monochrome && image.alphaInfo == .none
        let space = gray ? CGColorSpaceCreateDeviceGray() : image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: info) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    /// Crops found, by page and part: a few numbers each, so many pages' worth.
    private static let crops = Crops()
    private final class Crops: @unchecked Sendable {
        private let lock = NSLock()
        private var rects: [String: CGRect] = [:]
        func value(_ key: String) -> CGRect? { lock.withLock { rects[key] } }
        func set(_ key: String, _ rect: CGRect) {
            lock.withLock {
                if rects.count >= 4000 { rects.removeAll() }
                rects[key] = rect
            }
        }
    }
}

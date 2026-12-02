import CoreGraphics
import Foundation

/// Finds the blank margins around a page's picture: rows and columns of white paper (or a scanner's black edge) from
/// each side in, so the reader can crop them and the art fills the screen. Run on a small copy of the page. It never
/// crops into the picture: a line with any lasting ink in it ends the margin, and a little of the margin stays.
public enum MangaMargins {
    /// A greyscale bitmap, one byte per pixel, rows from the top.
    public struct Gray: Sendable {
        public let pixels: [UInt8]
        public let width: Int
        public let height: Int

        public init(pixels: [UInt8], width: Int, height: Int) {
            precondition(pixels.count == width * height)
            self.pixels = pixels; self.width = width; self.height = height
        }

        /// The image drawn on white, so a transparent background counts as paper.
        public init?(_ image: CGImage) {
            let width = image.width, height = image.height
            guard width > 0, height > 0 else { return nil }
            var pixels = [UInt8](repeating: 255, count: width * height)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.init(pixels: pixels, width: width, height: height)
        }

        subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }
    }

    /// Paper: this light or lighter, which takes in JPEG noise and greyish or yellowed scans.
    static let paper: UInt8 = 200
    /// A scanner's black edge: this dark or darker.
    static let dark: UInt8 = 60
    /// No side loses more than this share of the page, even when blank.
    static let deepest = 0.4
    /// Black that runs deeper than this share is part of the picture (a night sky to the page edge), not a scanner edge.
    static let deepestBlack = 0.08
    /// The margin left around the picture, as a share of the page.
    static let keep = 0.012
    /// What is left must be at least this share of the page each way; less is a nearly blank page, shown whole.
    static let smallest = 0.4

    /// The part of `region` (pixels of `gray`) that holds the picture, with a little margin left around it; `region`
    /// itself when there is nothing to crop or the result looks wrong.
    public static func content(_ gray: Gray, in region: CGRect) -> CGRect {
        let x0 = max(0, Int(region.minX.rounded())), y0 = max(0, Int(region.minY.rounded()))
        let x1 = min(gray.width, Int(region.maxX.rounded())), y1 = min(gray.height, Int(region.maxY.rounded()))
        let width = x1 - x0, height = y1 - y0
        guard width >= 16, height >= 16 else { return region }
        let whole = CGRect(x: x0, y: y0, width: width, height: height)
        // Each side's lines from the edge in, `pixel(depth, along)`, across what the other sides leave: a scanner's dark
        // edge down one side would otherwise mark every line across the top and bottom as ink. Margins only grow as the
        // lines get shorter, so a few rounds settle.
        var top = 0, bottom = 0, left = 0, right = 0
        for _ in 0..<3 {
            let xa = x0 + left, xb = x1 - right
            let newTop = margin(lines: height, length: xb - xa) { gray[xa + $1, y0 + $0] }
            let newBottom = margin(lines: height, length: xb - xa) { gray[xa + $1, y1 - 1 - $0] }
            let ya = y0 + newTop, yb = y1 - newBottom
            let newLeft = margin(lines: width, length: yb - ya) { gray[x0 + $0, ya + $1] }
            let newRight = margin(lines: width, length: yb - ya) { gray[x1 - 1 - $0, ya + $1] }
            guard (newTop, newBottom, newLeft, newRight) != (top, bottom, left, right) else { break }
            (top, bottom, left, right) = (newTop, newBottom, newLeft, newRight)
        }
        func cut(_ margin: Int, _ size: Int) -> Int { max(0, margin - max(1, Int((Double(size) * keep).rounded()))) }
        let l = cut(left, width), r = cut(right, width), t = cut(top, height), b = cut(bottom, height)
        let keptWidth = width - l - r, keptHeight = height - t - b
        guard Double(keptWidth) >= Double(width) * smallest, Double(keptHeight) >= Double(height) * smallest else { return whole }
        return CGRect(x: x0 + l, y: y0 + t, width: keptWidth, height: keptHeight)
    }

    /// How many lines from one side are blank, white or black. Too much black and the side keeps all of it.
    static func margin(lines: Int, length: Int, pixel: (Int, Int) -> UInt8) -> Int {
        let limit = Int(Double(lines) * deepest)
        // A few stray pixels in a line are dust or JPEG noise, not the picture.
        let allowance = max(1, length / 200)
        var depth = 0, black = 0
        while depth < limit {
            if blank(depth, lines: lines, length: length, allowance: allowance, ink: { $0 < paper }, pixel: pixel) {
            } else if blank(depth, lines: lines, length: length, allowance: allowance, ink: { $0 > dark }, pixel: pixel) {
                black += 1
            } else { break }
            depth += 1
        }
        return Double(black) > Double(lines) * deepestBlack ? 0 : depth
    }

    /// Whether line `depth` is blank: no more than `allowance` ink pixels, and none that carries on inward over the next
    /// lines, as a stroke of the picture reaching toward the edge does and a speck of dust doesn't.
    static func blank(_ depth: Int, lines: Int, length: Int, allowance: Int, ink: (UInt8) -> Bool, pixel: (Int, Int) -> UInt8) -> Bool {
        var count = 0
        for along in 0..<length where ink(pixel(depth, along)) {
            count += 1
            if count > allowance || lasts(depth, along, lines: lines, length: length, ink: ink, pixel: pixel) { return false }
        }
        return true
    }

    private static func lasts(_ depth: Int, _ along: Int, lines: Int, length: Int, ink: (UInt8) -> Bool, pixel: (Int, Int) -> UInt8) -> Bool {
        var at = along
        for next in depth + 1...depth + 3 {
            guard next < lines, let hit = (max(0, at - 1)...min(length - 1, at + 1)).first(where: { ink(pixel(next, $0)) }) else { return false }
            at = hit
        }
        return true
    }
}

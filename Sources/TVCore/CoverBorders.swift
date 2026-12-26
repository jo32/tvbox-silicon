import CoreGraphics

/// White bars baked into a cover (#9293): some music sources pad a portrait cover into a square with white, and a square
/// frame then shows the bars beside the cover.
public enum CoverBorders {
    /// The picture without its white bars, or nil when it has none to cut. Only bars down both sides count, each at least
    /// a fiftieth of the width and leaving two fifths of it. A cover whose own ground is white (a drawing in the middle of
    /// a white square) is white along its top or bottom between the bars too, and stays whole.
    public static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width >= 50, height >= 50,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        func isWhite(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return pixels[offset] >= 242 && pixels[offset + 1] >= 242 && pixels[offset + 2] >= 242
        }
        // A scaled or JPEG-compressed bar blends into the cover: the fringe is still pale, but no longer ≥ 242 (#9996).
        func isPale(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return pixels[offset] >= 200 && pixels[offset + 1] >= 200 && pixels[offset + 2] >= 200
        }
        func allWhite(_ count: Int, _ white: (Int) -> Bool) -> Bool {
            var plain = 0, seen = 0
            for index in stride(from: 0, to: count, by: max(1, count / 200)) {
                seen += 1
                if white(index) { plain += 1 }
            }
            return plain * 50 >= seen * 49
        }
        func whiteColumn(_ x: Int) -> Bool { allWhite(height) { isWhite(x, $0) } }
        func paleColumn(_ x: Int) -> Bool { allWhite(height) { isPale(x, $0) } }
        let most = width * 3 / 10
        var left = 0, right = 0
        while left < most, whiteColumn(left) { left += 1 }
        while right < most, whiteColumn(width - 1 - right) { right += 1 }
        var middle = width - left - right
        // White as far in as it was looked for: a drawing on white, not bars.
        guard left < most, right < most, left >= width / 50, right >= width / 50, middle >= width * 2 / 5, !whiteColumn(width / 2) else { return nil }
        // A row in from the edges, where a scaled picture blends into what is around it.
        func whiteRow(_ y: Int) -> Bool { allWhite(middle) { isWhite(left + $0, y) } }
        guard !whiteRow(1), !whiteRow(height - 2) else { return nil }
        // Take the pale fringe with the bars, or it stays as a light strip down each side of the square.
        let fringe = max(2, width / 50)
        var extraLeft = 0, extraRight = 0
        while extraLeft < fringe, left + extraLeft < most, paleColumn(left + extraLeft) { extraLeft += 1 }
        while extraRight < fringe, right + extraRight < most, paleColumn(width - 1 - right - extraRight) { extraRight += 1 }
        left += extraLeft
        right += extraRight
        middle = width - left - right
        guard middle >= width * 2 / 5,
              let cropped = image.cropping(to: CGRect(x: left, y: 0, width: middle, height: height)) else { return nil }
        // Copy the crop into its own bitmap. A cropped CGImage still shares the original pixels, and drawing it scaled
        // can sample the white bars that were cut away, which leaks as a light edge.
        guard let copy = CGContext(data: nil, width: middle, height: height, bitsPerComponent: 8, bytesPerRow: middle * 4,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return cropped }
        copy.interpolationQuality = .none
        copy.draw(cropped, in: CGRect(x: 0, y: 0, width: middle, height: height))
        return copy.makeImage() ?? cropped
    }
}

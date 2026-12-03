import CoreGraphics

/// Whether a logo needs a dark plate behind it. Channel logos are often white lettering on a transparent background,
/// which vanished on the light plate live channels used (#3643); dark and coloured logos read best on a light one.
public enum LogoTone {
    /// A logo that is mostly light where it isn't transparent: a fifth of it near white, or light on average, and no more
    /// of it near black than near white. An opaque logo brings its own background, so it keeps the light plate.
    public static func isLight(_ image: CGImage) -> Bool {
        // Large enough that thin white lettering beside a coloured mark still counts as white.
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            // Core Graphics on the CPU, as PosterPalette does: lists draw many logos, some while the app is in the background.
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        var coverage = 0.0, sum = 0.0, light = 0.0, dark = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0 else { continue }
            // Premultiplied: divide the alpha back out for the pixel's own luminance.
            let luminance = (0.299 * Double(pixels[index]) + 0.587 * Double(pixels[index + 1]) + 0.114 * Double(pixels[index + 2])) / 255 / alpha
            coverage += alpha; sum += luminance * alpha
            // Near black only: a saturated red or blue mark still reads on a dark plate.
            if luminance > 0.75 { light += alpha } else if luminance < 0.2 { dark += alpha }
        }
        let area = Double(side * side)
        guard coverage > area * 0.02, coverage < area * 0.9 else { return false }
        return (light >= coverage * 0.2 || sum >= coverage * 0.6) && light >= dark
    }
}

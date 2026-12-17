import CoreGraphics

/// A cover with transparent parts (a source's logo PNG) drawn over black, for a backdrop blurred with `opaque: true`.
/// That blur expects an opaque picture: over a transparent one, Apple TV drew the cover's outline as blocky holes and
/// cut the page in front of it to the same shape, black around it (Telegram, 2026-12-17).
public enum OpaqueArtwork {
    /// The image itself when it has no alpha (JPEG covers), else a copy drawn over black.
    public static func onBlack(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }
}

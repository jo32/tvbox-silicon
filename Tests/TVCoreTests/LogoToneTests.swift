import CoreGraphics
import Testing
@testable import TVCore

/// A 64×32 logo: a transparent background (or `background`) with a bar across its middle in `ink`.
private func logo(ink: (Double, Double, Double), background: (Double, Double, Double)? = nil) -> CGImage {
    let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if let background {
        context.setFillColor(red: background.0, green: background.1, blue: background.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    }
    context.setFillColor(red: ink.0, green: ink.1, blue: ink.2, alpha: 1)
    context.fill(CGRect(x: 8, y: 10, width: 48, height: 12))
    return context.makeImage()!
}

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

@Test func whiteLetteringOnTransparencyNeedsADarkPlate() {
    #expect(LogoTone.isLight(logo(ink: (1, 1, 1))))
    #expect(LogoTone.isLight(logo(ink: (0.95, 0.85, 0.3))))
}

@Test func thinWhiteLetteringBesideARedMarkNeedsADarkPlate() {
    // As 江苏卫视's logo: a red mark and a line of white text, mostly transparent.
    let context = CGContext(data: nil, width: 300, height: 180, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 0.85, green: 0.05, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 30, y: 60, width: 60, height: 60))
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(CGRect(x: 110, y: 80, width: 160, height: 18))
    #expect(LogoTone.isLight(context.makeImage()!))
}

@Test func darkAndColouredLogosKeepTheLightPlate() {
    #expect(!LogoTone.isLight(logo(ink: (0, 0, 0))))
    #expect(!LogoTone.isLight(logo(ink: (0.85, 0.05, 0.1))))
    #expect(!LogoTone.isLight(logo(ink: (0.05, 0.3, 0.8))))
}

@Test func anOpaqueLogoBringsItsOwnBackground() {
    #expect(!LogoTone.isLight(logo(ink: (1, 1, 1), background: (1, 1, 1))))
    #expect(!LogoTone.isLight(logo(ink: (0.9, 0.1, 0.1), background: (1, 1, 1))))
}

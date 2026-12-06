#if os(macOS) || os(iOS) || os(tvOS)
import CoreGraphics
import SwiftUI

/// Liquid glass for a surface over a picture the app draws itself (the Glass player skin, over the song's cover): clear glass that
/// takes its colour from the scene behind it, reads as a thick slab at the rim, adapts to what is behind it and keeps its text
/// readable in light and dark mode. The design's numbers live here as tokens, one set per state; a surface opts in with
/// `liquidGlass(_:)` and draws everything on it with `glassInk(_:)`.
///
/// SwiftUI has no backdrop filter for an arbitrary view, so the surface draws the scene again under itself, lined up with the
/// scene behind it, and filters that copy: blur, then the colour steps and the rim lens in one Metal pass (LiquidGlass.metal).
enum LiquidGlass {
    /// Settings › Music › Player Style: how strongly the glass is tinted, per theme, 0 to 1.5 (1 is the material as designed).
    static let lightTintKey = "liquidGlass.tintLight"
    static let darkTintKey = "liquidGlass.tintDark"
    static let tintRange: ClosedRange<Double> = 0...1.5
    /// The ink the last surface opened in, so the next one starts in it rather than flipping once the scene is read.
    static let lastInkKey = "liquidGlass.lastInk"
    static let blur: CGFloat = 2
    /// A rim this share of the surface's short side at most, 44 pt on a card, never under 4 pt; none under 32 pt.
    /// A click's water ripple lasts this long (LiquidGlass.metal), and the ring runs out this fast, in points a second.
    static let rippleLife: TimeInterval = 1.4
    static let rippleSpeed: CGFloat = 420

    static func rim(for size: CGSize) -> CGFloat {
        let short = min(size.width, size.height)
        return short < 32 ? 0 : max(4, min(44, short / 3.5))
    }
}

/// What is drawn on the glass: dark on light glass, light on dark glass.
enum LiquidGlassInk: String, Sendable {
    case dark, light

    /// Drawn opaque, then faded with opacity: a translucent colour darkens where a symbol's strokes and fills overlap.
    var primary: (color: Color, opacity: Double) {
        self == .dark ? (.black, 0.86) : (.white, 0.94)
    }
    var secondary: (color: Color, opacity: Double) {
        self == .dark ? (Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255), 0.70) : (Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255), 0.64)
    }
    var blend: BlendMode { self == .dark ? .multiply : .plusLighter }
    /// The ink's own brightness, against which the scene's is weighed.
    var luminance: Double { self == .dark ? 0 : 1 }
}

/// One state of the material.
struct LiquidGlassTokens: Equatable, Sendable {
    /// The tint's colour (0–1 components) and its alpha from thin (density 0) to dense (1).
    var tint: SIMD3<Double>
    var thin: Double
    var dense: Double
    var saturation: Double
    /// A multiply after the saturation: above 1 lifts the scene, below 1 dims it like a multiply with black.
    var brightness: Double
    /// The rim light and inner light, 1 at full strength.
    var light: Double
    /// The hairline outside the surface and the drop shadow's alpha.
    var outline: Double
    var shadow: Double
    var ink: LiquidGlassInk

    /// Light glass, dark text: the default.
    static let light = LiquidGlassTokens(tint: SIMD3(1, 1, 1), thin: 0.06, dense: 0.22, saturation: 1.8, brightness: 1.06,
                                         light: 1, outline: 0.06, shadow: 0.08, ink: .dark)
    /// Light mode over a dark scene, light text: a faint top line and a dark hairline instead of the full rim light.
    static let lightOverDark = LiquidGlassTokens(tint: SIMD3(16, 18, 22) / 255, thin: 0.10, dense: 0.30, saturation: 1.7, brightness: 0.85,
                                                 light: 0.35, outline: 0.22, shadow: 0.14, ink: .light)
    /// Dark mode: dimmer, with a third of the light and a darker hairline and shadow.
    static let dark = LiquidGlassTokens(tint: SIMD3(20, 20, 24) / 255, thin: 0.16, dense: 0.38, saturation: 1.6, brightness: 0.8,
                                        light: 0.33, outline: 0.4, shadow: 0.3, ink: .light)

    var tintColor: Color { Color(red: tint.x, green: tint.y, blue: tint.z) }
}

/// The scene under a surface, read at a 5 × 3 grid.
struct LiquidGlassReading: Equatable, Sendable {
    /// Trimmed mean (the two darkest and two brightest points dropped), 0–1.
    var luminance: Double
    /// The brightest point minus the darkest.
    var texture: Double
    var chroma: Double
    /// The third brightest and third darkest points, for the contrast check.
    var bright: Double
    var dim: Double

    static func luminance(_ rgb: SIMD3<Double>) -> Double { 0.299 * rgb.x + 0.587 * rgb.y + 0.114 * rgb.z }
}

/// How a surface draws over the scene it read.
struct LiquidGlassLook: Equatable, Sendable {
    var tokens: LiquidGlassTokens
    /// 0 thin to 1 dense.
    var density: Double
    /// The share of the filter's saturation kept, so a vivid scene doesn't stain the glass.
    var saturationKept: Double

    /// Before the scene is read, or when it can't be (live video, content the app can't see): the theme's ink and the dense tint.
    static func unread(dark: Bool, lastInk: LiquidGlassInk?) -> LiquidGlassLook {
        LiquidGlassLook(tokens: dark ? .dark : lastInk == .light ? .lightOverDark : .light, density: 1, saturationKept: 1)
    }

    /// Light text in light mode below 0.5 luminance, held within ±0.05 of the line so the ink never flickers on it; dark mode
    /// is always light text. Density weighs how close the scene is to the ink's brightness, its texture and its colour, and
    /// rises further until the secondary ink reaches 4.5:1 on the scene's worst point.
    static func read(_ reading: LiquidGlassReading?, dark: Bool, current: LiquidGlassInk?, tint scale: Double) -> LiquidGlassLook {
        guard let reading else { return unread(dark: dark, lastInk: current) }
        let ink: LiquidGlassInk
        if dark {
            ink = .light
        } else {
            switch current {
            case .light?: ink = reading.luminance > 0.55 ? .dark : .light
            case .dark?: ink = reading.luminance < 0.45 ? .light : .dark
            case nil: ink = reading.luminance < 0.5 ? .light : .dark
            }
        }
        let tokens: LiquidGlassTokens = dark ? .dark : ink == .light ? .lightOverDark : .light
        let closeness = 1 - abs(reading.luminance - ink.luminance)
        var density = min(1, max(0, 0.55 * closeness + 0.7 * reading.texture + 0.3 * reading.chroma))
        // The worst point: the brightest under dark ink, the darkest under light ink.
        let worst = ink == .dark ? reading.bright : reading.dim
        while density < 1, contrast(ink: ink, tokens: tokens, scene: worst, density: density, scale: scale) < 4.5 { density = min(1, density + 0.05) }
        return LiquidGlassLook(tokens: tokens, density: density, saturationKept: max(0.45, 1 - 0.75 * reading.chroma))
    }

    /// The secondary ink's contrast ratio over a scene point seen through the glass.
    static func contrast(ink: LiquidGlassInk, tokens: LiquidGlassTokens, scene: Double, density: Double, scale: Double) -> Double {
        let alpha = min(1, (tokens.thin + (tokens.dense - tokens.thin) * density) * scale)
        let lift = 1 + (tokens.brightness - 1) * min(1, scale)
        let behind = min(1, scene * lift) * (1 - alpha) + LiquidGlassReading.luminance(tokens.tint) * alpha
        let opacity = ink.secondary.opacity
        let inkLuminance = ink == .dark ? 60.0 / 255 : 235.0 / 255
        let front = inkLuminance * opacity + behind * (1 - opacity)
        let linear = { (value: Double) in pow(max(0, value), 2.2) }
        let (high, low) = (max(linear(front), linear(behind)), min(linear(front), linear(behind)))
        return (high + 0.05) / (low + 0.05)
    }

    func alpha(scale: Double, hovering: Bool) -> Double {
        min(1, (tokens.thin + (tokens.dense - tokens.thin) * density) * scale * (hovering ? 1.14 : 1))
    }
}

enum LiquidGlassSampler {
    /// `image` drawn aspect-filling `canvas`, read under `surface` (in the canvas's coordinates). Nil when the image can't be read.
    static func read(_ image: CGImage, canvas: CGSize, surface: CGRect) -> LiquidGlassReading? {
        guard canvas.width > 0, canvas.height > 0, image.width > 0, image.height > 0 else { return nil }
        // A 48-pixel copy on the CPU: each grid point is a patch of the scene, averaged.
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        let scale = max(canvas.width / CGFloat(image.width), canvas.height / CGFloat(image.height))
        let fitted = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let origin = CGPoint(x: (canvas.width - fitted.width) / 2, y: (canvas.height - fitted.height) / 2)
        var points: [(luminance: Double, chroma: Double)] = []
        for row in 0..<3 {
            for column in 0..<5 {
                let x = surface.minX + surface.width * (CGFloat(column) + 0.5) / 5
                let y = surface.minY + surface.height * (CGFloat(row) + 0.5) / 3
                let u = min(side - 1, max(0, Int((x - origin.x) / fitted.width * CGFloat(side))))
                let v = min(side - 1, max(0, Int((y - origin.y) / fitted.height * CGFloat(side))))
                let index = (v * side + u) * 4
                let rgb = SIMD3(Double(pixels[index]), Double(pixels[index + 1]), Double(pixels[index + 2])) / 255
                points.append((LiquidGlassReading.luminance(rgb), rgb.max() - rgb.min()))
            }
        }
        let sorted = points.sorted { $0.luminance < $1.luminance }
        let kept = sorted[2..<(sorted.count - 2)]
        let count = Double(kept.count)
        return LiquidGlassReading(luminance: kept.map(\.luminance).reduce(0, +) / count,
                                  texture: sorted[sorted.count - 1].luminance - sorted[0].luminance,
                                  chroma: kept.map(\.chroma).reduce(0, +) / count,
                                  bright: sorted[sorted.count - 3].luminance, dim: sorted[2].luminance)
    }
}

extension View {
    /// Liquid glass over `scene`, which is drawn at `canvas` size behind the surface; the surface sits at `frame` in it.
    /// `ripples`: the clicks still spreading, as the shader takes them (x, y in the surface, seconds since the click).
    func liquidGlass<Scene: View>(_ look: LiquidGlassLook, scene: Scene, canvas: CGSize, frame: CGRect, radius: CGFloat,
                                  tint scale: Double, hovering: Bool = false, ripples: [Float] = []) -> some View {
        modifier(LiquidGlassSurface(look: look, scene: scene, canvas: canvas, frame: frame, radius: radius, scale: scale, hovering: hovering,
                                    ripples: ripples))
    }

    /// Ink drawn on glass: opaque colour, faded as a whole, blended into the glass.
    func glassInk(_ ink: LiquidGlassInk, secondary: Bool = false) -> some View {
        let (color, opacity) = secondary ? ink.secondary : ink.primary
        return foregroundStyle(color).opacity(opacity).blendMode(ink.blend)
    }
}

private struct LiquidGlassSurface<Scene: View>: ViewModifier {
    let look: LiquidGlassLook
    let scene: Scene
    let canvas: CGSize
    let frame: CGRect
    let radius: CGFloat
    let scale: Double
    let hovering: Bool
    let ripples: [Float]
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let tokens = look.tokens
        let light = tokens.light
        content
            .background {
                if reducesTransparency || contrast == .increased {
                    // A solid surface in the same tint at full opacity.
                    shape.fill(tokens.tintColor)
                } else {
                    ZStack {
                        lens(shape: shape)
                        shape.fill(tokens.tintColor.opacity(look.alpha(scale: scale, hovering: hovering)))
                        // Inner light: a highlight from the top left, then soft glows just inside the rim, brighter at the top and
                        // left, a little shade at the bottom.
                        shape.fill(RadialGradient(stops: [.init(color: .white.opacity(0.30 * light), location: 0), .init(color: .white.opacity(0), location: 0.55)],
                                                  center: .topLeading, startRadius: 0, endRadius: max(frame.width, frame.height)))
                        shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.5 * light), location: 0),
                                                                  .init(color: .white.opacity(0.12 * light), location: 0.55),
                                                                  .init(color: .black.opacity(0.10 * light), location: 1)],
                                                          startPoint: .topLeading, endPoint: .bottom), lineWidth: 10)
                            .blur(radius: 7)
                            .clipShape(shape)
                    }
                    .compositingGroup()
                }
            }
            .overlay {
                // The edge: a bright inset line top left, a dimmer one bottom right, a white hairline inside and a dark one outside.
                ZStack {
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.95 * light), location: 0),
                                                              .init(color: .white.opacity(0), location: 0.45),
                                                              .init(color: .white.opacity(0), location: 0.6),
                                                              .init(color: .white.opacity(0.55 * light), location: 1)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5)
                        .blur(radius: 0.5)
                    shape.strokeBorder(.white.opacity(0.30 * max(light, 0.5)), lineWidth: 0.5)
                    shape.stroke(.black.opacity(tokens.outline), lineWidth: 1)
                }
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(tokens.shadow), radius: 12, y: 6)
            .animation(.smooth(duration: 0.45), value: look)
            .animation(.easeOut(duration: 0.18), value: hovering)
    }

    /// The scene again, lined up with the one behind, blurred, then graded and bent at the rim in one pass.
    private func lens(shape: RoundedRectangle) -> some View {
        let rim = LiquidGlass.rim(for: frame.size)
        let tokens = look.tokens
        let thin = min(1, scale)
        let saturation = 1 + (tokens.saturation * look.saturationKept - 1)
        let brightness = 1 + (tokens.brightness - 1) * thin
        return scene
            .frame(width: canvas.width, height: canvas.height)
            .offset(x: -frame.minX, y: -frame.minY)
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipped()
            .blur(radius: LiquidGlass.blur, opaque: true)
            .layerEffect(ShaderLibrary.liquidGlass(.float2(frame.size), .float(radius), .float(rim), .float(0.15),
                                                   .float(saturation), .float(brightness),
                                                   // Never an empty buffer: one ripple long over.
                                                   .floatArray(ripples.isEmpty ? [0, 0, 99] : ripples)),
                         maxSampleOffset: CGSize(width: rim * 1.3 + 52, height: rim * 1.3 + 52))
            .clipShape(shape)
    }
}
#endif

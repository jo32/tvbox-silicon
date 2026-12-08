import SwiftUI
import Accelerate
import CoreImage
import ImageIO
import TVCore

/// A bounded, off-main-thread paint pass. The bottom of a cover gradually loses detail and
/// merges into its own colour, so the full-screen background and the scrolling shelves join.
struct DiscoverPaint: @unchecked Sendable {
    let image: CGImage
    let red: Double
    let green: Double
    let blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
    var isDark: Bool { red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.58 }
}

actor DiscoverPainter {
    static let shared = DiscoverPainter()
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var cache: [String: DiscoverPaint] = [:]
    private var order: [String] = []
    private var pending: [String: Task<DiscoverPaint?, Never>] = [:]

    /// `headers` for a source's poster; `soft` blurs the whole cover, for a poster standing in for a backdrop (Watch Now's
    /// Up Next), whose sharp half would show its low resolution at the size of the screen. `shortFootWhenWide`: a
    /// landscape picture (a video site's thumbnail) blurs and fades only its lowest third, not its lower half: in the
    /// iPhone's portrait hero it is about half as tall as a poster, and the usual foot left most of it a blur.
    func paint(_ source: URL, headers: [String: String] = [:], soft: Bool = false, shortFootWhenWide: Bool = false) async -> DiscoverPaint? {
        let key = (soft ? "soft|" : "") + (shortFootWhenWide ? "wide|" : "") + source.absoluteString
        if let cached = cache[key] { return cached }
        if let task = pending[key] { return await task.value }
        // The rails use w500; the full-width cover needs enough pixels for the phone's display.
        let url = ["images.tmdb.org", "image.tmdb.org"].contains(source.host ?? "")
            ? URL(string: source.absoluteString.replacingOccurrences(of: "/w500/", with: "/w1280/").replacingOccurrences(of: "/w780/", with: "/w1280/")) ?? source : source
        let task = Task {
            #if DEBUG
            // QA: hold covers back to see the heroes' loading dots (-qaHeroCoverDelay <seconds>).
            let qaDelay = UserDefaults.standard.double(forKey: "qaHeroCoverDelay")
            if qaDelay > 0 { try? await Task.sleep(for: .seconds(qaDelay)) }
            #endif
            return await self.render(url, headers: headers, soft: soft, shortFootWhenWide: shortFootWhenWide)
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result {
            cache[key] = result
            order.append(key)
            if order.count > 12 { cache.removeValue(forKey: order.removeFirst()) }
        }
        return result
    }

    /// Where the foot starts, as fractions of the height from the bottom: sharp above `blurTop`, all blurred below
    /// `blurBottom`, fading into the colour from `fadeTop` down to `fadeBottom`.
    private struct Foot {
        var blurTop = 0.62, blurBottom = 0.38, fadeTop = 0.52, fadeBottom = 0.015
        static let short = Foot(blurTop: 0.36, blurBottom: 0.14, fadeTop: 0.3, fadeBottom: 0)
    }

    private func render(_ url: URL, headers: [String: String], soft: Bool, shortFootWhenWide: Bool) async -> DiscoverPaint? {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await MetadataProxy.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let rgb = palette(decoded)
        let foot = shortFootWhenWide && decoded.width > decoded.height ? Foot.short : Foot()
        #if os(iOS)
        // On Mac, Core Image can leave Metal's shared archive locked when the iOS app is suspended.
        if ProcessInfo.processInfo.isiOSAppOnMac {
            guard let result = Self.renderWithCoreGraphics(decoded, tint: rgb, soft: soft, foot: foot) else { return nil }
            return DiscoverPaint(image: result, red: rgb.0, green: rgb.1, blue: rgb.2)
        }
        #endif
        let image = CIImage(cgImage: decoded)
        let rect = image.extent
        let blurred = image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: rect.width * (soft ? 0.09 : 0.055)]).cropped(to: rect)
        let mask = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: rect.height * foot.blurTop),
            "inputPoint1": CIVector(x: 0, y: rect.height * foot.blurBottom),
            "inputColor0": CIColor.black, "inputColor1": CIColor.white,
        ])!.outputImage!.cropped(to: rect)
        let progressive = soft ? blurred : blurred.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask])
        let tint = CIColor(red: rgb.0, green: rgb.1, blue: rgb.2)
        let fade = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: rect.height * foot.fadeTop),
            "inputPoint1": CIVector(x: 0, y: rect.height * foot.fadeBottom),
            "inputColor0": CIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 0),
            "inputColor1": tint,
        ])!.outputImage!.cropped(to: rect)
        let composited = fade.composited(over: progressive)
        guard let result = context.createCGImage(composited, from: rect) else { return nil }
        return DiscoverPaint(image: result, red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private static func renderWithCoreGraphics(_ image: CGImage, tint: (Double, Double, Double), soft: Bool, foot: Foot) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        func bitmap(width: Int, height: Int) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }

        let width = image.width, height = image.height
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let blurred = Self.blurred(image, sigma: soft ? 0.09 : 0.055, space: colorSpace),
              let output = bitmap(width: width, height: height) else { return nil }
        output.interpolationQuality = .high

        func gradient(_ bottom: CGColor, _ top: CGColor, from lower: CGFloat, to upper: CGFloat) {
            guard let ramp = CGGradient(colorsSpace: colorSpace, colors: [bottom, top] as CFArray, locations: [0, 1]) else { return }
            output.drawLinearGradient(ramp, start: CGPoint(x: 0, y: rect.height * lower),
                                      end: CGPoint(x: 0, y: rect.height * upper),
                                      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        if soft {
            output.draw(blurred, in: rect)
        } else {
            output.draw(image, in: rect)
            output.beginTransparencyLayer(auxiliaryInfo: nil)
            output.draw(blurred, in: rect)
            output.setBlendMode(.destinationIn)
            gradient(CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0), from: foot.blurBottom, to: foot.blurTop)
            output.endTransparencyLayer()
        }

        let color = CGColor(srgbRed: tint.0, green: tint.1, blue: tint.2, alpha: 1)
        gradient(color, color.copy(alpha: 0) ?? color, from: foot.fadeBottom, to: foot.fadeTop)
        return output.makeImage()
    }

    /// Core Image's Gaussian blur, on the CPU: a copy small enough to be quick, blurred with four box passes (as good as a
    /// Gaussian at this size), which the full-size draw then enlarges smoothly. Without the blur, a copy that small
    /// enlarged into visible squares. `sigma` is a fraction of the width, like the Core Image radius above.
    /// At most 192 pixels wide; also the fill behind a portrait cover on a landscape card (`PosterImage.whole`).
    static func blurred(_ image: CGImage, sigma: Double, space: CGColorSpace) -> CGImage? {
        let width = min(image.width, 192)
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        let rowBytes = width * 4
        guard let small = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = small.data, let scratch = malloc(rowBytes * height) else { return nil }
        defer { free(scratch) }
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // n passes of a box w pixels wide spread a pixel as far as a Gaussian with the variance n(w^2 - 1)/12.
        let deviation = Double(width) * sigma
        let box = UInt32((3 * deviation * deviation + 1).squareRoot().rounded()) | 1
        var picture = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        var spare = vImage_Buffer(data: scratch, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        for _ in 0..<2 {
            // Edge-extended, as `clampedToExtent()` is for Core Image; every channel is blurred alike, alpha included.
            guard vImageBoxConvolve_ARGB8888(&picture, &spare, nil, 0, 0, box, box, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError,
                  vImageBoxConvolve_ARGB8888(&spare, &picture, nil, 0, 0, box, box, nil, vImage_Flags(kvImageEdgeExtend)) == kvImageNoError
            else { return nil }
        }
        return small.makeImage()
    }

    private func palette(_ image: CGImage) -> (Double, Double, Double) {
        let width = 24, height = 36
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let bitmap = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return (0.08, 0.08, 0.08)
        }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        struct Bin { var weight = 0.0; var r = 0.0; var g = 0.0; var b = 0.0 }
        var bins: [Int: Bin] = [:]
        // CGContext's first row is the image's bottom. Prefer the lower half; ignore printed
        // white credits and near-black letterboxing when choosing a surrounding surface.
        for y in 0..<22 {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
                let high = max(r, g, b), low = min(r, g, b)
                guard high > 0.055, low < 0.88 else { continue }
                let saturation = high > 0 ? (high - low) / high : 0
                let weight = (0.35 + saturation * 1.65) * (1 - Double(y) / 45)
                let key = Int(r * 5) * 36 + Int(g * 5) * 6 + Int(b * 5)
                var bin = bins[key, default: Bin()]
                bin.weight += weight; bin.r += r * weight; bin.g += g * weight; bin.b += b * weight
                bins[key] = bin
            }
        }
        guard let dominant = bins.values.max(by: { $0.weight < $1.weight }), dominant.weight > 0 else { return (0.08, 0.08, 0.08) }
        return (dominant.r / dominant.weight, dominant.g / dominant.weight, dominant.b / dominant.weight)
    }
}

/// Lives behind the scroll view. Only the cover responds to scroll; the sampled surface stays
/// screen-sized. The image is already progressively blurred, avoiding live full-screen blur passes.
struct DiscoverBackdrop: View {
    /// A smoothstep from clear to `color` between two heights of the box, then the colour to its foot.
    fileprivate static func footFade(_ color: Color, from: CGFloat, to: CGFloat) -> [Gradient.Stop] {
        let steps = 8
        var stops = (0...steps).map { step -> Gradient.Stop in
            let x = Double(step) / Double(steps)
            return .init(color: color.opacity(x * x * (3 - 2 * x)), location: from + (to - from) * x)
        }
        if to < 1 { stops.append(.init(color: color, location: 1)) }
        return stops
    }
    let paint: DiscoverPaint?
    let width: CGFloat
    let heroHeight: CGFloat
    let scrollY: CGFloat
    let trailer: TMDBMatch.Trailer?
    let playsTrailer: Bool
    /// With no hero poster, the theme's canvas in the page's appearance, as on the other tabs, instead of the plain
    /// near-black one (#4291).
    var plainFollowsScheme = false
    @Environment(\.colorScheme) private var scheme
    /// The hero's own cover on Watch Now and Discover: dots while it loads and Halftone grow as it comes (HeroCover.swift).
    var heroCover = false
    var coverFailed = false
    /// Watch Now's portrait hero on iPhone: the cover as wide as the page from its top, as a title's page shows its poster,
    /// rather than filling the box zoomed in by a fifth, which cut off the top of the picture and its sides.
    var fitsWidth = false
    @State private var videoReady = false
    /// Mac: the floating sidebar's width, which the split view reports as a leading inset.
    @State private var leadingInset: CGFloat = 0
    /// The width the backdrop spans once it runs under the safe areas. `width` is the page's, inside them: where the
    /// screen has side insets (the iPhone Duo's side bars and cameras, a phone held sideways), art only `width` wide
    /// stood in the middle with bare strips of its colour on both sides (#3026).
    @State private var bleedWidth: CGFloat = 0
    var body: some View {
        #if os(tvOS)
        ZStack(alignment: .top) {
            Color(red: 0.018, green: 0.028, blue: 0.035)
            ZStack {
                HeroCoverStage(paint: paint, failed: coverFailed, box: CGSize(width: width, height: heroHeight),
                               visible: scrollY < heroHeight, ground: Color(red: 0.018, green: 0.028, blue: 0.035), enabled: heroCover) { paint in
                    Image(decorative: paint.image, scale: 1).resizable().scaledToFill()
                        .frame(width: width, height: heroHeight).clipped()
                }
                if let trailer, playsTrailer {
                    DiscoverTrailer(trailer: trailer).frame(width: width, height: heroHeight).clipped()
                }
                LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .leading, endPoint: .trailing)
                LinearGradient(stops: [.init(color: .clear, location: 0.6), .init(color: Color(red: 0.018, green: 0.028, blue: 0.035), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .frame(width: width, height: heroHeight)
            .offset(y: -max(0, scrollY) * 0.6)
            .opacity(max(0, 1 - max(0, scrollY) / heroHeight))
        }.ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false)
        #else
        let artWidth = max(width, bleedWidth)
        ZStack(alignment: .top) {
            Group {
                if let color = paint?.color { color }
                else if plainFollowsScheme { ThemeCanvas(palette: ColorThemes.shared.current.palette, dark: scheme == .dark) }
                else { Color(white: 0.06) }
            }
            HeroCoverStage(paint: paint, failed: coverFailed, box: CGSize(width: width, height: heroHeight),
                           visible: scrollY < heroHeight, drift: -max(0, scrollY) * 0.78, enabled: heroCover) { paint in
                // Fitting the width: the cover's own height (a poster's foot already fades into its colour), but no less
                // than most of the box, so a landscape picture still fills it, cropped at the sides.
                let pictureHeight = fitsWidth
                    ? max(artWidth * CGFloat(paint.image.height) / CGFloat(max(paint.image.width, 1)), heroHeight * 0.6) : heroHeight
                // The page's width for layout, the whole bleed for the art: in an overlay, so the wider art doesn't
                // widen the page under the side bars.
                Color.clear.frame(width: width, height: heroHeight).overlay(alignment: .top) {
                    Image(decorative: paint.image, scale: 1).resizable().scaledToFill()
                        .frame(width: artWidth, height: pictureHeight)
                        // Fitting the width, pulling down stretches it from its top edge, which stays put.
                        .scaleEffect(fitsWidth ? 1 + max(0, -scrollY) / max(pictureHeight, 1) : 1.2 + max(0, -scrollY) / max(heroHeight, 1),
                                     anchor: fitsWidth ? .top : .center)
                        .offset(y: fitsWidth ? -max(0, scrollY) * 0.78 : -scrollY * 0.78)
                        .opacity(max(0, 1 - max(0, scrollY - heroHeight * 0.45) / (heroHeight * 0.55)))
                        .opacity(videoReady ? 0 : 1)
                        .frame(width: artWidth, height: heroHeight, alignment: .top).clipped()
                        // The foot fades into the colour under it. Drawn over in that colour, not masked: a mask over art
                        // that moves with the scroll was rendered offscreen again on every frame (#3412). The same
                        // picture: the art shows through the gradient as it did through the mask.
                        .overlay {
                            if fitsWidth {
                                // The picture melts into a soft copy of itself, which settles into the page's colour
                                // (`HeroMelt`). A fade straight to the flat colour left the picture's foot half
                                // dissolved over it: lettering in the cover showed through as a dirty band.
                                HeroMelt(paint: paint, size: CGSize(width: artWidth, height: heroHeight),
                                         foot: min(1, pictureHeight / max(heroHeight, 1)))
                            } else {
                                LinearGradient(stops: [.init(color: paint.color.opacity(0), location: 0.72), .init(color: paint.color, location: 1)],
                                               startPoint: .top, endPoint: .bottom)
                            }
                        }
                }
            }
            if let trailer, playsTrailer {
                // On the Mac the video runs on under the sidebar, mirrored there, while staying centred on the page
                // (the inset is 0 elsewhere); elsewhere it spans the bleed as the art does. An overlay, so the wider
                // video doesn't widen the page.
                Color.clear.frame(width: width, height: heroHeight).overlay(alignment: leadingInset > 0 ? .trailing : .center) {
                    DiscoverTrailer(trailer: trailer, mirrorWidth: leadingInset) { ready in
                        withAnimation(.easeOut(duration: 0.4)) { videoReady = ready }
                    }
                        .frame(width: artWidth + leadingInset, height: heroHeight)
                        .clipped()
                }
                    .offset(y: -max(0, scrollY) * 0.78)
                    .opacity(max(0, 1 - max(0, scrollY) / (heroHeight * 0.35)))
                    .allowsHitTesting(false)
            }
        }
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.leading } action: { leadingInset = $0 }
        #endif
        // Measured inside the full bleed below: the whole span the colour fills.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bleedWidth = $0 }
        .discoverFullBleed()
        .accessibilityHidden(true)
        .onChange(of: trailer?.key) { _, _ in videoReady = false }
        .onChange(of: playsTrailer) { _, plays in if !plays { videoReady = false } }
        #endif
    }
}

/// The foot of a portrait hero's cover: the picture gives way to a blurred copy of itself (continued below its foot by
/// its reflection, so a cover shorter than the box has something of its own under it), which takes on the cover's colour
/// on the way down and is that colour alone at the box's foot, where the page goes on in it.
///
/// Baked once per cover and box into a small bitmap with the fade in its alpha, then only drawn: a live blur or a mask
/// over art that moves with the scroll was rendered offscreen again on every frame (#3412). Until it is ready, the plain
/// fade to the colour.
private struct HeroMelt: View {
    let paint: DiscoverPaint
    let size: CGSize
    /// Where the picture ends, as a share of the box's height.
    let foot: CGFloat
    @State private var melted: CGImage?

    private struct Key: Hashable { let image: ObjectIdentifier; let width: Int; let height: Int; let foot: Int }

    var body: some View {
        ZStack {
            if let melted {
                Image(decorative: melted, scale: 1).resizable().interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .transition(.opacity)
            } else {
                LinearGradient(stops: DiscoverBackdrop.footFade(paint.color, from: max(0, foot - 0.32), to: foot),
                               startPoint: .top, endPoint: .bottom)
            }
        }
        .task(id: Key(image: ObjectIdentifier(paint.image), width: Int(size.width), height: Int(size.height), foot: Int(foot * 100))) {
            guard size.width > 1, size.height > 1 else { return }
            let paint = paint, size = size, foot = foot
            let image = await Task.detached(priority: .userInitiated) { Self.render(paint, size: size, foot: foot) }.value
            guard !Task.isCancelled, let image else { return }
            withAnimation(.easeOut(duration: 0.25)) { melted = image }
        }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    private nonisolated static func render(_ paint: DiscoverPaint, size: CGSize, foot: CGFloat) -> CGImage? {
        let width = 160
        let height = max(2, Int((CGFloat(width) * size.height / size.width).rounded()))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let stage = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        stage.setFillColor(red: paint.red, green: paint.green, blue: paint.blue, alpha: 1)
        stage.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // The picture as the hero shows it (filling the box's width over `foot` of its height, from the top), then its
        // reflection under it. Core Graphics counts up from the bottom.
        let pictureHeight = h * foot
        let scale = max(w / CGFloat(paint.image.width), pictureHeight / CGFloat(max(paint.image.height, 1)))
        let drawn = CGSize(width: CGFloat(paint.image.width) * scale, height: CGFloat(paint.image.height) * scale)
        let rect = CGRect(x: (w - drawn.width) / 2, y: h - pictureHeight + (pictureHeight - drawn.height) / 2, width: drawn.width, height: drawn.height)
        stage.interpolationQuality = .medium
        stage.saveGState()
        stage.clip(to: CGRect(x: 0, y: h - pictureHeight, width: w, height: pictureHeight))
        stage.draw(paint.image, in: rect)
        stage.restoreGState()
        if foot < 1 {
            stage.saveGState()
            stage.clip(to: CGRect(x: 0, y: h - pictureHeight * 2, width: w, height: pictureHeight))
            stage.translateBy(x: 0, y: 2 * (h - pictureHeight))
            stage.scaleBy(x: 1, y: -1)
            stage.draw(paint.image, in: rect)
            stage.restoreGState()
        }
        guard let sharp = stage.makeImage() else { return nil }
        let source = CIImage(cgImage: sharp)
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(width) * 0.075).cropped(to: source.extent)
        guard let soft = context.createCGImage(blurred, from: source.extent, format: .RGBA8, colorSpace: space),
              let out = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info),
              let data = out.data else { return nil }
        out.draw(soft, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let tone = [paint.red, paint.green, paint.blue].map { min(1, max(0, $0)) * 255 }
        func smooth(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }
        let foot = Double(foot)
        // The blur comes in over the picture's lower part and is whole at its foot.
        let reach = 0.36
        // From there (no lower than most of the way down) the colour takes over, and is alone at the box's foot.
        let settle = min(foot, 0.7)
        for row in 0..<height {
            let y = (Double(row) + 0.5) / Double(height)
            let alpha = smooth((y - (foot - reach)) / reach)
            let tint = 0.3 + 0.7 * smooth((y - settle) / max(0.05, 1 - settle))
            for column in 0..<width {
                let at = (row * width + column) * 4
                for channel in 0..<3 {
                    let mixed = Double(pixels[at + channel]) * (1 - tint) + tone[channel] * tint
                    pixels[at + channel] = UInt8(min(255, max(0, (mixed * alpha).rounded())))
                }
                pixels[at + 3] = UInt8((alpha * 255).rounded())
            }
        }
        return out.makeImage()
    }
}

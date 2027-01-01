import SwiftUI
import Accelerate
import CoreImage
import ImageIO
import TVCore

/// The colour a cover gives the surface around it.
struct DiscoverTint: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
}

/// A bounded, off-main-thread paint pass. The bottom of a cover gradually loses detail and
/// merges into its own colour, so the full-screen background and the scrolling shelves join.
struct DiscoverPaint: @unchecked Sendable {
    let image: CGImage
    let red: Double
    let green: Double
    let blue: Double
    /// A landscape picture for the iPhone's portrait hero, left as it came: the hero shows it whole, moved down and faded
    /// at its top and foot (`DiscoverBackdrop`).
    var card = false
    var color: Color { Color(red: red, green: green, blue: blue) }
    var isDark: Bool { red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.58 }
    var bytes: Int { image.bytesPerRow * image.height }
}

actor DiscoverPainter {
    static let shared = DiscoverPainter()
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var cache: [String: DiscoverPaint] = [:]
    private var order: [String] = []
    private var pending: [String: Task<DiscoverPaint?, Never>] = [:]
    /// Covers kept for a page opened again, at most this many bytes of pixels (a Mac cover is 3.5 MB, a phone's 6.5): the
    /// page on screen holds its own.
    private static let budget = 24 << 20
    private var bytes = 0
    private var tints: [String: DiscoverTint] = [:]
    private var pendingTints: [String: Task<DiscoverTint?, Never>] = [:]

    /// Only the colour `paint` would give, for a card or a page that shows no painted cover: nothing is blurred, and the
    /// pixels go once they are read.
    func tint(_ source: URL) async -> DiscoverTint? {
        let key = source.absoluteString
        if let tint = tints[key] { return tint }
        if let task = pendingTints[key] { return await task.value }
        let task = Task { () -> DiscoverTint? in
            for url in [Self.rendition(source), source] {
                if let (image, file) = await Self.decode(url, headers: [:]) {
                    file.keep()
                    let rgb = palette(image)
                    return DiscoverTint(red: rgb.0, green: rgb.1, blue: rgb.2)
                }
                if url == source { break }
            }
            return nil
        }
        pendingTints[key] = task
        let tint = await task.value
        pendingTints[key] = nil
        if let tint {
            if tints.count >= 300 { tints.removeAll() }
            tints[key] = tint
        }
        return tint
    }

    /// Puts a cover's file on disk without decoding it, so painting it later needs no network.
    nonisolated static func fetch(_ source: URL) async -> Bool {
        for url in [rendition(source), source] {
            if let file = try? await PosterFile.load(url, headers: [:]),
               let image = CGImageSourceCreateWithData(file.data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
               CGImageSourceGetCount(image) > 0 {
                file.keep()
                return true
            }
            if url == source { break }
        }
        return false
    }

    /// The rails use w500; the full-width cover needs enough pixels for the phone's display.
    private nonisolated static func rendition(_ source: URL) -> URL {
        guard ["images.tmdb.org", "image.tmdb.org"].contains(source.host ?? "") else { return source }
        return URL(string: source.absoluteString.replacingOccurrences(of: "/w500/", with: "/w1280/").replacingOccurrences(of: "/w780/", with: "/w1280/")) ?? source
    }

    private nonisolated static func decode(_ url: URL, headers: [String: String]) async -> (CGImage, PosterFile)? {
        guard let file = try? await PosterFile.load(url, headers: headers),
              let source = CGImageSourceCreateWithData(file.data as CFData, nil),
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return (decoded, file)
    }

    /// `headers` for a source's poster; `soft` blurs the whole cover, for a poster standing in for a backdrop (Watch Now's
    /// Up Next), whose sharp half would show its low resolution at the size of the screen. `shortFootWhenWide`: a
    /// landscape picture (a video site's thumbnail) blurs and fades only its lowest third, not its lower half: in the
    /// iPhone's portrait hero it is about half as tall as a poster, and the usual foot left most of it a blur.
    func paint(_ source: URL, headers: [String: String] = [:], soft: Bool = false, shortFootWhenWide: Bool = false) async -> DiscoverPaint? {
        let key = (soft ? "soft|" : "") + (shortFootWhenWide ? "wide|" : "") + source.absoluteString
        if let cached = cache[key] { return cached }
        if let task = pending[key] { return await task.value }
        let url = Self.rendition(source)
        let task = Task {
            #if DEBUG
            // QA: hold covers back to see the heroes' loading dots (-qaHeroCoverDelay <seconds>).
            let qaDelay = UserDefaults.standard.double(forKey: "qaHeroCoverDelay")
            if qaDelay > 0 { try? await Task.sleep(for: .seconds(qaDelay)) }
            #endif
            let paint = await self.render(url, headers: headers, soft: soft, shortFootWhenWide: shortFootWhenWide)
            // A larger rendition can fail even when the catalog's own poster loads (#8091).
            guard paint == nil, url != source else { return paint }
            return await self.render(source, headers: headers, soft: soft, shortFootWhenWide: shortFootWhenWide)
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        if let result {
            cache[key] = result
            order.append(key)
            bytes += result.bytes
            while bytes > Self.budget, order.count > 1, let gone = cache.removeValue(forKey: order.removeFirst()) { bytes -= gone.bytes }
        }
        return result
    }

    /// Where the foot starts, as fractions of the height from the bottom: sharp above `blurTop`, all blurred below
    /// `blurBottom`, fading into the colour from `fadeTop` down to `fadeBottom`.
    private struct Foot {
        var blurTop = 0.62, blurBottom = 0.38, fadeTop = 0.52, fadeBottom = 0.015
        /// A poster in a phone's or an upright iPad's hero: sharp down to where the title starts. People stand in the middle of
        /// posters, and the usual foot blurred their faces away.
        static let upright = Foot(blurTop: 0.44, blurBottom: 0.24, fadeTop: 0.42, fadeBottom: 0.06)
    }

    private func render(_ url: URL, headers: [String: String], soft: Bool, shortFootWhenWide: Bool) async -> DiscoverPaint? {
        guard let (decoded, file) = await Self.decode(url, headers: headers) else { return nil }
        file.keep()
        let rgb = palette(decoded)
        // A video site's thumbnail carries its own lettering to its edges; blurred and faded at the foot, the
        // lettering smeared into a dirty band over the colour. It goes to the hero untouched, to be shown whole.
        if shortFootWhenWide && decoded.width > decoded.height {
            return DiscoverPaint(image: decoded, red: rgb.0, green: rgb.1, blue: rgb.2, card: true)
        }
        #if os(iOS)
        let foot = decoded.height > decoded.width ? Foot.upright : Foot()
        #else
        let foot = Foot()
        #endif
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
    /// `color` easing away over the top share of a box, and easing back in over its foot share.
    fileprivate static func edgeFades(_ color: Color, top: CGFloat, foot: CGFloat) -> [Gradient.Stop] {
        let steps = 8
        func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        let down = (0...steps).map { step -> Gradient.Stop in
            let x = Double(step) / Double(steps)
            return .init(color: color.opacity(1 - ease(x)), location: top * x)
        }
        let up = (0...steps).map { step -> Gradient.Stop in
            let x = Double(step) / Double(steps)
            return .init(color: color.opacity(ease(x)), location: 1 - foot + foot * x)
        }
        return down + up
    }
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
    /// Home heroes alone opt out of the cover's page tint (#6604). Title detail pages keep their existing art.
    var usesPosterTint = true
    @Environment(\.colorScheme) private var scheme
    /// The hero's own cover on Watch Now and Discover: dots while it loads and Halftone grow as it comes (HeroCover.swift).
    var heroCover = false
    var coverFailed = false
    /// Watch Now's portrait hero on iPhone: the cover as wide as the page from its top, as a title's page shows its poster,
    /// rather than filling the box zoomed in by a fifth, which cut off the top of the picture and its sides.
    var fitsWidth = false
    /// The hero's words stand at the lower leading corner (`DiscoverLayout.heroLeads`): the page's colour gathers there.
    var shadesLeading = false
    var trailerMuted = true
    var trailerReadyChanged: (Bool) -> Void = { _ in }
    @State private var videoReady = false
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
        // Measure the space offered under the bars. Measuring the stack instead fed the wider art back into
        // its own width, adding a side inset on every layout pass after rotation or beside an iPad sidebar.
        GeometryReader { proxy in
            backdrop(artWidth: max(width, proxy.size.width), leadingInset: proxy.safeAreaInsets.leading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .discoverFullBleed()
        #if os(iOS)
        .background { PageSurround(color: surround) }
        #endif
        .accessibilityHidden(true)
        .onChange(of: trailer?.key) { _, _ in videoReady = false; trailerReadyChanged(false) }
        .onChange(of: playsTrailer) { _, plays in if !plays { videoReady = false; trailerReadyChanged(false) } }
        #endif
    }

    #if os(iOS)
    /// The page's own colour, around it while it is drawn smaller (`PageSurround`).
    private var surround: Color {
        guard usesPosterTint, paint != nil || !plainFollowsScheme else {
            let palette = ColorThemes.shared.current.palette
            return scheme == .dark ? palette.backdropDark : palette.backdropLight
        }
        return paint?.color ?? Color(white: 0.06)
    }
    #endif

    #if !os(tvOS)
    private func backdrop(artWidth: CGFloat, leadingInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Group {
                if !usesPosterTint || (paint == nil && plainFollowsScheme) {
                    ThemeCanvas(palette: ColorThemes.shared.current.palette, dark: scheme == .dark)
                } else if let color = paint?.color { color }
                else { Color(white: 0.06) }
            }
            if usesPosterTint {
                artwork(artWidth: artWidth, leadingInset: leadingInset)
            } else if HeroTintPreference.fadeEnd(height: heroHeight) > 0 {
                neutralArtwork(artWidth: artWidth, leadingInset: leadingInset)
            }
        }
    }

    /// Keep the poster/trailer at the top, but reveal the theme canvas before the hero's text and shelves.
    /// For a solid theme draw the fade over the art (no live mask, #3412). Mixed themes use a mask
    /// on the bounded hero alone, so their continuous canvas gradient isn't replaced by a flat patch.
    @ViewBuilder private func neutralArtwork(artWidth: CGFloat, leadingInset: CGFloat) -> some View {
        let palette = ColorThemes.shared.current.palette
        let foot = HeroTintPreference.fadeEnd(height: heroHeight)
        let top = min(0.08, foot * 0.2)
        let clearFrom = max(top, foot - 0.32)
        let picture = ZStack(alignment: .top) {
            artwork(artWidth: artWidth, leadingInset: leadingInset)
        }
        .frame(width: artWidth, height: heroHeight, alignment: .top)
        if palette.regions == nil {
            let ground = scheme == .dark ? palette.backdropDark : palette.backdropLight
            picture.overlay {
                LinearGradient(stops: [
                    .init(color: ground, location: 0),
                    .init(color: ground.opacity(0), location: top),
                    .init(color: ground.opacity(0), location: clearFrom),
                    .init(color: ground, location: foot),
                    .init(color: ground, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        } else {
            picture.mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: top),
                    .init(color: .white, location: clearFrom),
                    .init(color: .clear, location: foot),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    @ViewBuilder private func artwork(artWidth: CGFloat, leadingInset: CGFloat) -> some View {
        // The stage spans the bleed, as the art does: at the page's width its loading dots centred in the bleed
        // and stopped short of the edge beside an iPad sidebar, a black band where the cover reaches (#7639).
        HeroCoverStage(paint: paint, failed: coverFailed, box: CGSize(width: artWidth, height: heroHeight),
                       visible: scrollY < heroHeight, drift: -max(0, scrollY) * 0.78, enabled: heroCover) { paint in
            if fitsWidth, paint.card {
                // A landscape thumbnail: whole, as wide as the page, moved down to stand just above the title, clear of
                // the status bar and the top buttons, and fading into its colour at its top and its foot alike.
                let aspect = CGFloat(paint.image.width) / CGFloat(max(paint.image.height, 1))
                let pictureHeight = artWidth / aspect
                let top = max(0, heroHeight - 225 - pictureHeight)
                Color.clear.frame(width: artWidth, height: heroHeight).overlay(alignment: .top) {
                    Image(decorative: paint.image, scale: 1).resizable()
                        .frame(width: artWidth, height: pictureHeight)
                        .overlay {
                            LinearGradient(stops: Self.edgeFades(paint.color, top: 0.2, foot: 0.28), startPoint: .top, endPoint: .bottom)
                        }
                        .scaleEffect(1 + max(0, -scrollY) / max(heroHeight, 1) * 0.3)
                        .padding(.top, top)
                        .offset(y: -max(0, scrollY) * 0.78)
                        .opacity(max(0, 1 - max(0, scrollY - heroHeight * 0.45) / (heroHeight * 0.55)))
                }
            } else {
                // A landscape backdrop (the Mac hero's cover) is already wide: fit it by width and let its foot fade
                // into the colour, rather than scaling a portrait poster by a fifth and cropping its top and sides
                // (#6795). Portrait covers keep filling the box, so an upright poster still shows on the phone.
                let landscapeArt = paint.image.width > paint.image.height
                let fitByWidth = fitsWidth || landscapeArt
                let pictureHeight = fitByWidth
                    ? max(artWidth * CGFloat(paint.image.height) / CGFloat(max(paint.image.width, 1)), heroHeight * 0.6) : heroHeight
                // The whole bleed for layout and art alike, in an overlay, so the wider art doesn't widen the
                // page under the side bars.
                Color.clear.frame(width: artWidth, height: heroHeight).overlay(alignment: .top) {
                    Image(decorative: paint.image, scale: 1).resizable().scaledToFill()
                        .frame(width: artWidth, height: pictureHeight)
                        // Fitting the width, pulling down stretches it from its top edge, which stays put.
                        .scaleEffect(fitByWidth ? 1 + max(0, -scrollY) / max(pictureHeight, 1) : 1.2 + max(0, -scrollY) / max(heroHeight, 1),
                                     anchor: fitByWidth ? .top : .center)
                        .offset(y: fitByWidth ? -max(0, scrollY) * 0.78 : -scrollY * 0.78)
                        .opacity(max(0, 1 - max(0, scrollY - heroHeight * 0.45) / (heroHeight * 0.55)))
                        .opacity(videoReady ? 0 : 1)
                        .frame(width: artWidth, height: heroHeight, alignment: .top).clipped()
                        // The foot fades into the colour under it. Drawn over in that colour, not masked: a mask over art
                        // that moves with the scroll was rendered offscreen again on every frame (#3412). The same
                        // picture: the art shows through the gradient as it did through the mask.
                        .overlay {
                            if fitByWidth {
                                // The fade ends at the picture's own foot, not the box's: a landscape cover is shorter
                                // than the box, and a fade measured on the box began under it, so the picture stopped
                                // at a hard edge above the colour. Eased, over the picture's lower part: a straight ramp
                                // shows as a band where it starts and where it ends.
                                let foot = min(1, pictureHeight / max(heroHeight, 1))
                                LinearGradient(stops: Self.footFade(paint.color, from: max(0, foot - 0.32), to: foot),
                                               startPoint: .top, endPoint: .bottom)
                            } else {
                                LinearGradient(stops: [.init(color: paint.color.opacity(0), location: 0.72), .init(color: paint.color, location: 1)],
                                               startPoint: .top, endPoint: .bottom)
                            }
                        }
                }
            }
        }
        if let trailer, playsTrailer {
            // On the Mac the video runs on under the sidebar, mirrored there, while staying centred on the page
            // (the inset is 0 elsewhere); elsewhere it spans the bleed as the art does. An overlay, so the wider
            // video doesn't widen the page.
            Color.clear.frame(width: width, height: heroHeight).overlay(alignment: leadingInset > 0 ? .trailing : .center) {
                DiscoverTrailer(trailer: trailer, mirrorWidth: leadingInset, muted: trailerMuted) { ready in
                    withAnimation(.easeOut(duration: 0.4)) { videoReady = ready }
                    trailerReadyChanged(ready)
                }
                    .frame(width: artWidth + leadingInset, height: heroHeight)
                    .clipped()
            }
                .offset(y: -max(0, scrollY) * 0.78)
                .opacity(max(0, 1 - max(0, scrollY) / (heroHeight * 0.35)))
                .allowsHitTesting(false)
        }
        if usesPosterTint, shadesLeading, let color = paint?.color {
            EllipticalGradient(stops: [.init(color: color.opacity(0.85), location: 0), .init(color: color.opacity(0.6), location: 0.4),
                                       .init(color: color.opacity(0), location: 1)],
                               center: UnitPoint(x: leadingInset / max(artWidth, 1), y: 0.85), startRadiusFraction: 0, endRadiusFraction: 0.62)
                .frame(width: artWidth, height: heroHeight)
                .offset(y: -max(0, scrollY) * 0.78)
                .opacity(max(0, 1 - max(0, scrollY) / heroHeight))
                .allowsHitTesting(false)
        }
    }
    #endif
}

#if os(iOS)
/// Swiping back to a page that painted itself from its cover, iOS draws the page behind a little smaller, and the app's
/// light or dark ground stood around it as a frame (#11476). Its stack takes the page's colour while the page is on screen.
private struct PageSurround: UIViewRepresentable {
    let color: Color
    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Marker, context: Context) { view.color = UIColor(color); view.paint() }

    final class Marker: UIView {
        var color = UIColor.clear
        private weak var painted: UIView?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { paint(); return }
            // Unless the page now on screen has painted it already.
            if let painted, painted.backgroundColor == color { painted.backgroundColor = .systemBackground }
            painted = nil
        }

        func paint() {
            guard window != nil else { return }
            var next: UIResponder? = self
            while let responder = next, !(responder is UINavigationController) { next = responder.next }
            guard let ground = (next as? UINavigationController)?.view else { return }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "qaSurround") { NSLog("QASURROUND was %@", String(describing: ground.backgroundColor)) }
            #endif
            painted = ground
            if ground.backgroundColor != color { ground.backgroundColor = color }
        }
    }
}
#endif

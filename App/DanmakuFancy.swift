import CoreText
import Foundation
import TVCore

/// Fancy danmaku (花式弹幕): a share of the comments drawn with a static decoration around the text —
/// a gold badge frame, a meteor tail, a glitch echo, a comic burst or an ice plate. Ported from the
/// same five styles in ArcaneWin (a Windows player by the same author), where they are drawn the same
/// way: the decoration is baked into the comment's one pre-rendered image, so moving it costs nothing
/// per frame. Off by default; the text keeps the comment's own colour, only the decoration is added.
enum DanmakuFancyKind: String, CaseIterable, Sendable {
    case badge, meteor, glitch, comic, ice
}

enum DanmakuFancy {
    static let key = "danmakuFancy", ratioKey = "danmakuFancyRatio"
    /// One comment in five, as ArcaneWin starts.
    static let standardRatio = 0.2
    static let ratios: [Double] = [0.1, 0.2, 0.3, 0.5, 1]

    static func clampedRatio(_ ratio: Double) -> Double {
        ratio.isFinite ? min(1, max(0, ratio)) : standardRatio
    }

    /// The ratio after this one, for a row that steps through them with each press.
    static func nextRatio(after ratio: Double) -> Double {
        ratios.first { $0 > clampedRatio(ratio) + 0.001 } ?? ratios[0]
    }

    /// Which style a comment gets, or nil for a plain one. Worked out from the words alone (FNV-1a),
    /// so the same words always look the same, a repeated 哈哈哈 doesn't change costume mid-track, and
    /// raising the ratio only adds decorated comments, never undecorates one.
    static func kind(for text: String, ratio: Double) -> DanmakuFancyKind? {
        let ratio = clampedRatio(ratio)
        guard ratio > 0 else { return nil }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        guard Double(hash % 10_000) / 10_000 < ratio else { return nil }
        return DanmakuFancyKind.allCases[Int((hash >> 16) % UInt64(DanmakuFancyKind.allCases.count))]
    }

    /// How much wider than the plain text a decorated comment is drawn, in points at text `size`.
    /// The lanes are reserved from this width, not the text's, so a meteor's tail can't be rear-ended.
    static func width(_ text: String, size: CGFloat, kind: DanmakuFancyKind) -> Double {
        DanmakuText.width(text, size: size) + Double(extraWidth(kind, size: size))
    }

    /// The decoration's room beside the text. Heights grow too (a badge is taller than its lane and
    /// overlaps the rows above and below a little, as in ArcaneWin); only the width is reserved.
    private static func extraWidth(_ kind: DanmakuFancyKind, size: CGFloat) -> CGFloat {
        let th = size * 1.15
        switch kind {
        case .badge: return th * 1.1 + th * 0.28 + th * 0.5 // avatar, gap, frame padding
        case .meteor: return th * 4.0 + th * 0.6 + th * 0.35 // tail, head, gap
        case .glitch: return th * 0.35
        case .comic: return th * 1.1
        case .ice: return th * 0.9
        }
    }

    private static func heightFactor(_ kind: DanmakuFancyKind) -> CGFloat {
        switch kind {
        case .badge: 1.32
        case .meteor: 1.15
        case .glitch: 1.25
        case .comic: 1.55
        case .ice: 1.35
        }
    }

    // NSCache is thread-safe; comments are drawn on the main thread anyway.
    nonisolated(unsafe) private static let fonts = NSCache<NSNumber, CTFont>()

    private static func font(_ size: CGFloat) -> CTFont {
        if let font = fonts.object(forKey: size as NSNumber) { return font }
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) ?? base
        fonts.setObject(font, forKey: size as NSNumber)
        return font
    }

    private static func line(_ text: String, font: CTFont, color: CGColor, strokeWidth: CGFloat? = nil) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color,
        ]
        if let strokeWidth {
            attributes[.init(kCTStrokeWidthAttributeName as String)] = strokeWidth
            attributes[.init(kCTStrokeColorAttributeName as String)] = color
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// A decorated comment as one image, drawn once like `DanmakuText.image`. `outline` is the edge's
    /// width in percent of the text size, as there.
    static func image(_ text: String, color: UInt32, size: CGFloat, scale: CGFloat,
                      outline edge: CGFloat = 6, kind: DanmakuFancyKind) -> CGImage? {
        let font = font(size)
        let red = CGFloat(color >> 16 & 0xFF) / 255, green = CGFloat(color >> 8 & 0xFF) / 255, blue = CGFloat(color & 0xFF) / 255
        let dark = 0.299 * red + 0.587 * green + 0.114 * blue < 0.25
        let fill = line(text, font: font, color: CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        let outline = line(text, font: font, color: CGColor(gray: dark ? 1 : 0, alpha: dark ? 0.8 : 0.7), strokeWidth: edge)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(fill, &ascent, &descent, nil)
        let th = size * 1.15
        let width = textWidth + 6 + extraWidth(kind, size: size)
        let height = th * heightFactor(kind)
        let pixelsWide = Int((width * scale).rounded(.up)), pixelsHigh = Int((height * scale).rounded(.up))
        guard pixelsWide > 0, pixelsHigh > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setLineJoin(.round)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let textX: CGFloat
        switch kind {
        case .badge: textX = drawBadge(context, bounds: bounds, th: th)
        case .meteor: textX = drawMeteor(context, bounds: bounds, th: th)
        case .glitch:
            textX = th * 0.18 + 3
            drawGlitchEchoes(context, text: text, font: font, th: th, x: textX,
                             baseline: (height - ascent - descent) / 2 + descent, bounds: bounds)
        case .comic:
            drawComic(context, bounds: bounds, th: th)
            textX = th * 0.55
        case .ice:
            drawIce(context, bounds: bounds, th: th)
            textX = th * 0.45
        }
        for drawn in [outline, fill] {
            context.textPosition = CGPoint(x: textX, y: (height - ascent - descent) / 2 + descent)
            CTLineDraw(drawn, context)
        }
        return context.makeImage()
    }

    /// A thin gold stadium frame with a round amber avatar disc; returns where the text starts.
    private static func drawBadge(_ context: CGContext, bounds: CGRect, th: CGFloat) -> CGFloat {
        let border = max(1.6, th * 0.09)
        let frame = bounds.insetBy(dx: border / 2, dy: border / 2)
        let stadium = CGPath(roundedRect: frame, cornerWidth: frame.height / 2, cornerHeight: frame.height / 2, transform: nil)
        context.addPath(stadium)
        context.setFillColor(CGColor(gray: 0, alpha: 0.12))
        context.fillPath()
        context.addPath(stadium)
        context.setStrokeColor(rgb(0xE5B455))
        context.setLineWidth(border)
        context.strokePath()
        let avatar = th * 1.1
        let disc = CGRect(x: border + th * 0.1, y: (bounds.height - avatar) / 2, width: avatar, height: avatar)
        context.setFillColor(rgb(0xE89B3C))
        context.fillEllipse(in: disc)
        context.setFillColor(CGColor(gray: 1, alpha: 0.95))
        context.addPath(sparkle(center: CGPoint(x: disc.midX, y: disc.midY), radius: avatar * 0.3))
        context.fillPath()
        return disc.maxX + th * 0.28
    }

    /// A fading mint tail and a bright head before the text; returns where the text starts.
    private static func drawMeteor(_ context: CGContext, bounds: CGRect, th: CGFloat) -> CGFloat {
        let tail = th * 4.0, headRadius = th * 0.3, cy = bounds.height / 2
        let headX = tail + headRadius
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let glow = CGGradient(colorsSpace: space,
                                 colors: [rgb(0x3EE6B4, 0), rgb(0x3EE6B4, 0.22)] as CFArray, locations: [0, 1]) {
            context.saveGState()
            let band = CGRect(x: 0, y: cy - th * 0.22, width: tail + headRadius, height: th * 0.44)
            context.addPath(CGPath(roundedRect: band, cornerWidth: th * 0.22, cornerHeight: th * 0.22, transform: nil))
            context.clip()
            context.drawLinearGradient(glow, start: CGPoint(x: band.minX, y: cy), end: CGPoint(x: band.maxX, y: cy), options: [])
            context.restoreGState()
        }
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let core = CGGradient(colorsSpace: space,
                                 colors: [rgb(0xBFFFE6, 0), rgb(0xBFFFE6, 0.55), CGColor(gray: 1, alpha: 0.95)] as CFArray,
                                 locations: [0, 0.6, 1]) {
            context.saveGState()
            let band = CGRect(x: tail * 0.15, y: cy - th * 0.08, width: tail * 0.85 + headRadius, height: th * 0.16)
            context.addPath(CGPath(roundedRect: band, cornerWidth: th * 0.08, cornerHeight: th * 0.08, transform: nil))
            context.clip()
            context.drawLinearGradient(core, start: CGPoint(x: band.minX, y: cy), end: CGPoint(x: band.maxX, y: cy), options: [])
            context.restoreGState()
        }
        for (radius, alpha) in [(headRadius * 3, 0.18), (headRadius * 1.8, 0.4)] {
            context.setFillColor(rgb(0x8FFFD9, alpha))
            context.fillEllipse(in: CGRect(x: headX - radius, y: cy - radius, width: radius * 2, height: radius * 2))
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: headX - headRadius, y: cy - headRadius, width: headRadius * 2, height: headRadius * 2))
        return headX + headRadius + th * 0.35
    }

    /// Cyan and magenta echoes offset behind the text, with two slice bars over it.
    private static func drawGlitchEchoes(_ context: CGContext, text: String, font: CTFont, th: CGFloat,
                                         x: CGFloat, baseline: CGFloat, bounds: CGRect) {
        for (hex, dx, dy) in [(UInt32(0x00E5FF), -th * 0.09, CGFloat(0)), (UInt32(0xFF2E88), th * 0.09, -th * 0.04)] {
            context.textPosition = CGPoint(x: x + dx, y: baseline + dy)
            CTLineDraw(line(text, font: font, color: rgb(hex, 0.75)), context)
        }
        context.setFillColor(rgb(0x00E5FF, 0.55))
        context.fill(CGRect(x: 0, y: bounds.height - th * 0.35, width: bounds.width * 0.32, height: max(1.5, th * 0.07)))
        context.setFillColor(rgb(0xFF2E88, 0.55))
        context.fill(CGRect(x: bounds.width * 0.62, y: th * 0.2, width: bounds.width * 0.3, height: max(1.5, th * 0.07)))
    }

    /// A yellow comic burst with a black edge behind the text.
    private static func drawComic(_ context: CGContext, bounds: CGRect, th: CGFloat) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        let spikes = 14
        for i in 0..<(spikes * 2) {
            let angle = CGFloat(i) * .pi / CGFloat(spikes)
            let rx = bounds.width / 2 * (i.isMultiple(of: 2) ? 1 : 0.88)
            let ry = bounds.height / 2 * (i.isMultiple(of: 2) ? 1 : 0.82)
            let point = CGPoint(x: center.x + cos(angle) * rx, y: center.y + sin(angle) * ry)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(rgb(0xFFC400, 0.92))
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.85))
        context.setLineWidth(max(1.5, th * 0.09))
        context.strokePath()
    }

    /// A pale ice-blue plate with a bright edge and snow sparkles.
    private static func drawIce(_ context: CGContext, bounds: CGRect, th: CGFloat) {
        let plate = CGPath(roundedRect: bounds, cornerWidth: th * 0.32, cornerHeight: th * 0.32, transform: nil)
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let gradient = CGGradient(colorsSpace: space,
                                     colors: [rgb(0x7DD3FC, 0.34), rgb(0xE0F2FE, 0.14)] as CFArray, locations: [0, 1]) {
            context.saveGState()
            context.addPath(plate)
            context.clip()
            context.drawLinearGradient(gradient, start: CGPoint(x: bounds.minX, y: bounds.midY),
                                       end: CGPoint(x: bounds.maxX, y: bounds.midY), options: [])
            context.restoreGState()
        }
        context.addPath(CGPath(roundedRect: bounds.insetBy(dx: th * 0.04, dy: th * 0.04),
                               cornerWidth: th * 0.3, cornerHeight: th * 0.3, transform: nil))
        context.setStrokeColor(rgb(0xBAE6FD, 0.9))
        context.setLineWidth(max(1.2, th * 0.07))
        context.strokePath()
        context.setFillColor(CGColor(gray: 1, alpha: 0.9))
        for fraction in [0.08, 0.5, 0.92] {
            let y = fraction == 0.5 ? th * 0.18 : bounds.height - th * 0.18
            context.addPath(sparkle(center: CGPoint(x: bounds.width * fraction, y: y), radius: th * 0.2))
            context.fillPath()
        }
    }

    /// A four-point star (✦).
    private static func sparkle(center: CGPoint, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x, y: center.y + radius))
        path.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y),
                          control: CGPoint(x: center.x + radius * 0.2, y: center.y + radius * 0.2))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius),
                          control: CGPoint(x: center.x + radius * 0.2, y: center.y - radius * 0.2))
        path.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y),
                          control: CGPoint(x: center.x - radius * 0.2, y: center.y - radius * 0.2))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius),
                          control: CGPoint(x: center.x - radius * 0.2, y: center.y + radius * 0.2))
        path.closeSubpath()
        return path
    }
}

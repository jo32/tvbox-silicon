import SwiftUI
import TVCore

// MARK: Holiday decorations
// A holiday theme draws two things: ornaments scattered over every page background, drawn once and still, and a short
// fall of snow, confetti or sparks over Watch Now once a launch. Nothing keeps drawing after it (no idle animation).

/// A holiday theme's ornaments over a page background: a glow or two and scattered flakes, sparkles or diamonds,
/// faint enough to read over. Still; the same picture each time for a given size.
struct FestivalOrnaments: View {
    let style: FestivalFeed.Style
    let dark: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            var random = SeededRandom(seed: style.rawValue.stableHash)
            let palette = ColorTheme(style).palette
            let decor = palette.regions?.decorDark ?? ThemeRegions.standardDecor
            // Glows: soft light pooled in two corners.
            for glow in glows(decor) {
                let center = CGPoint(x: glow.x * size.width, y: glow.y * size.height)
                let radius = max(size.width, size.height) * glow.radius
                context.fill(Path(CGRect(origin: .zero, size: size)),
                             with: .radialGradient(Gradient(colors: [glow.color.opacity(dark ? 0.26 : 0.14), .clear]),
                                                   center: center, startRadius: 0, endRadius: radius))
            }
            let ink = ink(decor)
            let symbols = ink.map { color -> GraphicsContext.ResolvedImage in
                var image = context.resolve(Image(systemName: style == .christmas ? "snowflake" : "sparkle"))
                image.shading = .color(color)
                return image
            }
            let count = min(80, max(14, Int(size.width * size.height / 16_000)))
            for _ in 0..<count {
                let point = CGPoint(x: random.unit() * size.width, y: random.unit() * size.height)
                let tone = Int(random.unit() * Double(ink.count)) % ink.count
                context.opacity = (dark ? 0.08 : 0.14) + random.unit() * (dark ? 0.2 : 0.22)
                switch random.unit() {
                case ..<0.3:
                    let side = 9 + random.unit() * 16
                    context.draw(symbols[tone], in: CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side))
                case ..<0.45 where style == .springFestival:
                    // A diamond, as a 福 card hangs.
                    let side = 5 + random.unit() * 7
                    var diamond = context
                    diamond.translateBy(x: point.x, y: point.y)
                    diamond.rotate(by: .degrees(45))
                    diamond.fill(Path(CGRect(x: -side / 2, y: -side / 2, width: side, height: side)), with: .color(ink[tone]))
                default:
                    let radius = 1.2 + random.unit() * 2.4
                    context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                                 with: .color(ink[tone]))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glows(_ decor: [Color]) -> [(x: Double, y: Double, radius: Double, color: Color)] {
        switch style {
        case .christmas: [(1, 0, 0.55, decor[0]), (0, 1, 0.5, decor[2])]
        case .newYear: [(0.5, 0, 0.6, decor[0]), (1, 1, 0.5, decor[2])]
        case .springFestival: [(1, 0, 0.55, decor[1]), (0, 1, 0.5, decor[2])]
        }
    }

    /// The ornaments' colours: snow is white on dark pages and a winter blue on light ones; the others take the
    /// theme's golds and reds.
    private func ink(_ decor: [Color]) -> [Color] {
        switch style {
        case .christmas: dark ? [.white, Color(red: 0.86, green: 0.94, blue: 1)] : [Color(red: 0.45, green: 0.62, blue: 0.80), decor[0]]
        case .newYear: [decor[0], decor[1], decor[3]]
        case .springFestival: [decor[1], decor[0]]
        }
    }
}

extension View {
    /// Snow, confetti or sparks falling over the view for a few seconds when the holiday is first seen this launch.
    func festivalCelebration() -> some View { modifier(FestivalCelebration()) }
}

private struct FestivalCelebration: ViewModifier {
    @State private var festivals = Festivals.shared
    @State private var startedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .overlay {
                if let startedAt, let style = festivals.dressedStyle {
                    TimelineView(.animation) { timeline in
                        FestivalFall(style: style, time: timeline.date.timeIntervalSince(startedAt), outlined: scheme == .light)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                    // Ends the timeline when the last flake has fallen: nothing draws after.
                    .task {
                        try? await Task.sleep(for: .seconds(FestivalFall.duration))
                        self.startedAt = nil
                    }
                }
            }
            .task(id: festivals.current?.id) {
                guard !reduceMotion, let festival = festivals.current, festivals.celebrates(festival) else { return }
                // After the page has settled, so the first frames of the fall aren't spent laying it out.
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { startedAt = .now }
            }
    }
}

/// One frame of the fall, `time` seconds in: each piece drifts down at its own speed, swaying, and the whole fall fades
/// out over its last second.
private struct FestivalFall: View {
    static let duration: TimeInterval = 8
    let style: FestivalFeed.Style
    let time: TimeInterval
    /// On light pages white snow needs a faint edge to show.
    let outlined: Bool

    var body: some View {
        Canvas { context, size in
            let fade = min(1, max(0, (Self.duration - time) / 1.2))
            guard fade > 0 else { return }
            let colors = Self.colors(style)
            let symbols = colors.map { color -> GraphicsContext.ResolvedImage in
                var image = context.resolve(Image(systemName: style == .christmas ? "snowflake" : "sparkle"))
                image.shading = .color(color)
                return image
            }
            if outlined && style == .christmas { context.addFilter(.shadow(color: .black.opacity(0.28), radius: 1.2)) }
            for piece in Self.pieces[style] ?? [] {
                let t = time - piece.delay
                guard t > 0 else { continue }
                let y = -30 + t * piece.speed * (size.height + 60) / 5
                guard y < size.height + 30 else { continue }
                let x = piece.x * size.width + sin(t * piece.sway + piece.phase) * piece.drift
                let color = piece.tone % colors.count
                context.opacity = piece.alpha * fade
                switch piece.kind {
                case .dot:
                    context.fill(Path(ellipseIn: CGRect(x: x - piece.size / 2, y: y - piece.size / 2, width: piece.size, height: piece.size)),
                                 with: .color(colors[color]))
                case .symbol:
                    var turned = context
                    turned.translateBy(x: x, y: y)
                    turned.rotate(by: .radians(t * piece.spin))
                    let side = piece.size * 2.4
                    turned.draw(symbols[color], in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
                case .ribbon:
                    // Confetti turning over as it falls: narrower as it shows its edge.
                    var turned = context
                    turned.translateBy(x: x, y: y)
                    turned.rotate(by: .radians(t * piece.spin))
                    turned.scaleBy(x: max(0.15, abs(cos(t * piece.spin * 1.7 + piece.phase))), y: 1)
                    turned.fill(Path(CGRect(x: -piece.size * 0.5, y: -piece.size, width: piece.size, height: piece.size * 2)),
                                with: .color(colors[color]))
                }
            }
        }
    }

    private static func colors(_ style: FestivalFeed.Style) -> [Color] {
        let decor = ColorTheme(style).palette.regions?.decorDark ?? ThemeRegions.standardDecor
        switch style {
        case .christmas: return [.white, Color(red: 0.88, green: 0.95, blue: 1)]
        case .newYear: return decor
        case .springFestival: return [decor[0], decor[1], decor[1], decor[2]]
        }
    }

    private struct Piece {
        enum Kind { case dot, symbol, ribbon }
        var kind: Kind
        var x: Double, delay: Double, speed: Double, size: Double
        var sway: Double, phase: Double, drift: Double, spin: Double
        var alpha: Double, tone: Int
    }

    #if os(tvOS)
    private static let count = 110
    #elseif os(macOS)
    private static let count = 90
    #else
    private static let count = 70
    #endif

    /// Each holiday's pieces, made once: snow is mostly dots with some flakes; confetti is ribbons with sparkles.
    private static let pieces: [FestivalFeed.Style: [Piece]] = Dictionary(uniqueKeysWithValues: FestivalFeed.Style.allCases.map { style in
        var random = SeededRandom(seed: style.rawValue.stableHash &+ 7)
        let pieces = (0..<count).map { _ -> Piece in
            let roll = random.unit()
            let kind: Piece.Kind = style == .christmas ? (roll < 0.22 ? .symbol : .dot) : (roll < 0.2 ? .symbol : .ribbon)
            return Piece(kind: kind, x: random.unit(), delay: random.unit() * 3.2,
                         // Seconds to cross the screen: 3 to 5.5.
                         speed: 5 / (3 + random.unit() * 2.5),
                         size: kind == .dot ? 3 + random.unit() * 5 : 4 + random.unit() * 4,
                         sway: 0.8 + random.unit() * 1.6, phase: random.unit() * .pi * 2, drift: 8 + random.unit() * 22,
                         spin: (random.unit() - 0.5) * 4, alpha: 0.55 + random.unit() * 0.45, tone: Int(random.unit() * 8))
        }
        return (style, pieces)
    })
}

/// A repeatable sequence (SplitMix64), so the ornaments land in the same places every time a page draws.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    /// A number in 0..<1.
    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}

private extension String {
    /// The same number on every launch, unlike `hashValue`.
    var stableHash: UInt64 { unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1.value) } }
}

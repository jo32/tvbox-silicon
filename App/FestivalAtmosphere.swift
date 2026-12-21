import SwiftUI
import TVCore
#if os(iOS)
import CoreMotion
#endif

// MARK: The Holidays page's atmosphere
// The holiday's card is a little scene: a sky drawn on the GPU (aurora over snowy hills, fireworks over a city, gold
// veins and lantern light; FestivalAtmosphere.metal), the greeting in polished metal, snow or garlands along its top and
// ornaments hanging on strings. On the Holidays page it lives: wind gusts and eases, snow, glitter or embers drift over
// the page with it, the ornaments swing as pendulums, and on iPhone and iPad they hang toward the real ground as the
// device tilts and jolt when it moves. Tapping or flicking the card blows a gust. Elsewhere (Watch Now's row) the card
// is a still picture. The page's frames stop with Reduce Motion and while the app is in the background.

extension FestivalFeed.Style {
    /// The style's number in FestivalAtmosphere.metal.
    var shaderIndex: Float {
        switch self {
        case .christmas: 0
        case .newYear: 1
        case .springFestival: 2
        }
    }
}

/// What one frame of the card shows.
struct FestivalFrame {
    var time: Double
    /// Gravity across the screen, -1...1 (0 on a Mac or TV): the sky shifts with it.
    var tilt: CGPoint
    /// Each ornament's swing from hanging straight down, in radians, clockwise.
    var angles: [Double]
    /// Where the band of light on the lettering is (see `festivalFoil`).
    var light: Double

    /// The still card: fireworks mid-burst, ornaments at rest.
    static let still = FestivalFrame(time: 4.4, tilt: .zero, angles: [0.05, -0.04, 0.03, -0.05], light: 0.32)
}

/// The Holidays page's weather and swing, worked out frame by frame: a breeze that gusts and eases, how far it has
/// carried the snow, the device's tilt and jolts, and the ornaments' pendulums. Not observed: frames read it as they
/// draw, and `step(to:)` only moves it on for a later frame, so the page's several timelines can all call it.
@MainActor
final class FestivalMotion {
    private(set) var time: Double = 2
    /// How far the wind has carried the nearest snow and how far it has fallen, in points.
    private(set) var drift = CGPoint.zero
    /// Gravity across the screen, y down.
    private var gravity = CGPoint(x: 0, y: 1)
    /// The device's own acceleration across the screen, in g.
    private var jolt = CGPoint.zero
    private var wind: Double = 0
    private var gusting: Double = 0
    private var last: Date?
    private var pendulums = [2.9, 2.4, 2.7, 2.2].map { Pendulum(rate: $0) }
    /// Points a second the weather falls (embers rise).
    private let fall: Double

    init(style: FestivalFeed.Style) {
        switch style {
        case .christmas: fall = 55
        case .newYear: fall = 38
        case .springFestival: fall = -32
        }
    }

    var frame: FestivalFrame {
        FestivalFrame(time: time, tilt: CGPoint(x: gravity.x, y: 0), angles: pendulums.map { $0.angle },
                      light: -0.6 + (time / 5.5).truncatingRemainder(dividingBy: 1) * 2.4 + gravity.x * 0.35)
    }

    func step(to date: Date) {
        guard let last else { self.last = date; return }
        // Another timeline already drew this frame.
        guard date > last else { return }
        self.last = date
        // A long gap (a paused timeline) is taken as one short frame rather than a leap.
        let dt = min(1.0 / 20, date.timeIntervalSince(last))
        time += dt
        readSensors()
        let breeze = 10 + 26 * sin(time * 0.23) * sin(time * 0.071 + 1)
        gusting *= exp(-dt * 1.4)
        let previous = wind
        // Air has inertia: the wind leans toward the breeze, the gusts and the tilt rather than jumping to them.
        wind += (breeze + gusting + gravity.x * 160 - wind) * (1 - exp(-dt * 1.6))
        drift.x += wind * dt
        drift.y += fall * (0.4 + 0.6 * gravity.y) * dt
        let change = (wind - previous) / dt
        let level = hypot(gravity.x, gravity.y)
        // Lying flat there's no "down" across the screen to hang toward.
        let resting = level > 0.35 ? min(1.2, max(-1.2, atan2(gravity.x, gravity.y))) : 0
        for index in pendulums.indices {
            let turbulence = 0.04 * sin(time * (1.3 + 0.37 * Double(index)) + Double(index) * 2) * min(1.5, abs(wind) / 30)
            pendulums[index].step(dt: dt, resting: resting, pull: max(0.25, level),
                                  push: wind * 0.003 + change * 0.002 + turbulence - jolt.x * 1.6)
        }
    }

    /// A gust from a tap or flick, `strength` about -1...1 (negative blows left).
    func gust(_ strength: Double) {
        gusting += strength * 240
        for index in pendulums.indices { pendulums[index].velocity += strength * (1.3 + 0.35 * Double(index % 2)) }
    }

    #if os(iOS)
    private var sensors: CMMotionManager?
    private var orientation = UIInterfaceOrientation.portrait
    private var frames = 0

    func start() {
        if sensors == nil { sensors = CMMotionManager() }
        guard let sensors, sensors.isDeviceMotionAvailable, !sensors.isDeviceMotionActive else { return }
        sensors.deviceMotionUpdateInterval = 1.0 / 60
        sensors.startDeviceMotionUpdates()
        readOrientation()
    }

    func stop() { sensors?.stopDeviceMotionUpdates() }

    private func readSensors() {
        guard let motion = sensors?.deviceMotion else { return }
        frames += 1
        if frames % 60 == 0 { readOrientation() }
        let down = onScreen(motion.gravity.x, motion.gravity.y)
        gravity.x += (down.x - gravity.x) * 0.25
        gravity.y += (down.y - gravity.y) * 0.25
        jolt = onScreen(motion.userAcceleration.x, motion.userAcceleration.y)
    }

    private func readOrientation() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        if let scene { orientation = scene.effectiveGeometry.interfaceOrientation }
    }

    /// A device-axes vector (x right, y up the portrait screen) on the screen as it's turned, y down.
    private func onScreen(_ x: Double, _ y: Double) -> CGPoint {
        switch orientation {
        case .landscapeLeft: CGPoint(x: y, y: x)
        case .landscapeRight: CGPoint(x: -y, y: -x)
        case .portraitUpsideDown: CGPoint(x: -x, y: y)
        default: CGPoint(x: x, y: -y)
        }
    }
    #else
    func start() {}
    func stop() {}
    private func readSensors() {}
    #endif
}

/// An ornament on its string: it swings back toward `resting` (the way down) at its own rate, loses its swing to the
/// air over a few seconds and is pushed by the wind and the device's jolts.
private struct Pendulum {
    let rate: Double
    var angle = 0.0
    var velocity = 0.0

    mutating func step(dt: Double, resting: Double, pull: Double, push: Double) {
        let square = rate * rate
        let offset = angle - resting
        velocity += (-square * pull * sin(offset) - 1.1 * velocity + square * push * cos(offset)) * dt
        angle += velocity * dt
        if abs(angle) > 1.3 { angle = angle.sign == .minus ? -1.3 : 1.3; velocity = 0 }
    }
}

// MARK: The card's scenery

/// The card's sky with its trimmings and ornaments, as `frame` has them.
struct FestivalScenery: View {
    let style: FestivalFeed.Style
    let frame: FestivalFrame
    let ornaments: Int
    /// The width at the card's trailing end the ornaments hang in.
    let room: CGFloat
    /// The trimmings' scale, points per point of a 110 pt card; nil for the card's own height over 110.
    var unit: CGFloat?

    var body: some View {
        let time = Float(frame.time), index = style.shaderIndex, tilt = frame.tilt
        ZStack {
            Rectangle().visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.festivalSky(.float2(proxy.size), .float(time), .float(index), .float2(tilt)))
            }
            Canvas { context, size in
                FestivalTrimmings(style: style, size: size, scale: unit).draw(in: context, frame: frame, ornaments: ornaments, room: room)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The greeting in polished metal, with the band of light at `light`.
struct FestivalMetalText: View {
    let text: String
    let size: CGFloat
    let style: FestivalFeed.Style
    let light: Double

    var body: some View {
        let light = Float(light), index = style.shaderIndex
        Text(text)
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.festivalFoil(.float2(proxy.size), .float(light), .float(index)))
            }
            // Pressed into the card, with a warm glow around it.
            .shadow(color: .black.opacity(0.6), radius: 0.5, y: 1.2)
            .shadow(color: glow.opacity(0.4), radius: size * 0.35)
    }

    private var glow: Color {
        style == .newYear ? Color(red: 0.95, green: 0.85, blue: 1) : Color(red: 1, green: 0.75, blue: 0.3)
    }
}

/// The holiday's weather over (or under) the Holidays page: depth layers `layers` of `festivalWeather`.
struct FestivalWeather: View {
    let style: FestivalFeed.Style
    let motion: FestivalMotion
    let layers: ClosedRange<Int>
    let animates: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(paused: !animates)) { timeline in
            let _ = motion.step(to: timeline.date)
            let time = Float(motion.time), drift = motion.drift, index = style.shaderIndex
            let first = Float(layers.lowerBound), last = Float(layers.upperBound), dark: Float = scheme == .dark ? 1 : 0
            Rectangle().visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.festivalWeather(.float2(proxy.size), .float(time), .float2(drift), .float(first),
                                                                  .float(last), .float(index), .float(dark)))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws the card's trimmings along its top (snow with icicles at Christmas, swags of metal beads otherwise) and its
/// ornaments: Christmas baubles, New Year's beveled stars and mirror balls, Spring Festival lanterns. The light comes
/// from the top left whichever way an ornament swings.
private struct FestivalTrimmings {
    let style: FestivalFeed.Style
    let size: CGSize
    var scale: CGFloat?
    /// Points per point of a 110 pt card.
    var unit: CGFloat { scale ?? max(0.8, size.height / 110) }

    struct Finish {
        var light: Color, base: Color, dark: Color
        static let red = Finish(light: Color(red: 1, green: 0.6, blue: 0.55), base: Color(red: 0.82, green: 0.08, blue: 0.12), dark: Color(red: 0.28, green: 0, blue: 0.02))
        static let gold = Finish(light: Color(red: 1, green: 0.96, blue: 0.74), base: Color(red: 0.88, green: 0.64, blue: 0.2), dark: Color(red: 0.38, green: 0.22, blue: 0.02))
        static let silver = Finish(light: .white, base: Color(red: 0.66, green: 0.76, blue: 0.88), dark: Color(red: 0.14, green: 0.2, blue: 0.34))
        static let green = Finish(light: Color(red: 0.62, green: 1, blue: 0.76), base: Color(red: 0.1, green: 0.56, blue: 0.3), dark: Color(red: 0.02, green: 0.17, blue: 0.08))
        static let champagne = Finish(light: .white, base: Color(red: 0.9, green: 0.84, blue: 0.76), dark: Color(red: 0.36, green: 0.3, blue: 0.3))
        static let violet = Finish(light: Color(red: 0.92, green: 0.82, blue: 1), base: Color(red: 0.55, green: 0.35, blue: 0.9), dark: Color(red: 0.16, green: 0.06, blue: 0.32))
    }

    func draw(in context: GraphicsContext, frame: FestivalFrame, ornaments count: Int, room: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        let top = trimmings(in: context)
        let lengths: [CGFloat] = count > 3 ? [0.3, 0.5, 0.38, 0.56] : [0.32, 0.52, 0.4]
        let radius = 9.5 * unit
        for index in 0..<min(count, lengths.count, frame.angles.count) {
            let anchor = CGPoint(x: size.width - room + room * (CGFloat(index) + 0.5) / CGFloat(count), y: top)
            let angle = frame.angles[index]
            let direction = CGPoint(x: sin(angle), y: cos(angle))
            // As long as on a card of the trimmings' scale, however tall the picture (the Holidays page's hero).
            let length = min(size.height, 110 * unit) * lengths[index]
            let centre = CGPoint(x: anchor.x + direction.x * length, y: anchor.y + direction.y * length)
            let kind = kind(index)
            let hang = hangs(kind, radius: radius)
            var string = Path()
            string.move(to: anchor)
            string.addLine(to: CGPoint(x: anchor.x + direction.x * (length - hang), y: anchor.y + direction.y * (length - hang)))
            context.stroke(string, with: .color(Color(red: 0.95, green: 0.82, blue: 0.5).opacity(0.8)), lineWidth: max(0.6, 0.7 * unit))
            // The ornament turns with its string about its own centre.
            var turned = context
            turned.translateBy(x: centre.x, y: centre.y)
            turned.rotate(by: .radians(-angle))
            switch kind {
            case .bauble(let finish):
                cap(turned, at: -radius, radius: radius)
                Self.sphere(context, centre: centre, radius: radius, finish: finish)
            case .star:
                star(turned, radius: radius * 1.3)
            case .lantern:
                lantern(turned, glowIn: context, centre: centre, radius: radius)
            }
        }
    }

    private enum Kind { case bauble(Finish), star, lantern }

    private func kind(_ index: Int) -> Kind {
        switch style {
        case .christmas: .bauble([Finish.red, .gold, .silver, .green][index % 4])
        case .newYear: index % 2 == 0 ? .star : .bauble(index % 4 == 1 ? .champagne : .violet)
        case .springFestival: .lantern
        }
    }

    /// How far above its centre an ornament's string ends.
    private func hangs(_ kind: Kind, radius: CGFloat) -> CGFloat {
        switch kind {
        case .bauble: radius * 1.42
        case .star: radius * 1.3
        case .lantern: radius * 1.05
        }
    }

    /// The trimmings along the top; returns how far down the strings hang from.
    private func trimmings(in context: GraphicsContext) -> CGFloat {
        var random = SeededRandom(seed: 0xC0FFEE &+ UInt64(style.shaderIndex))
        switch style {
        case .christmas:
            let depth = 7 * unit
            var snow = Path()
            snow.move(to: CGPoint(x: -2, y: -2))
            snow.addLine(to: CGPoint(x: size.width + 2, y: -2))
            var x = size.width + 2
            snow.addLine(to: CGPoint(x: x, y: depth))
            while x > -2 {
                let next = x - (16 + random.unit() * 22) * unit
                snow.addQuadCurve(to: CGPoint(x: next, y: depth * (0.7 + random.unit() * 0.4)),
                                  control: CGPoint(x: (x + next) / 2, y: depth * (1.5 + random.unit() * 0.6)))
                x = next
            }
            snow.closeSubpath()
            var icicles = Path()
            var spot = 12 * unit
            while spot < size.width - 6 {
                if random.unit() < 0.55 {
                    let width = (2 + random.unit() * 2.5) * unit, length = (5 + random.unit() * 11) * unit
                    icicles.move(to: CGPoint(x: spot - width, y: depth * 0.9))
                    icicles.addQuadCurve(to: CGPoint(x: spot, y: depth + length), control: CGPoint(x: spot - width * 0.3, y: depth + length * 0.5))
                    icicles.addQuadCurve(to: CGPoint(x: spot + width, y: depth * 0.9), control: CGPoint(x: spot + width * 0.3, y: depth + length * 0.5))
                    icicles.closeSubpath()
                }
                spot += (14 + random.unit() * 26) * unit
            }
            context.fill(icicles, with: .linearGradient(Gradient(colors: [.white.opacity(0.95), Color(red: 0.72, green: 0.86, blue: 1).opacity(0.35)]),
                                                        startPoint: CGPoint(x: 0, y: depth), endPoint: CGPoint(x: 0, y: depth + 16 * unit)))
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: Color(red: 0.03, green: 0.08, blue: 0.22).opacity(0.55), radius: 3 * unit, y: 1.5 * unit))
                layer.fill(snow, with: .linearGradient(Gradient(colors: [.white, Color(red: 0.84, green: 0.91, blue: 1)]),
                                                       startPoint: .zero, endPoint: CGPoint(x: 0, y: depth * 2)))
            }
            return depth * 0.9
        case .newYear, .springFestival:
            let swags = max(2, Int((size.width / (150 * unit)).rounded()))
            let span = size.width / CGFloat(swags)
            let bead = 2.1 * unit
            for swag in 0..<swags {
                let start = CGPoint(x: CGFloat(swag) * span, y: -bead * 0.4)
                let end = CGPoint(x: CGFloat(swag + 1) * span, y: -bead * 0.4)
                let control = CGPoint(x: (start.x + end.x) / 2, y: 18 * unit)
                let beads = max(4, Int(span / (bead * 2.6)))
                for step in 0...beads {
                    let t = CGFloat(step) / CGFloat(beads), u = 1 - t
                    let point = CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                                        y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
                    let finish: Finish = style == .springFestival && step % 2 == 1 ? .red : (style == .newYear && step % 3 == 1 ? .champagne : .gold)
                    Self.sphere(context, centre: point, radius: bead, finish: finish)
                }
            }
            return 1
        }
    }

    /// A metal ball: lit from the top left, the room reflected low on it, a rim of light and a highlight.
    static func sphere(_ context: GraphicsContext, centre c: CGPoint, radius r: CGFloat, finish f: Finish) {
        let circle = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        context.fill(circle, with: .radialGradient(Gradient(stops: [.init(color: f.light, location: 0), .init(color: f.base, location: 0.42),
                                                                    .init(color: f.dark, location: 1)]),
                                                   center: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.4), startRadius: 0, endRadius: r * 1.55))
        context.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.72, y: c.y + r * 0.28, width: r * 1.44, height: r * 0.5)), with: .color(f.light.opacity(0.14)))
        context.stroke(circle, with: .linearGradient(Gradient(colors: [.clear, f.light.opacity(0.5)]), startPoint: CGPoint(x: c.x - r, y: c.y - r),
                                                     endPoint: CGPoint(x: c.x + r, y: c.y + r)), lineWidth: max(0.5, r * 0.08))
        context.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.6, y: c.y - r * 0.66, width: r * 0.5, height: r * 0.3)), with: .color(.white.opacity(0.85)))
    }

    /// A bauble's metal cap and loop, above `y` (its top) in the turned context.
    private func cap(_ context: GraphicsContext, at y: CGFloat, radius r: CGFloat) {
        let rect = CGRect(x: -r * 0.3, y: y - r * 0.3, width: r * 0.6, height: r * 0.38)
        context.fill(Path(roundedRect: rect, cornerRadius: r * 0.08),
                     with: .linearGradient(Gradient(colors: [Finish.gold.dark, Finish.gold.light, Finish.gold.base, Finish.gold.dark]),
                                           startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
        context.stroke(Path(ellipseIn: CGRect(x: -r * 0.12, y: y - r * 0.44, width: r * 0.24, height: r * 0.2)),
                       with: .color(Finish.gold.light), lineWidth: max(0.5, r * 0.06))
    }

    /// A five-pointed metal star, beveled: each point's two faces catch the light differently.
    private func star(_ context: GraphicsContext, radius: CGFloat) {
        let points = (0..<10).map { index -> CGPoint in
            let angle = -Double.pi / 2 + Double(index) * .pi / 5
            let reach = index % 2 == 0 ? radius : radius * 0.46
            return CGPoint(x: cos(angle) * reach, y: sin(angle) * reach)
        }
        for index in 0..<10 {
            var face = Path()
            face.move(to: .zero)
            face.addLine(to: points[index])
            face.addLine(to: points[(index + 1) % 10])
            face.closeSubpath()
            // Faces toward the top left are lit; their neighbours are in shade.
            let lit = index % 2 == 0 ? (index < 5 ? 1.0 : 0.82) : (index < 5 ? 0.62 : 0.45)
            context.fill(face, with: .color(Color(red: 0.55 + 0.45 * lit, green: 0.33 + 0.6 * lit, blue: 0.05 + 0.5 * lit * lit)))
        }
        var outline = Path()
        outline.addLines(points)
        outline.closeSubpath()
        context.stroke(outline, with: .color(Color(red: 0.45, green: 0.27, blue: 0.04)), lineWidth: max(0.5, radius * 0.04))
    }

    /// A red lantern, glowing, with gold caps, ribs and a tassel.
    private func lantern(_ context: GraphicsContext, glowIn page: GraphicsContext, centre: CGPoint, radius r: CGFloat) {
        page.fill(Path(ellipseIn: CGRect(x: centre.x - r * 2.6, y: centre.y - r * 2.6, width: r * 5.2, height: r * 5.2)),
                  with: .radialGradient(Gradient(colors: [Color(red: 1, green: 0.45, blue: 0.15).opacity(0.35), .clear]),
                                        center: centre, startRadius: 0, endRadius: r * 2.6))
        let width = r * 2.1, height = r * 1.75
        let body = Path(ellipseIn: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
        context.fill(body, with: .radialGradient(Gradient(stops: [.init(color: Color(red: 1, green: 0.66, blue: 0.28), location: 0),
                                                                  .init(color: Color(red: 0.93, green: 0.16, blue: 0.08), location: 0.55),
                                                                  .init(color: Color(red: 0.52, green: 0.02, blue: 0.03), location: 1)]),
                                                 center: CGPoint(x: 0, y: -height * 0.1), startRadius: 0, endRadius: width * 0.6))
        for share in [0.62, 0.24] {
            context.stroke(Path(ellipseIn: CGRect(x: -width * share / 2, y: -height / 2, width: width * share, height: height)),
                           with: .color(Color(red: 0.45, green: 0.02, blue: 0.02).opacity(0.45)), lineWidth: max(0.5, r * 0.06))
        }
        let gold = GraphicsContext.Shading.linearGradient(Gradient(colors: [Finish.gold.dark, Finish.gold.light, Finish.gold.base, Finish.gold.dark]),
                                                          startPoint: CGPoint(x: -width * 0.3, y: 0), endPoint: CGPoint(x: width * 0.3, y: 0))
        for y in [-height / 2 - r * 0.12, height / 2 - r * 0.12] {
            context.fill(Path(roundedRect: CGRect(x: -width * 0.3, y: y, width: width * 0.6, height: r * 0.26), cornerRadius: r * 0.06), with: gold)
        }
        var tassel = Path()
        for share in stride(from: -0.12, through: 0.12, by: 0.06) {
            tassel.move(to: CGPoint(x: width * share * 0.5, y: height / 2 + r * 0.14))
            tassel.addLine(to: CGPoint(x: width * share, y: height / 2 + r * 1.15))
        }
        context.stroke(tassel, with: .color(Color(red: 0.95, green: 0.2, blue: 0.1)), lineWidth: max(0.6, r * 0.08))
        context.fill(Path(ellipseIn: CGRect(x: -r * 0.12, y: height / 2 + r * 0.1, width: r * 0.24, height: r * 0.24)), with: .color(Finish.gold.base))
    }
}

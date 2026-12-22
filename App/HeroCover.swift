import SwiftUI
#if os(macOS)
import Metal
#endif

/// Whether this device can run the dot shaders. On an old Intel GPU (Iris Pro, MacBookPro11,4) the driver's
/// stitching reader aborts the app seconds after launch (#5551, #5553), so a Mac whose GPU is short of Metal 3
/// gets the classic loading style and plain backdrops instead. Other platforms keep the dots: no such report
/// there, and their GPUs are not this driver.
enum DotShaders {
    static let supported: Bool = {
        #if os(macOS)
        MTLCreateSystemDefaultDevice()?.supportsFamily(.metal3) ?? false
        #else
        true
        #endif
    }()
}

/// The wait for a hero's cover and its arrival, on Watch Now and Discover only. While the cover is on its way the hero
/// shows a grid of dots breathing in fBm noise; when the decoded cover comes, it comes in by Halftone grow: each dot takes
/// the cover's colour and swells until the dots touch, then the picture focuses in, settling from slightly enlarged, with
/// a shockwave whose push splits the colour where the picture moves.
///
/// Cheap by design: the noise is worked out once per dot on the CPU (a few hundred dots on a phone) and handed to
/// `heroDots` in HeroCover.metal, which only draws them, never noise per pixel. The reveal runs for `reveal` seconds;
/// after it the effect is off and the cover is drawn as it always was. Nothing ticks while the hero is scrolled away,
/// the app is in the background, or the cover failed (the dots then stop where they are and fade away).
enum HeroCoverLook {
    /// Dot spacing in points, and a dot's largest radius as a share of it.
    static let pitch: Float = 20
    static let dotSize: Float = 0.15
    /// Points per noise cell.
    static let noiseScale: Float = 180
    /// The breathing clock's speed.
    static let breathing: Double = 1
    static var reveal: TimeInterval {
        #if DEBUG
        // QA: a slower reveal to look at frame by frame (-qaHeroRevealSeconds <seconds>).
        let slow = UserDefaults.standard.double(forKey: "qaHeroRevealSeconds")
        if slow > 0 { return slow }
        #endif
        return 1.6
    }
    /// How enlarged the cover arrives.
    static let zoom: Float = 0.08
    /// How far red and blue are read beyond and short of where the picture moved.
    static let dispersion: Float = 0.30
    /// The shockwave's push, in points.
    static let bend: Float = 8
    static let dotGlow: Float = 0.40
    /// A cover that comes this soon after the wait began fades in as before: the dots would only flash.
    static let grace: TimeInterval = 0.3
    static let fadeIn: TimeInterval = 0.5

    /// cubic-bezier(0.16, 1, 0.3, 1): fast in, a long settle.
    static func ease(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        func curve(_ s: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - s
            return 3 * a * s * u * u + 3 * b * s * s * u + s * s * s
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if curve(mid, 0.16, 0.3) < x { low = mid } else { high = mid }
        }
        return curve((low + high) / 2, 1, 1)
    }
}

/// Dots over a box: one per `pitch`, centred in the box.
struct HeroDotGrid {
    let box: CGSize
    let pitch: Float
    let noiseScale: Float
    let cols: Int
    let rows: Int
    let originX: Float
    let originY: Float

    init(box: CGSize, pitch: Float = HeroCoverLook.pitch, noiseScale: Float = HeroCoverLook.noiseScale) {
        self.box = box
        self.pitch = pitch
        self.noiseScale = noiseScale
        let width = Float(max(box.width, 1)), height = Float(max(box.height, 1))
        // Only as many dots as fit with half a pitch to spare at each edge, so none is cut off by the box.
        let margin = pitch * 0.5
        cols = max(1, Int((width - 2 * margin) / pitch) + 1)
        rows = max(1, Int((height - 2 * margin) / pitch) + 1)
        originX = (width - Float(cols - 1) * pitch) / 2
        originY = (height - Float(rows - 1) * pitch) / 2
    }

    /// Each dot's level, 0 to 1, at breathing time `time`: smoothstep(low, high, fBm).
    func values(time: Float, low: Float = 0.28, high: Float = 0.74) -> [Float] {
        let inverse = 1 / noiseScale, z = time * 0.32, span = high - low
        var levels = [Float](repeating: 0, count: cols * rows)
        levels.withUnsafeMutableBufferPointer { buffer in
            var index = 0
            for row in 0..<rows {
                let y = (originY + Float(row) * pitch) * inverse
                for col in 0..<cols {
                    let x = (originX + Float(col) * pitch) * inverse
                    let s = min(max((HeroNoise.fbm(x, y, z) - low) / span, 0), 1)
                    buffer[index] = s * s * (3 - 2 * s)
                    index += 1
                }
            }
        }
        return levels
    }

    /// How far from a pixel the reveal reads the cover.
    var reach: CGSize {
        let halfDiagonal = Float(hypot(box.width, box.height) / 2)
        let reach = CGFloat(HeroCoverLook.zoom * halfDiagonal * (1 + HeroCoverLook.dispersion) + 4 * HeroCoverLook.bend + pitch)
        return CGSize(width: reach, height: reach)
    }

    /// `foot`: the dots fade at the box's foot, as a hero fades into the page.
    func dots(_ levels: [Float], pixel: Float, foot: Bool = true, dotSize: Float = HeroCoverLook.dotSize,
              glow: Float = HeroCoverLook.dotGlow) -> Shader {
        ShaderLibrary.heroDots(.float2(box), .float2(originX, originY), .float(pitch), .float(dotSize),
                               .float(glow), .float(pixel), .float(Float(cols)), .float(Float(rows)), .float(foot ? 1 : 0),
                               .floatArray(levels))
    }

    func reveal(_ levels: [Float], progress: Double, linear: Double, ground: Color, pixel: Float) -> Shader {
        ShaderLibrary.heroReveal(.float2(box), .float2(originX, originY), .float(pitch), .float(HeroCoverLook.dotSize),
                                 .float(pixel), .float(Float(cols)), .float(Float(rows)), .float(Float(progress)), .float(Float(linear)),
                                 .float(HeroCoverLook.zoom), .float(HeroCoverLook.bend), .float(HeroCoverLook.dispersion), .color(ground),
                                 .floatArray(levels))
    }

    func tile(_ levels: [Float], ink: Color, pixel: Float) -> Shader {
        ShaderLibrary.dotTile(.float2(box), .float2(originX, originY), .float(pitch), .float(pixel), .float(Float(cols)), .float(Float(rows)),
                              .color(ink), .floatArray(levels))
    }
}

/// The player's loading mark in place of a spinner: a small round field of dots breathing in the same fBm as the heroes'
/// wait, a little faster, so it always reads as busy. 30 frames a second and a few dozen dots: next to nothing.
struct BreathingDots: View {
    var size: CGFloat = 18
    /// The dots' colour; by default white in Dark Mode and near-black in light.
    var color: Color? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var clock = Date()

    var body: some View {
        if !DotShaders.supported {
            ProgressView().appControlSize(.small).frame(width: size, height: size).accessibilityHidden(true)
        } else {
            dots
        }
    }

    @ViewBuilder private var dots: some View {
        // About six dots across, and one noise cell to a little more than the mark, so it shows a patch or two at once.
        let grid = HeroDotGrid(box: CGSize(width: size, height: size), pitch: Float(size) / 5.5, noiseScale: Float(size) * 0.55)
        let ink = color ?? (colorScheme == .dark ? .white : Color(white: 0.1))
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let time = reduceMotion ? 0 : Float(context.date.timeIntervalSince(clock) * 2.2)
            Rectangle()
                .colorEffect(grid.tile(grid.values(time: time, low: 0.36, high: 0.64), ink: ink, pixel: Float(1 / max(displayScale, 1))))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Value noise in four octaves, each at twice the frequency and half the amplitude.
enum HeroNoise {
    static func fbm(_ x: Float, _ y: Float, _ z: Float) -> Float {
        var sum: Float = 0, amplitude: Float = 0.5, frequency: Float = 1
        for octave in 0..<4 {
            let shift = Float(octave) * 19.19
            sum += amplitude * value(x * frequency + shift, y * frequency - shift, z * frequency + shift)
            amplitude *= 0.5
            frequency *= 2
        }
        return sum / 0.9375
    }

    private static func value(_ x: Float, _ y: Float, _ z: Float) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down), fz = z.rounded(.down)
        let ix = Int32(fx), iy = Int32(fy), iz = Int32(fz)
        var tx = x - fx, ty = y - fy, tz = z - fz
        tx = tx * tx * (3 - 2 * tx); ty = ty * ty * (3 - 2 * ty); tz = tz * tz * (3 - 2 * tz)
        let a = lattice(ix, iy, iz) + (lattice(ix &+ 1, iy, iz) - lattice(ix, iy, iz)) * tx
        let b = lattice(ix, iy &+ 1, iz) + (lattice(ix &+ 1, iy &+ 1, iz) - lattice(ix, iy &+ 1, iz)) * tx
        let c = lattice(ix, iy, iz &+ 1) + (lattice(ix &+ 1, iy, iz &+ 1) - lattice(ix, iy, iz &+ 1)) * tx
        let d = lattice(ix, iy &+ 1, iz &+ 1) + (lattice(ix &+ 1, iy &+ 1, iz &+ 1) - lattice(ix, iy &+ 1, iz &+ 1)) * tx
        let near = a + (b - a) * ty, far = c + (d - c) * ty
        return near + (far - near) * tz
    }

    /// A steady random number, 0 to 1, for a lattice point.
    @inline(__always) static func lattice(_ x: Int32, _ y: Int32, _ z: Int32) -> Float {
        var h = UInt32(bitPattern: x &* 374_761_393) &+ UInt32(bitPattern: y &* 668_265_263) &+ UInt32(bitPattern: z &* 1_440_662_683)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Float(h & 0xFFFFFF) * (1 / Float(0xFFFFFF))
    }
}

/// A hero's cover with its wait and arrival. `cover` draws the picture as the backdrop always has; `box` is the hero's
/// box from the stage's top leading corner, which the dots fill; `drift` moves the dots with the page's scroll.
struct HeroCoverStage<Cover: View>: View {
    let paint: DiscoverPaint?
    var failed = false
    let box: CGSize
    /// False once the hero is scrolled away: the dots stop.
    var visible = true
    var drift: CGFloat = 0
    /// The empty hero's colour, under the dots until the picture focuses in.
    var ground = Color(white: 0.06)
    /// Off: just the cover, as before (the same backdrop on a title's page).
    var enabled = true
    /// Classic (`LoadingStyle`): the cover fades in as before the dots.
    @StoredSetting(LoadingStyle.key) private var style = LoadingStyle.dots.rawValue
    @ViewBuilder let cover: (DiscoverPaint) -> Cover

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @State private var clock = Date()
    @State private var waitStart: Date?
    @State private var dotsOpacity: Double = 0
    @State private var revealStart: Date?
    @State private var frozenAt: Date?

    private var revealDuration: TimeInterval { reduceMotion ? 0.2 : HeroCoverLook.reveal }
    private var ticking: Bool {
        // Nothing is drawn in the background: iOS ended the app there when a slow frame held up its last update.
        if scenePhase.hidesApp { return false }
        if revealStart != nil { return true }
        return paint == nil && dotsOpacity > 0 && !failed && visible && !reduceMotion && scenePhase == .active
    }

    var body: some View {
        if enabled && DotShaders.supported && style != LoadingStyle.classic.rawValue {
            stage
        } else if let paint {
            cover(paint)
        }
    }

    private var stage: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !ticking)) { context in
            frame(at: context.date)
        }
        .onAppear { if paint == nil { beginWait() } }
        .onChange(of: paint == nil) { _, missing in
            if missing { beginWait() } else { arrive() }
        }
        .onChange(of: failed, initial: true) { _, failed in
            frozenAt = failed ? (frozenAt ?? .now) : nil
            if failed, dotsOpacity > 0 { withAnimation(.easeOut(duration: 0.8)) { dotsOpacity = 0 } }
        }
        .task(id: waitStart) {
            guard let waitStart else { return }
            try? await Task.sleep(for: .seconds(max(0, HeroCoverLook.grace - Date().timeIntervalSince(waitStart))))
            guard !Task.isCancelled, paint == nil, !failed else { return }
            withAnimation(.easeOut(duration: HeroCoverLook.fadeIn)) { dotsOpacity = 1 }
        }
        .task(id: revealStart) {
            guard revealStart != nil else { return }
            try? await Task.sleep(for: .seconds(revealDuration))
            guard !Task.isCancelled else { return }
            revealStart = nil
            dotsOpacity = 0
        }
    }

    private func beginWait() {
        revealStart = nil
        if waitStart == nil || dotsOpacity == 0 { waitStart = .now }
    }

    /// A cover after a wait long enough for the dots comes in through them; one sooner just appears, as before.
    private func arrive() {
        if dotsOpacity > 0 { revealStart = .now }
        waitStart = nil
    }

    @ViewBuilder private func frame(at date: Date) -> some View {
        let grid = HeroDotGrid(box: box)
        let revealing = revealStart != nil
        let linear = revealStart.map { min(1, max(0, date.timeIntervalSince($0) / revealDuration)) } ?? 1
        let progress = HeroCoverLook.ease(linear)
        let showsDots = dotsOpacity > 0 && (paint == nil || revealing)
        let time = reduceMotion ? 0 : Float((frozenAt ?? date).timeIntervalSince(clock) * HeroCoverLook.breathing)
        let levels = showsDots ? grid.values(time: time) : []
        let pixel = Float(1 / max(displayScale, 1))
        ZStack(alignment: .topLeading) {
            if let paint {
                cover(paint)
                    .layerEffect(grid.reveal(levels, progress: progress, linear: linear, ground: ground, pixel: pixel), maxSampleOffset: grid.reach,
                                 isEnabled: revealing && !reduceMotion && !levels.isEmpty)
                    .opacity(revealing && reduceMotion ? linear : 1)
                    // After the dots, the reveal is the whole arrival: a fade the page adds on top dimmed the dots it
                    // swells, so the cover then comes in without one.
                    .transition(dotsOpacity > 0 ? .identity : .opacity)
                    .transaction { if dotsOpacity > 0 { $0.animation = nil } }
            }
            if showsDots {
                // The reveal draws the same dots in the cover's colours under these, which leave over its first moments.
                let leaving = revealing ? 1 - min(1, linear / 0.25) : 1
                Rectangle().frame(width: box.width, height: box.height)
                    .colorEffect(grid.dots(levels, pixel: pixel))
                    .opacity(dotsOpacity * leaving)
                    .offset(y: drift)
                    .allowsHitTesting(false)
            }
        }
    }
}

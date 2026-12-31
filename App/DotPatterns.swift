import SwiftUI
import TVCore

/// The player's loading animation (Settings › Playback › Loading Animation): nine patterns of breathing dots fill the
/// picture while a video gets ready, and the video then comes in through them by one of nine reveals. A pattern's level
/// is worked out once per dot on the CPU (`HeroDotGrid.levels`), never per pixel; `heroDots` in HeroCover.metal only
/// draws the dots, and `dotLeave` opens the waiting layer onto the video in the reveal's shape. The heroes on Watch Now
/// and Discover keep fBm breath with Halftone grow (HeroCover.swift).
enum DotPattern: String, CaseIterable, Identifiable, Sendable {
    case ripple, breath, helix, grain, spiral, smoke, plasma, lightBand, snowflakes

    static let key = "player.loadingPattern"
    static let standard = DotPattern.breath
    static var current: DotPattern { DotPattern(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? standard }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ripple: L10n.text("Ripple")
        case .breath: L10n.text("Breath")
        case .helix: L10n.text("Double Helix")
        case .grain: L10n.text("Grain")
        case .spiral: L10n.text("Spiral Arms")
        case .smoke: L10n.text("Smoke")
        case .plasma: L10n.text("Plasma")
        case .lightBand: L10n.text("Light Band")
        case .snowflakes: L10n.text("Snowflakes")
        }
    }

    /// The reveal that suits it.
    var reveal: DotReveal {
        switch self {
        case .ripple: .lens
        case .breath: .halftone
        case .helix: .unzip
        case .grain: .denoise
        case .spiral: .spiralWipe
        case .smoke: .dissolve
        case .plasma: .interference
        case .lightBand: .stream
        case .snowflakes: .cellBloom
        }
    }

    // Each pattern's own defaults from the design.
    var pitch: Float {
        switch self {
        case .helix: 18
        case .grain: 16
        case .snowflakes: 15
        default: 20
        }
    }
    var dotSize: Float {
        switch self {
        case .grain: 0.13
        case .snowflakes: 0.14
        default: 0.15
        }
    }
    var noiseScale: Float {
        switch self {
        case .smoke: 220
        case .plasma: 200
        default: 180
        }
    }
    var breathing: Double {
        switch self {
        case .ripple: 0.9
        case .helix, .lightBand: 1.1
        case .spiral, .smoke: 1.2
        default: 1
        }
    }
    var revealTime: TimeInterval {
        switch self {
        case .breath, .smoke, .ripple, .plasma: 1.6
        case .snowflakes, .grain: 1.8
        case .lightBand: 1.3
        case .spiral: 1.5
        case .helix: 1.4
        }
    }
}

/// How the video comes in through the dots.
enum DotReveal: String, CaseIterable, Identifiable, Sendable {
    case lens, halftone, unzip, denoise, spiralWipe, dissolve, interference, stream, cellBloom

    /// Empty: the pattern's own (`DotPattern.reveal`). Off: none, the video shows at once (`LoadingReveal`, #8659).
    static let key = LoadingReveal.key
    static func current(for pattern: DotPattern, choice: String) -> DotReveal { DotReveal(rawValue: choice) ?? pattern.reveal }
    static func current(for pattern: DotPattern) -> DotReveal {
        DotReveal(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? pattern.reveal
    }
    /// The saved choice, Off included.
    static func choice(_ stored: String?) -> LoadingReveal { LoadingReveal(stored: stored, known: allCases.map(\.rawValue)) }
    /// Off is chosen: the dots stay while the video gets ready, and the first frame takes their place at once.
    static var isOff: Bool { choice(UserDefaults.standard.string(forKey: key)).isOff }
    /// A saved choice's name in Settings.
    static func title(_ stored: String) -> String {
        switch choice(stored) {
        case .matchingPattern: L10n.text("Matching Pattern")
        case .off: L10n.text("Off")
        case .named(let name): DotReveal(rawValue: name)?.title ?? L10n.text("Matching Pattern")
        }
    }

    var id: String { rawValue }
    /// Its number in `dotLeave`.
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var title: String {
        switch self {
        case .lens: L10n.text("Lens")
        case .halftone: L10n.text("Halftone")
        case .unzip: L10n.text("Unzip")
        case .denoise: L10n.text("Denoise")
        case .spiralWipe: L10n.text("Spiral Wipe")
        case .dissolve: L10n.text("Dissolve")
        case .interference: L10n.text("Interference")
        case .stream: L10n.text("Stream")
        case .cellBloom: L10n.text("Cell Bloom")
        }
    }
}

/// The loading look across the app (Settings › Playback › Loading Animation › Style): the breathing dots, or Classic,
/// the spinners and plain fades from before them, for anyone who would rather not have the dots. Classic covers every
/// place the dots went: the player's wait and how it leaves, the watch page's player, the Mac's loading card and the
/// heroes' covers on Watch Now and Discover.
enum LoadingStyle: String, CaseIterable, Identifiable {
    case dots, classic
    static let key = "loadingStyle"
    var id: String { rawValue }
    /// Classic as chosen, or as forced where the dot shaders cannot run (`DotShaders`, #5551): every place
    /// the dots went already asks this, so the whole app falls back together. The stored choice is untouched.
    static var isClassic: Bool { !DotShaders.supported || UserDefaults.standard.string(forKey: key) == classic.rawValue }

    var title: String {
        switch self {
        case .dots: L10n.text("Dots")
        case .classic: L10n.text("Classic")
        }
    }
}

/// A pattern's numbers, the rows of the design's panel that the player can use: the pattern's own defaults, with
/// whatever was tuned in Settings › Playback › Loading Animation on top, saved per pattern as JSON under `key`
/// ({"breath": {"pitch": 22}}). Zoom, blur, edge bend and colour split don't apply: AVKit draws the video itself.
struct DotTuning: Equatable {
    /// The breathing clock's speed, 1 = 100 %.
    var breathing: Double
    /// Seconds.
    var revealTime: Double
    /// Dot spacing in the design's pixels (see `frameScale`).
    var pitch: Double
    /// A dot's largest radius as a share of the spacing.
    var dotSize: Double
    /// Design pixels per noise cell.
    var noiseScale: Double
    /// The halo round lit dots, 0 to 1.
    var dotGlow: Double

    static let key = "player.loadingTuning"

    /// The design's numbers are for a 600-pixel-wide frame, about 30 dots across; a picture of another width scales
    /// them, so a phone's player shows the design's density rather than fewer, bigger dots. Kept between 0.6 and 2.
    nonisolated static func frameScale(_ width: CGFloat) -> Double { min(max(Double(width) / 600, 0.6), 2) }

    enum Knob: String, CaseIterable, Identifiable {
        case breathing, revealTime, pitch, dotSize, noiseScale, dotGlow
        var id: String { rawValue }

        var title: String {
            switch self {
            case .breathing: L10n.text("Breathing")
            case .revealTime: L10n.text("Reveal Time")
            case .pitch: L10n.text("Dot Spacing")
            case .dotSize: L10n.text("Dot Size")
            case .noiseScale: L10n.text("Noise Scale")
            case .dotGlow: L10n.text("Dot Glow")
            }
        }

        /// The design's ranges.
        var range: ClosedRange<Double> {
            switch self {
            case .breathing: 0...3
            case .revealTime: 0.4...3
            case .pitch: 12...36
            case .dotSize: 0.05...0.3
            case .noiseScale: 80...360
            case .dotGlow: 0...1
            }
        }

        var step: Double {
            switch self {
            case .breathing, .dotGlow: 0.05
            case .revealTime: 0.05
            case .pitch: 1
            case .dotSize: 0.01
            case .noiseScale: 5
            }
        }

        func format(_ value: Double) -> String {
            switch self {
            case .breathing, .dotSize, .dotGlow: value.formatted(.percent.precision(.fractionLength(0)))
            case .revealTime: (value * 1000).formatted(.number.precision(.fractionLength(0)).grouping(.never)) + " ms"
            case .pitch, .noiseScale: value.formatted(.number.precision(.fractionLength(0))) + " px"
            }
        }

        fileprivate var path: WritableKeyPath<DotTuning, Double> {
            switch self {
            case .breathing: \.breathing
            case .revealTime: \.revealTime
            case .pitch: \.pitch
            case .dotSize: \.dotSize
            case .noiseScale: \.noiseScale
            case .dotGlow: \.dotGlow
            }
        }
    }

    subscript(knob: Knob) -> Double {
        get { self[keyPath: knob.path] }
        set { self[keyPath: knob.path] = min(max(newValue, knob.range.lowerBound), knob.range.upperBound) }
    }

    /// The design's defaults for `pattern`.
    static func standard(_ pattern: DotPattern) -> DotTuning {
        DotTuning(breathing: pattern.breathing, revealTime: pattern.revealTime, pitch: Double(pattern.pitch),
                  dotSize: Double(pattern.dotSize), noiseScale: Double(pattern.noiseScale), dotGlow: Double(HeroCoverLook.dotGlow))
    }

    static func current(_ pattern: DotPattern) -> DotTuning {
        saved(pattern, in: UserDefaults.standard.string(forKey: key) ?? "")
    }

    static func saved(_ pattern: DotPattern, in json: String) -> DotTuning {
        var tuning = standard(pattern)
        for (name, value) in table(json)[pattern.rawValue] ?? [:] {
            if let knob = Knob(rawValue: name) { tuning[knob] = value }
        }
        return tuning
    }

    /// `json` with `pattern`'s values set to `tuning` (only those off the defaults kept), or back to its defaults.
    static func storing(_ tuning: DotTuning?, for pattern: DotPattern, in json: String) -> String {
        var all = table(json)
        let standard = standard(pattern)
        var changed: [String: Double] = [:]
        if let tuning {
            for knob in Knob.allCases where abs(tuning[knob] - standard[knob]) > 0.0001 { changed[knob.rawValue] = tuning[knob] }
        }
        all[pattern.rawValue] = changed.isEmpty ? nil : changed
        guard !all.isEmpty, let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func table(_ json: String) -> [String: [String: Double]] {
        guard !json.isEmpty, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return [:] }
        return object as? [String: [String: Double]] ?? [:]
    }
}

extension HeroDotGrid {
    /// Each dot's level, 0 to 1, in `pattern` at breathing time `t` (seconds): the design's formulas, once per dot.
    func levels(_ pattern: DotPattern, time t: Float) -> [Float] {
        let width = Float(box.width), height = Float(box.height), cx = width / 2, cy = height / 2
        let inverse = 1 / noiseScale, z = t * 0.32
        // The helix's units: the design's box was 306 high.
        let unit = max(height, 1) / 306
        // Snowflakes: one flake to a square, one grain of snow to a smaller one.
        let flakeCell = max(0.27 * height, 11 * pitch), grainCell = 0.4 * flakeCell
        var levels = [Float](repeating: 0, count: cols * rows)
        levels.withUnsafeMutableBufferPointer { buffer in
            var index = 0
            for row in 0..<rows {
                let py = originY + Float(row) * pitch
                for col in 0..<cols {
                    let px = originX + Float(col) * pitch
                    let n = HeroNoise.fbm(px * inverse, py * inverse, z)
                    let v: Float
                    switch pattern {
                    case .breath:
                        v = Self.smoothstep(0.28, 0.74, n)
                    case .ripple:
                        let r = hypotf(px - cx, py - cy) * inverse
                        let wave = 0.5 + 0.5 * sinf(r * 5.2 * .pi / 2 - 2.6 * t)
                        v = Self.smoothstep(0.15, 0.85, Self.mix(n, wave, 0.6) * (0.55 + 0.6 * n))
                    case .helix:
                        v = max(Self.helix(px: px, py: py, cy: cy, unit: unit, pitch: pitch, t: t, col: col), 0.12 * n)
                    case .grain:
                        // Each dot eases from one random level to the next, about 2.5 times a second, on its own offset.
                        let offset = HeroNoise.lattice(Int32(col), Int32(row), 7)
                        let clock = t * 2.5 + offset * 9
                        let step = clock.rounded(.down), f = clock - step
                        let from = HeroNoise.lattice(Int32(col), Int32(row), Int32(step) &+ 11)
                        let to = HeroNoise.lattice(Int32(col), Int32(row), Int32(step) &+ 12)
                        v = Self.mix(Self.smoothstep(0.28, 0.74, n), from + (to - from) * f * f * (3 - 2 * f), 0.42)
                    case .spiral:
                        let dx = px - cx, dy = py - cy
                        let arms = 0.5 + 0.5 * sinf(3 * atan2f(dy, dx) + 5.5 * hypotf(dx, dy) * inverse - 2.2 * t)
                        v = Self.smoothstep(0.12, 0.85, Self.mix(n, arms, 0.55) * (0.6 + 0.5 * n))
                    case .smoke:
                        // The noise read at a point pushed far by more noise, all drifting one way, so it streams.
                        let qx = px * inverse, qy = py * inverse, driftX = 0.22 * t, driftY = -0.1 * t, slow = t * 0.05
                        let wx = HeroNoise.fbm(qx * 1.1 + driftX, qy * 1.1 + driftY, slow)
                        let wy = HeroNoise.fbm(qx * 1.1 + driftX + 5.2, qy * 1.1 + driftY + 5.2, slow)
                        v = Self.smoothstep(0.34, 0.7, HeroNoise.fbm(qx + 4 * (wx - 0.5) + 1.6 * driftX, qy + 4 * (wy - 0.5) + 1.6 * driftY, slow))
                    case .plasma:
                        let x = px * inverse, y = py * inverse, r = hypotf(px - cx, py - cy) * inverse
                        let sum = sinf(2.6 * x + 0.9 * t) + sinf(3.1 * y - 1.1 * t) + sinf(2.2 * (x + y) + 0.7 * t) + sinf(4.4 * r - 1.5 * t)
                        v = Self.smoothstep(0.2, 0.8, Self.mix(0.5 + 0.125 * sum, n, 0.35))
                    case .lightBand:
                        // A band sweeping diagonally across every 3.3 s over half-strength noise.
                        let along = (px / max(width, 1) + py / max(height, 1)) / 2
                        let phase = t / 3.3
                        let centre = -0.25 + 1.5 * (phase - phase.rounded(.down))
                        let band = expf(-powf((along - centre) / 0.15, 2))
                        v = min(1, max(band, 0.5 * Self.smoothstep(0.28, 0.74, n)))
                    case .snowflakes:
                        v = max(Self.snowflake(px: px, py: py, t: t, cell: flakeCell, pitch: pitch),
                                Self.snowGrain(px: px, py: py, t: t, cell: grainCell, pitch: pitch), 0.12 * n)
                    }
                    buffer[index] = v
                    index += 1
                }
            }
        }
        return levels
    }

    @inline(__always) private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let s = min(max((x - a) / (b - a), 0), 1)
        return s * s * (3 - 2 * s)
    }
    @inline(__always) private static func mix(_ a: Float, _ b: Float, _ k: Float) -> Float { a + (b - a) * k }

    /// Two strands lying across the box and turning, the nearer brighter, with base pairs on every second column. A
    /// strand is at least 0.6 of a dot apart thick, or most columns' dots miss it and it reads as scattered dots.
    private static func helix(px: Float, py: Float, cy: Float, unit: Float, pitch: Float, t: Float, col: Int) -> Float {
        let phase = px / (44 * unit) - 1.8 * t
        let reach = 72 * unit * sinf(phase), depth = cosf(phase)
        let width = max(10 * unit, 0.6 * pitch)
        let first = expf(-powf((py - (cy + reach)) / width, 2)) * (0.6 + 0.4 * depth)
        let second = expf(-powf((py - (cy - reach)) / width, 2)) * (0.6 - 0.4 * depth)
        var rung: Float = 0
        if col % 2 == 0, abs(py - cy) < abs(reach) - width * 0.5 { rung = 0.35 }
        return max(first, second, rung)
    }

    /// Six-armed flakes, each arm with a branch at half its length, turning slowly as they fall with a little sway. The
    /// angle is folded into a twelfth of a turn, so one arm and its branch make all six.
    private static func snowflake(px: Float, py: Float, t: Float, cell: Float, pitch: Float) -> Float {
        let y = py - 18 * t
        let ci = Int32((px / cell).rounded(.down)), cj = Int32((y / cell).rounded(.down))
        var best: Float = 0
        for dj: Int32 in -1...1 {
            for di: Int32 in -1...1 {
                let i = ci &+ di, j = cj &+ dj
                let h1 = HeroNoise.lattice(i, j, 21), h2 = HeroNoise.lattice(i, j, 22), h3 = HeroNoise.lattice(i, j, 23)
                let h4 = HeroNoise.lattice(i, j, 24), h5 = HeroNoise.lattice(i, j, 25)
                let fx = (Float(i) + 0.2 + 0.6 * h1) * cell + 6 * sinf(t * 0.7 + h3 * 6.283)
                let fy = (Float(j) + 0.2 + 0.6 * h2) * cell
                // At least four dots long, or a flake reads as a blob.
                let arm = max((0.37 + 0.13 * h4) * cell, 4 * pitch)
                let dx = px - fx, dy = y - fy
                let r = hypotf(dx, dy)
                if r > arm + pitch { continue }
                let turn = t * 0.25 * (h5 - 0.5) * 2 + h3 * 6.283
                var angle = atan2f(dy, dx) - turn
                let sixth = Float.pi / 3
                angle -= sixth * (angle / sixth).rounded(.down)
                if angle > sixth / 2 { angle = sixth - angle }
                let qx = r * cosf(angle), qy = r * sinf(angle)
                // The arm, from the centre along x.
                var d = qx < 0 ? r : (qx > arm ? hypotf(qx - arm, qy) : abs(qy))
                // Its branch, from half way out at 60°.
                let bx = qx - arm / 2, by = qy, along = bx * 0.5 + by * 0.866, branch = arm * 0.32
                let clamped = min(max(along, 0), branch)
                d = min(d, hypotf(bx - clamped * 0.5, by - clamped * 0.866))
                best = max(best, expf(-powf(d / (0.55 * pitch), 2)))
            }
        }
        return best
    }

    /// Single-dot snow behind the flakes, falling twice as fast, at 35 to 60% brightness.
    private static func snowGrain(px: Float, py: Float, t: Float, cell: Float, pitch: Float) -> Float {
        let y = py - 36 * t
        let ci = Int32((px / cell).rounded(.down)), cj = Int32((y / cell).rounded(.down))
        let gx = (Float(ci) + HeroNoise.lattice(ci, cj, 31)) * cell, gy = (Float(cj) + HeroNoise.lattice(ci, cj, 32)) * cell
        return hypotf(px - gx, y - gy) < pitch * 0.71 ? 0.35 + 0.25 * HeroNoise.lattice(ci, cj, 33) : 0
    }
}

/// A pattern's dots across any box: the player's picture while a video gets ready, and the previews in Settings.
/// `shrink` draws it as a miniature: laid out at the box's size divided by it and scaled down to fit, so a small
/// preview shows as much of the pattern as a player's picture does.
struct BreathingField: View {
    var pattern: DotPattern = .standard
    /// The pattern's numbers; by default as tuned in Settings.
    var tuning: DotTuning? = nil
    var shrink: CGFloat = 1
    /// Frames a second at most; the previews in Settings run nine at once.
    var rate: Double? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// The breathing clock: where it stood at `clock`, so a change of speed carries on from there instead of jumping.
    @State private var clock = Date()
    @State private var clockTime: Double = 0

    var body: some View {
        // Where the shaders cannot run the field is simply absent (the Settings previews go blank there too).
        if DotShaders.supported { field }
    }

    @ViewBuilder private var field: some View {
        let tuning = self.tuning ?? .current(pattern)
        GeometryReader { proxy in
            let box = CGSize(width: proxy.size.width / shrink, height: proxy.size.height / shrink)
            let scale = DotTuning.frameScale(box.width)
            let grid = HeroDotGrid(box: box, pitch: Float(tuning.pitch * scale), noiseScale: Float(tuning.noiseScale * scale))
            let pixel = Float(1 / max(displayScale * shrink, 0.1))
            TimelineView(.animation(minimumInterval: rate.map { 1 / $0 }, paused: reduceMotion)) { context in
                // A still pattern with Reduce Motion: a moment in, where every pattern has something to show.
                let time = reduceMotion ? 2.4 : Float(clockTime + context.date.timeIntervalSince(clock) * tuning.breathing)
                Rectangle()
                    .colorEffect(grid.dots(grid.levels(pattern, time: time), pixel: pixel, foot: false,
                                           dotSize: Float(tuning.dotSize), glow: Float(tuning.dotGlow)))
                    .frame(width: box.width, height: box.height)
                    .scaleEffect(shrink, anchor: .topLeading)
            }
        }
        .onChange(of: tuning.breathing) { old, _ in
            let now = Date()
            clockTime += now.timeIntervalSince(clock) * old
            clock = now
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The video coming in through the dots: the waiting layer opens in the reveal's shape, with a thin white line riding
/// its front, and for Halftone, Denoise and Cell Bloom a faint glow riding a ring across the part already open. AVKit
/// draws the video itself, so the zoom, softness and colour split of the heroes' reveal don't apply here. Driven by
/// `PlaybackWaitLayer`.
struct DotLeave: ViewModifier {
    let progress: Double
    let reveal: DotReveal
    let duration: TimeInterval
    let tuning: DotTuning

    func body(content: Content) -> some View {
        // The design's curve, as on the heroes: fast in, a long settle.
        let eased = Float(HeroCoverLook.ease(progress)), kind = Float(reveal.index)
        let seconds = Float(progress * duration), on = progress > 0 && DotShaders.supported
        let pitch = Float(tuning.pitch), noise = Float(tuning.noiseScale)
        return content.visualEffect { view, proxy in
            let frame = Float(DotTuning.frameScale(proxy.size.width))
            return view.layerEffect(ShaderLibrary.dotLeave(.float2(proxy.size), .float(eased), .float(kind), .float(seconds),
                                                           .float(pitch * frame), .float(noise * frame)),
                                    maxSampleOffset: .zero, isEnabled: on)
        }
    }

    static func seconds(_ pattern: DotPattern) -> TimeInterval {
        #if DEBUG
        // QA: a slow reveal to look at (-qaLeaveSeconds <seconds>).
        let slow = UserDefaults.standard.double(forKey: "qaLeaveSeconds")
        if slow > 0 { return slow }
        #endif
        return DotTuning.current(pattern).revealTime
    }
}

/// A player's wait, and the video coming in through it. The start's wait stays up after the first frame and opens by
/// `DotLeave` on its own clock, then goes; a stall's wait comes and goes with a fade. As a removal transition the
/// leaving wait was never drawn over the player's picture (iPhone simulator, 12-04), so it isn't one.
struct PlaybackWaitLayer<Start: View, Stall: View>: View {
    let waiting: PlaybackWaitContent?
    @ViewBuilder var start: (PlaybackWaitContent) -> Start
    @ViewBuilder var stall: (PlaybackWaitContent) -> Stall
    /// The start's wait, kept while it leaves.
    @State private var kept: PlaybackWaitContent?
    @State private var leftAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Classic, or the reveal turned off: the first frame takes the wait's place at once, as before the dots.
    private var leavesAtOnce: Bool { LoadingStyle.isClassic || DotReveal.isOff }

    var body: some View {
        let starting = waiting?.starting == true
        ZStack {
            // One place for the start's wait, up or leaving, so it is the same view throughout and its dots carry on.
            if let shown = starting ? waiting : leftAt == nil ? nil : kept {
                let pattern = DotPattern.current, duration = reduceMotion ? 0.25 : DotLeave.seconds(pattern)
                TimelineView(.animation(paused: leftAt == nil)) { context in
                    let progress = leftAt.map { leavesAtOnce ? 1 : min(1, context.date.timeIntervalSince($0) / duration) } ?? 0
                    // Classic never goes through the shader, which cannot draw its spinner.
                    if reduceMotion || leavesAtOnce {
                        start(shown).opacity(1 - progress).transaction { if leavesAtOnce { $0.animation = nil } }
                    } else {
                        start(shown).modifier(DotLeave(progress: progress, reveal: .current(for: pattern), duration: duration,
                                                    tuning: .current(pattern)))
                    }
                }
                .allowsHitTesting(leftAt == nil)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            if let waiting, !waiting.starting { stall(waiting).transition(.opacity) }
        }
        .onChange(of: starting, initial: true) { _, now in
            if now {
                kept = waiting
                leftAt = nil
            } else if kept != nil {
                // Also when it goes at once: hidden by `progress`, then taken away by the task. Taken away here, in the
                // update that ended the wait, it stayed on the screen over the playing video (#10621).
                leftAt = .now
            }
        }
        .task(id: leftAt) {
            guard leftAt != nil else { return }
            try? await Task.sleep(for: .seconds(leavesAtOnce ? 0.05 : reduceMotion ? 0.25 : DotLeave.seconds(.current)))
            guard !Task.isCancelled else { return }
            kept = nil
            leftAt = nil
        }
    }
}

/// Settings › Playback › Loading Animation: the nine patterns as live previews, each under its own reveal's name, and
/// the reveal, which follows the pattern unless one is chosen or it is turned off.
struct LoadingAnimationSettingsView: View {
    @StoredSetting(DotPattern.key) private var pattern = DotPattern.standard.rawValue
    @StoredSetting(DotReveal.key) private var reveal = ""
    @StoredSetting(DotTuning.key) private var tunings = ""
    @StoredSetting(LoadingStyle.key) private var style = LoadingStyle.dots.rawValue

    // Each preview is a miniature of a player's picture, about 300 points across.
    #if os(tvOS)
    private static let tile = CGSize(width: 250, height: 150)
    private static let shrink: CGFloat = 0.75
    #elseif os(macOS)
    private static let tile = CGSize(width: 150, height: 92)
    private static let shrink: CGFloat = 0.5
    #else
    private static let tile = CGSize(width: 100, height: 66)
    private static let shrink: CGFloat = 0.4
    #endif

    private var chosen: DotPattern { DotPattern(rawValue: pattern) ?? .standard }

    var body: some View {
        SettingsPage(title: L10n.text("Loading Animation"), symbol: "circle.dotted") {
            SettingsGroup(footer: L10n.text("Classic: the spinners from before, in the player and while covers load.")) {
                #if os(tvOS)
                TVSettingsAction(title: L10n.text("Style"), value: (LoadingStyle(rawValue: style) ?? .dots).title) {
                    style = style == LoadingStyle.classic.rawValue ? LoadingStyle.dots.rawValue : LoadingStyle.classic.rawValue
                }
                #else
                Picker(selection: $style) {
                    ForEach(LoadingStyle.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    FormLabel(symbol: "circle.dotted", tint: .indigo, title: L10n.text("Style"))
                }
                .accessibilityIdentifier("settings.loadingStyle")
                #endif
            }
            if style != LoadingStyle.classic.rawValue {
                SettingsGroup(title: L10n.text("Pattern"), footer: L10n.text("Shown in the player while a video gets ready. The video then comes in through the dots.")) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tile.width), spacing: 12)], spacing: 14) {
                        ForEach(DotPattern.allCases) { item in
                            Button {
                                pattern = item.rawValue
                            } label: {
                                tile(item)
                            }
                            #if os(tvOS)
                            .buttonStyle(.card)
                            #else
                            .buttonStyle(.plain)
                            #endif
                            .accessibilityLabel(item.title)
                            .accessibilityAddTraits(item == chosen ? .isSelected : [])
                            .accessibilityIdentifier("settings.loadingPattern.\(item.rawValue)")
                        }
                    }
                    .padding(.vertical, 8)
                }
                SettingsGroup(title: L10n.text("Reveal"), footer: L10n.text("How the video comes in. Matching Pattern uses the one named under each pattern. Off shows the video at once, with no reveal.")) {
                    #if os(tvOS)
                    TVSettingsAction(title: L10n.text("Reveal"), value: revealTitle) {
                        reveal = LoadingReveal.next(after: reveal, known: DotReveal.allCases.map(\.rawValue))
                    }
                    #else
                    Picker(selection: $reveal) {
                        Text(L10n.text("Matching Pattern")).tag("")
                        ForEach(DotReveal.allCases) { Text($0.title).tag($0.rawValue) }
                        Text(L10n.text("Off")).tag(LoadingReveal.offValue)
                    } label: {
                        FormLabel(symbol: "sparkles", tint: .indigo, title: L10n.text("Reveal"))
                    }
                    .accessibilityIdentifier("settings.loadingReveal")
                    #endif
                }
                SettingsGroup(title: chosen.title + " · " + revealInUse,
                              footer: L10n.text("Each pattern keeps its own values.")) {
                    // With the reveal off there is nothing to time.
                    ForEach(DotTuning.Knob.allCases.filter { !revealOff || $0 != .revealTime }) { knob in
                        #if os(tvOS)
                        TVSettingsLink(title: knob.title, value: knob.format(value(knob).wrappedValue)) {
                            TVSubtitleValuePage(title: knob.title, value: value(knob), range: knob.range, step: knob.step,
                                                standard: DotTuning.standard(chosen)[knob], format: knob.format)
                        }
                        #else
                        SubtitleAdjustmentRow(title: knob.title, value: value(knob), range: knob.range, step: knob.step,
                                              standard: DotTuning.standard(chosen)[knob],
                                              identifier: "settings.loadingTuning.\(knob.rawValue)", format: knob.format)
                        #endif
                    }
                    if DotTuning.saved(chosen, in: tunings) != DotTuning.standard(chosen) {
                        #if os(tvOS)
                        TVSettingsAction(title: L10n.text("Reset")) { tunings = DotTuning.storing(nil, for: chosen, in: tunings) }
                        #else
                        Button(L10n.text("Reset")) { tunings = DotTuning.storing(nil, for: chosen, in: tunings) }
                            .accessibilityIdentifier("settings.loadingTuning.reset")
                        #endif
                    }
                }
            }
        }
    }

    /// One of the chosen pattern's numbers, saved as it moves.
    private func value(_ knob: DotTuning.Knob) -> Binding<Double> {
        Binding(get: { DotTuning.saved(chosen, in: tunings)[knob] }, set: { value in
            var tuning = DotTuning.saved(chosen, in: tunings)
            tuning[knob] = value
            tunings = DotTuning.storing(tuning, for: chosen, in: tunings)
        })
    }

    private var revealTitle: String { DotReveal.title(reveal) }
    private var revealOff: Bool { DotReveal.choice(reveal).isOff }
    /// The reveal the chosen pattern gets: its own, the one picked, or Off.
    private var revealInUse: String { revealOff ? L10n.text("Off") : DotReveal.current(for: chosen, choice: reveal).title }

    private func tile(_ item: DotPattern) -> some View {
        let selected = item == chosen
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            ZStack {
                shape.fill(Color(red: 0.055, green: 0.055, blue: 0.06))
                // Inset from the rounded corners, which would cut the corner dots.
                BreathingField(pattern: item, tuning: DotTuning.saved(item, in: tunings), shrink: Self.shrink, rate: 30).padding(5)
            }
            .frame(height: Self.tile.height)
            .overlay {
                shape.strokeBorder(selected ? Color.white.opacity(0.9) : Color.white.opacity(0.08), lineWidth: selected ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .white).padding(6)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(item.reveal.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(minWidth: Self.tile.width)
        .contentShape(Rectangle())
    }
}

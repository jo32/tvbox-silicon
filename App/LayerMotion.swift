import SwiftUI
import QuartzCore

// Decoration that keeps moving on a page nobody touches: the shimmer of placeholders, the drifting glows, Now Playing's
// turning cover. As a SwiftUI animation each of these laid its view out again on every frame for as long as the page was
// open. Here the layers are set up once and the system's render server moves them, so a still page costs the app nothing.

#if os(macOS)
typealias LayerMotionPlatformView = NSView
#else
typealias LayerMotionPlatformView = UIView
#endif

/// Holds layers that Core Animation moves. A subclass places them for a size and gives them their animations in `arrange`.
class LayerMotionView: LayerMotionPlatformView {
    /// The layers' parent, y down on every platform; the view's own layer belongs to the system.
    let stage = CALayer()
    private var arranged: CGSize?

    init() {
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        stage.isGeometryFlipped = true
        layer?.addSublayer(stage)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(stage)
        #endif
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Places the layers and starts them. Called for a new size, and again in a new window: layers out of a window lose
    /// their animations.
    func arrange(_ size: CGSize) {}

    final func rearrange() {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        arranged = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.frame = bounds
        arrange(bounds.size)
        CATransaction.commit()
    }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); if arranged != bounds.size { rearrange() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); rearrange() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); if arranged != bounds.size { rearrange() } }
    override func didMoveToWindow() { super.didMoveToWindow(); rearrange() }
    #endif

    /// Over and over until the view goes, the app's time in the background included.
    static func endless(_ keyPath: String, from: Any, to: Any, duration: TimeInterval, timing: CAMediaTimingFunction? = nil,
                        reverses: Bool = false) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.autoreverses = reverses
        animation.timingFunction = timing ?? CAMediaTimingFunction(name: .linear)
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }

    static func point(_ x: CGFloat, _ y: CGFloat) -> NSValue {
        #if os(macOS)
        NSValue(point: CGPoint(x: x, y: y))
        #else
        NSValue(cgPoint: CGPoint(x: x, y: y))
        #endif
    }
}

// MARK: Shimmer

/// The band of light sweeping across a placeholder.
struct ShimmerBand {
    fileprivate final class Band: LayerMotionView {
        private static let period = 1.35
        private let gradient = CAGradientLayer()

        override init() {
            super.init()
            gradient.colors = [0, 0.2, 0].map { CGColor(gray: 1, alpha: $0) }
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            stage.masksToBounds = true
            stage.addSublayer(gradient)
        }

        override func arrange(_ size: CGSize) {
            let width = size.width * 0.6
            gradient.frame = CGRect(x: -width, y: 0, width: width, height: size.height)
            let sweep = Self.endless("position.x", from: -width / 2, to: size.width + width / 2, duration: Self.period)
            // Every placeholder sweeps in step, whenever it appeared.
            sweep.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
            gradient.add(sweep, forKey: "sweep")
        }
    }
}

// MARK: Drifting light

/// Soft ellipses of light that drift between two places and back.
struct DriftingGlows: Equatable {
    struct Glow: Equatable {
        /// From the middle to the edge.
        let colors: [Color.Resolved]
        var locations: [Double]?
        let size: CGSize
        /// Its middle, from the view's top left corner.
        let from: CGPoint, to: CGPoint
    }
    let glows: [Glow]
    /// One way, in seconds.
    let duration: TimeInterval
    /// The curve's control points.
    let curve: [Float]
    /// Reduce Motion: they stay at `from`.
    let still: Bool

    fileprivate final class Lights: LayerMotionView {
        private var look: DriftingGlows?

        func show(_ look: DriftingGlows) {
            guard look != self.look else { return }
            self.look = look
            rearrange()
        }

        override func arrange(_ size: CGSize) {
            guard let look else { return }
            stage.sublayers?.forEach { $0.removeFromSuperlayer() }
            for glow in look.glows {
                let layer = CAGradientLayer()
                layer.type = .radial
                layer.startPoint = CGPoint(x: 0.5, y: 0.5)
                layer.endPoint = CGPoint(x: 1, y: 1)
                layer.colors = glow.colors.map(\.cgColor)
                layer.locations = glow.locations?.map { NSNumber(value: $0) }
                layer.bounds = CGRect(origin: .zero, size: glow.size)
                layer.position = glow.from
                stage.addSublayer(layer)
                guard !look.still else { continue }
                let curve = CAMediaTimingFunction(controlPoints: look.curve[0], look.curve[1], look.curve[2], look.curve[3])
                layer.add(Self.endless("position", from: Self.point(glow.from.x, glow.from.y), to: Self.point(glow.to.x, glow.to.y),
                                       duration: look.duration, timing: curve, reverses: true), forKey: "drift")
            }
        }
    }
}

// MARK: Turning cover

#if os(iOS)
/// Now Playing's cover, blurred, in two layers turning slowly against each other. Paused, they hold where they are.
struct TurningCover: UIViewRepresentable {
    /// The cover already blurred, with the margin the blur spread into (`MusicArtworkBackdrop.blurred`).
    let image: CGImage
    /// The picture's side over the cover's, for that margin.
    let spread: CGFloat
    let turns: Bool

    func makeUIView(context: Context) -> Discs { Discs(image: image, spread: spread) }
    func updateUIView(_ view: Discs, context: Context) { view.turns = turns }

    final class Discs: LayerMotionView {
        /// One turn of the first layer, in seconds; the second goes 1.3 times as fast.
        private static let period: Double = 80
        private let front = CALayer(), back = CALayer()
        private let spread: CGFloat

        init(image: CGImage, spread: CGFloat) {
            self.spread = spread
            super.init()
            for layer in [front, back] {
                layer.contents = image
                stage.addSublayer(layer)
            }
            back.opacity = 0.85
            stage.speed = 0
            stage.timeOffset = 1
        }

        var turns = false {
            didSet {
                guard turns != oldValue else { return }
                // Stops the layers' own clock, and starts it from the same moment.
                if turns {
                    let held = stage.timeOffset
                    stage.speed = 1; stage.timeOffset = 0; stage.beginTime = 0
                    stage.beginTime = stage.convertTime(CACurrentMediaTime(), from: nil) - held
                } else {
                    let now = stage.convertTime(CACurrentMediaTime(), from: nil)
                    stage.speed = 0
                    stage.timeOffset = now
                }
            }
        }

        override func arrange(_ size: CGSize) {
            let side = max(size.width, size.height) * 1.25, middle = CGPoint(x: size.width / 2, y: size.height / 2)
            place(front, side: side, at: CGPoint(x: middle.x - side * 0.18, y: middle.y - side * 0.22), from: 0, by: 2 * .pi, over: Self.period)
            place(back, side: side * 0.85, at: CGPoint(x: middle.x + side * 0.22, y: middle.y + side * 0.24), from: .pi, by: -2 * .pi,
                  over: Self.period / 1.3)
        }

        private func place(_ layer: CALayer, side: CGFloat, at position: CGPoint, from start: CGFloat, by turn: CGFloat, over duration: TimeInterval) {
            layer.bounds = CGRect(x: 0, y: 0, width: side * spread, height: side * spread)
            layer.position = position
            let animation = Self.endless("transform.rotation.z", from: start, to: start + turn, duration: duration)
            // On the stage's clock: the default start would be the moment it is added, on a clock that may stand still.
            animation.beginTime = 0.001
            layer.add(animation, forKey: "turn")
        }
    }
}
#endif

// MARK: Playing mark

/// The waveform beside what is playing, its six bars lighting one after another like the symbol's own variable colour
/// effect. That effect drew on the app's main thread on every frame, in SwiftUI and in the system's image views alike,
/// even with the row under a full-screen player.
struct PlayingWaveform {
    let size: CGFloat
    var weight: Font.Weight = .regular
    let color: Color

    fileprivate struct Look: Equatable {
        let size: CGFloat, weight: Font.Weight, color: Color.Resolved
    }
    fileprivate func look(in environment: EnvironmentValues) -> Look {
        Look(size: size, weight: weight, color: color.resolve(in: environment))
    }

    fileprivate final class Bars: LayerMotionView {
        // The symbol effect's own timing, measured from a 60 fps recording.
        private static let count = 6, period = 5.0 / 3, step = 0.125, rise = 0.1, fall = 0.6, dim: Float = 0.294
        private var look: Look?
        private(set) var pictureSize = CGSize.zero
        /// Where each bar's piece of the symbol begins and the last one ends, from 0 to 1 across it.
        private var cuts: [Double] = []
        private let bars = (0..<count).map { _ in CALayer() }

        override init() {
            super.init()
            for bar in bars {
                bar.opacity = Self.dim
                stage.addSublayer(bar)
            }
        }

        func show(_ look: Look) {
            guard look != self.look else { return }
            self.look = look
            guard let (picture, size) = Self.picture(look) else { return }
            pictureSize = size
            cuts = Self.cuts(picture)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in bars { bar.contents = picture }
            CATransaction.commit()
            rearrange()
        }

        override func arrange(_ size: CGSize) {
            guard cuts.count == Self.count + 1 else { return }
            let left = (size.width - pictureSize.width) / 2, top = (size.height - pictureSize.height) / 2, now = CACurrentMediaTime()
            for (index, bar) in bars.enumerated() {
                let start = cuts[index], width = cuts[index + 1] - start
                bar.contentsRect = CGRect(x: start, y: 0, width: width, height: 1)
                bar.frame = CGRect(x: left + pictureSize.width * start, y: top, width: pictureSize.width * width, height: pictureSize.height)
                let light = CAKeyframeAnimation(keyPath: "opacity")
                light.values = [Self.dim, 1, Self.dim, Self.dim]
                light.keyTimes = [0, Self.rise / Self.period, (Self.rise + Self.fall) / Self.period, 1].map { NSNumber(value: $0) }
                light.timingFunctions = [.linear, .easeInEaseOut, .linear].map { CAMediaTimingFunction(name: $0) }
                light.duration = Self.period
                light.repeatCount = .infinity
                light.isRemovedOnCompletion = false
                // On the clock, so every waveform on the page is in step.
                light.timeOffset = (now + Self.period - Self.step * Double(index)).truncatingRemainder(dividingBy: Self.period)
                bar.add(light, forKey: "light")
            }
        }

        /// The middles of the gaps between the bars: the symbol's bars are not in equal sixths of it at every size and weight.
        private static func cuts(_ picture: CGImage) -> [Double] {
            let width = picture.width, height = picture.height
            var alpha = [UInt8](repeating: 0, count: width * height)
            alpha.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)?
                    .draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            // The middle row crosses every bar.
            let inked = (0..<width).map { alpha[height / 2 * width + $0] > 40 }
            let starts = (0..<width).filter { inked[$0] && ($0 == 0 || !inked[$0 - 1]) }
            let ends = (0..<width).filter { inked[$0] && ($0 == width - 1 || !inked[$0 + 1]) }.map { $0 + 1 }
            guard starts.count == count else { return (0...count).map { Double($0) / Double(count) } }
            return [0] + (1..<count).map { Double(ends[$0 - 1] + starts[$0]) / 2 / Double(width) } + [1]
        }

        private static func picture(_ look: Look) -> (CGImage, CGSize)? {
            #if os(macOS)
            guard let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: look.size, weight: look.weight == .bold ? .bold : look.weight == .semibold ? .semibold : .regular)) else { return nil }
            let size = symbol.size, scale = 3.0
            guard let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let whole = CGRect(x: 0, y: 0, width: context.width, height: context.height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            symbol.draw(in: whole)
            NSGraphicsContext.restoreGraphicsState()
            context.setBlendMode(.sourceIn)
            context.setFillColor(look.color.cgColor)
            context.fill(whole)
            return context.makeImage().map { ($0, size) }
            #else
            guard let symbol = UIImage(systemName: "waveform", withConfiguration: UIImage.SymbolConfiguration(pointSize: look.size, weight: look.weight == .bold ? .bold : look.weight == .semibold ? .semibold : .regular))?
                .withTintColor(UIColor(cgColor: look.color.cgColor), renderingMode: .alwaysOriginal) else { return nil }
            return UIGraphicsImageRenderer(size: symbol.size).image { _ in symbol.draw(at: .zero) }.cgImage.map { ($0, symbol.size) }
            #endif
        }
    }
}

#if os(macOS)
extension ShimmerBand: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerMotionView { Band() }
    func updateNSView(_ view: LayerMotionView, context: Context) {}
}
extension DriftingGlows: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerMotionView { Lights() }
    func updateNSView(_ view: LayerMotionView, context: Context) { (view as? Lights)?.show(self) }
}
extension PlayingWaveform: NSViewRepresentable {
    func makeNSView(context: Context) -> LayerMotionView {
        let view = Bars()
        view.show(look(in: context.environment))
        return view
    }
    func updateNSView(_ view: LayerMotionView, context: Context) { (view as? Bars)?.show(look(in: context.environment)) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerMotionView, context: Context) -> CGSize? { (nsView as? Bars)?.pictureSize }
}
#else
extension ShimmerBand: UIViewRepresentable {
    func makeUIView(context: Context) -> LayerMotionView { Band() }
    func updateUIView(_ view: LayerMotionView, context: Context) {}
}
extension DriftingGlows: UIViewRepresentable {
    func makeUIView(context: Context) -> LayerMotionView { Lights() }
    func updateUIView(_ view: LayerMotionView, context: Context) { (view as? Lights)?.show(self) }
}
extension PlayingWaveform: UIViewRepresentable {
    func makeUIView(context: Context) -> LayerMotionView {
        let view = Bars()
        view.show(look(in: context.environment))
        return view
    }
    func updateUIView(_ view: LayerMotionView, context: Context) { (view as? Bars)?.show(look(in: context.environment)) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LayerMotionView, context: Context) -> CGSize? { (uiView as? Bars)?.pictureSize }
}
#endif

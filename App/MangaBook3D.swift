import QuartzCore
import SwiftUI
import TVCore
#if canImport(UIKit)
import UIKit
#endif

// A comic as a book in space: its cover, a spine and back in the cover's colours, and the edges of its pages. Core
// Animation layers in real perspective, turned by the render server, so a book swaying on a still page costs the app no
// frames of its own.

/// The colours a cover gives what is around it.
struct MangaTint: Equatable {
    var red: Double, green: Double, blue: Double
    static let plain = MangaTint(red: 0.45, green: 0.5, blue: 0.58)

    /// The cover's liveliest colour, by how much of it there is: an average of a colourful cover is mud.
    init(_ image: CGImage) {
        let side = 12
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { self = .plain; return }
        var total = 0.0, r = 0.0, g = 0.0, b = 0.0
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[at]) / 255, green = Double(pixels[at + 1]) / 255, blue = Double(pixels[at + 2]) / 255
            let high = max(red, green, blue), low = min(red, green, blue)
            let weight = 0.04 + (high - low) * (high - low) * 3
            total += weight; r += red * weight; g += green * weight; b += blue * weight
        }
        red = r / total; green = g / total; blue = b / total
    }
    /// The colour most of a picture is in, lively ones first; paper white and ink black don't count.
    static func main(_ image: CGImage) -> MangaTint {
        let wide = 24, high = 36
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
            return true
        }
        var bins: [Int: (weight: Double, r: Double, g: Double, b: Double)] = [:]
        for at in stride(from: 0, to: drawn ? pixels.count : 0, by: 4) {
            let r = Double(pixels[at]) / 255, g = Double(pixels[at + 1]) / 255, b = Double(pixels[at + 2]) / 255
            let top = max(r, g, b), low = min(r, g, b)
            guard top > 0.08, low < 0.86 else { continue }
            let weight = 0.08 + (top - low) / top * (0.4 + top) * 1.9
            var bin = bins[Int(r * 4.99) * 25 + Int(g * 4.99) * 5 + Int(b * 4.99)] ?? (0, 0, 0, 0)
            bin.weight += weight; bin.r += r * weight; bin.g += g * weight; bin.b += b * weight
            bins[Int(r * 4.99) * 25 + Int(g * 4.99) * 5 + Int(b * 4.99)] = bin
        }
        guard let most = bins.values.max(by: { $0.weight < $1.weight }) else { return MangaTint(image) }
        return MangaTint(red: most.r / most.weight, green: most.g / most.weight, blue: most.b / most.weight)
    }
    /// A whole page of it, deep enough for white words in the dark and pale enough for black ones in the light.
    func scene(_ scheme: ColorScheme) -> Color {
        let own = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        if scheme == .dark {
            let by = min(max(own, 0.1), 0.24) / max(own, 0.02)
            // Deeper is also duller: some of the liveliness is given back.
            func lively(_ part: Double) -> Double { min(1, max(0, (own + (part - own) * 1.35) * by)) }
            return Color(red: lively(red), green: lively(green), blue: lively(blue))
        }
        let to = own >= 0.76 ? 0 : (0.76 - own) / (1 - own)
        return Color(red: red + (1 - red) * to, green: green + (1 - green) * to, blue: blue + (1 - blue) * to)
    }
    init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }

    var color: Color { Color(red: red, green: green, blue: blue) }
    var lightness: Double { 0.299 * red + 0.587 * green + 0.114 * blue }
    private func mixed(_ tone: Double, _ share: Double) -> MangaTint {
        MangaTint(red: tone + (red - tone) * share, green: tone + (green - tone) * share, blue: tone + (blue - tone) * share)
    }
    /// The page under the cover: a pale wash of its colour in light mode, a deep one in dark.
    func page(_ scheme: ColorScheme) -> Color { (scheme == .dark ? mixed(0.07, 0.24) : mixed(0.97, 0.3)).color }
    /// A filled button on that page, and its label.
    func button(_ scheme: ColorScheme) -> Color { buttonTint(scheme).color }
    func onButton(_ scheme: ColorScheme) -> Color { buttonTint(scheme).lightness > 0.6 ? .black.opacity(0.85) : .white }
    private func buttonTint(_ scheme: ColorScheme) -> MangaTint {
        // Always far enough from the page: neither a near-white nor a near-black cover may hide the button.
        let own = lightness
        if scheme == .dark { return own < 0.42 ? mixed(1, 0.42 + own * 0.6) : mixed(0.5, 0.75) }
        return own > 0.62 ? mixed(0.25, 0.72) : mixed(0.3, 0.85)
    }
    /// A spine: the cover's colour, never so light or dark that wood and lettering lose it.
    var spine: MangaTint { lightness > 0.8 ? mixed(0.6, 0.8) : lightness < 0.16 ? mixed(0.42, 0.75) : self }
}

/// The book, `width` wide and as tall as a cover (2:3). It turns in from the side as it appears and then sways; a finger
/// or the pointer turns it all the way round.
struct MangaBook3D: View {
    let cover: CGImage?
    let title: String
    /// The synopsis drawn on the back cover's panel (#10348); empty leaves the panel blank, as before.
    var synopsis = ""
    var width: CGFloat
    /// Thicker for a longer comic.
    var chapters = 0
    /// Turned by hand: not on Apple TV, and not where a tap on the book does something at once.
    var turns = true
    /// The book swings in from its spine when it appears; off when it comes flying from a shelf.
    var swingsIn = true

    var body: some View {
        MangaBookLayers(cover: cover, title: title, synopsis: synopsis, thickness: width * (0.09 + 0.07 * min(1, CGFloat(chapters) / 200)), turns: turns, swingsIn: swingsIn)
            .frame(width: width, height: (width * 1.5).rounded())
            .accessibilityHidden(true)
    }
}

#if os(macOS)
private struct MangaBookLayers: NSViewRepresentable {
    let cover: CGImage?
    let title: String
    let synopsis: String
    let thickness: CGFloat
    let turns: Bool
    let swingsIn: Bool
    func makeNSView(context: Context) -> MangaBookView { MangaBookView(turns: turns, swingsIn: swingsIn) }
    func updateNSView(_ view: MangaBookView, context: Context) { view.show(cover, title: title, synopsis: synopsis, thickness: thickness) }
}
#else
private struct MangaBookLayers: UIViewRepresentable {
    let cover: CGImage?
    let title: String
    let synopsis: String
    let thickness: CGFloat
    let turns: Bool
    let swingsIn: Bool
    func makeUIView(context: Context) -> MangaBookView { MangaBookView(turns: turns, swingsIn: swingsIn) }
    func updateUIView(_ view: MangaBookView, context: Context) { view.show(cover, title: title, synopsis: synopsis, thickness: thickness) }
}
#endif

#if os(macOS)
typealias MangaBookBase = NSView
#else
typealias MangaBookBase = UIView
#endif

final class MangaBookView: MangaBookBase {
    /// At rest: the cover, turned enough to show the pages' edge, and how far it sways each way.
    private static let rest: CGFloat = -0.3, sway: CGFloat = 0.3
    private static let key = "transform.rotation.y"

    private let camera = CALayer(), stage = CATransformLayer(), book = CATransformLayer()
    private let front = CALayer(), back = CALayer(), spine = CALayer(), edge = CALayer(), top = CALayer(), bottom = CALayer()
    private let crease = CAGradientLayer(), shine = CAGradientLayer(), ground = CALayer()
    private let turnsByHand: Bool
    private var swingsIn: Bool
    private var yaw = MangaBookView.rest
    private var thickness: CGFloat = 16
    private var shown: (cover: ObjectIdentifier?, title: String, synopsis: String) = (nil, "", "")
    private var laidOut = CGSize.zero
    private var started = false
    private var resume: Task<Void, Never>?
    private var watchers: [NSObjectProtocol] = []

    init(turns: Bool, swingsIn: Bool) {
        turnsByHand = turns
        self.swingsIn = swingsIn
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        layer?.masksToBounds = false
        let root = layer!
        #else
        backgroundColor = .clear
        let root = layer
        #endif
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 1100
        // The book in a picture of its own: in one space with it, the flat shadow cut through the turned covers.
        camera.sublayerTransform = perspective
        ground.shadowColor = CGColor(gray: 0, alpha: 1)
        ground.shadowOpacity = 0.32
        ground.shadowRadius = 20
        root.addSublayer(ground)
        root.addSublayer(camera)
        camera.addSublayer(stage)
        stage.addSublayer(book)
        for face in [back, top, bottom, edge, spine, front] {
            face.isDoubleSided = false
            face.masksToBounds = true
            face.contentsGravity = .resizeAspectFill
            face.allowsEdgeAntialiasing = true
            book.addSublayer(face)
        }
        for face in [edge, top, bottom] { face.contentsGravity = .resize; face.contents = Self.paper }
        front.cornerRadius = 2.5
        crease.colors = [0.28, 0.02, 0.2, 0].map { CGColor(gray: 0, alpha: $0) }
        crease.locations = [0, 0.018, 0.035, 0.075]
        crease.startPoint = CGPoint(x: 0, y: 0.5); crease.endPoint = CGPoint(x: 1, y: 0.5)
        front.addSublayer(crease)
        shine.colors = [0.16, 0, 0.05].map { CGColor(gray: 1, alpha: $0) }
        shine.startPoint = CGPoint(x: 0, y: 0); shine.endPoint = CGPoint(x: 1, y: 1)
        front.addSublayer(shine)
        #if os(iOS)
        if turns {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.delegate = self
            addGestureRecognizer(pan)
        } else { isUserInteractionEnabled = false }
        #elseif os(tvOS)
        isUserInteractionEnabled = false
        #endif
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    // Leaving its window, which comes first, took the observers off.
    deinit { resume?.cancel() }

    // MARK: What it shows

    func show(_ cover: CGImage?, title: String, synopsis: String = "", thickness: CGFloat) {
        let id = cover.map { ObjectIdentifier($0) }
        guard id != shown.cover || title != shown.title || synopsis != shown.synopsis || thickness != self.thickness || front.contents == nil else { return }
        let first = shown.cover == nil
        shown = (id, title, synopsis)
        self.thickness = thickness
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let tint = (cover.map(MangaTint.init) ?? .plain).spine
        let color = CGColor(srgbRed: tint.red, green: tint.green, blue: tint.blue, alpha: 1)
        for face in [front, back, spine] { face.backgroundColor = color }
        if let cover {
            if !first {
                // The sharper copy of the same cover fades over the list's thumbnail.
                let fade = CATransition()
                fade.type = .fade; fade.duration = 0.25
                front.add(fade, forKey: "cover")
            }
            front.contents = cover
            spine.contents = Self.spine(cover, title: title, tint: tint, thickness: thickness)
            back.contents = Self.back(cover, tint: tint, synopsis: synopsis)
        }
        laidOut = .zero
        CATransaction.commit()
        #if os(macOS)
        needsLayout = true
        #else
        setNeedsLayout()
        #endif
    }

    #if os(macOS)
    override func layout() { super.layout(); arrange() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); moved(to: window != nil) }
    override var acceptsFirstResponder: Bool { false }
    #else
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    override func didMoveToWindow() { super.didMoveToWindow(); moved(to: window != nil) }
    #endif

    private func arrange() {
        let size = bounds.size
        guard size.width > 0, size != laidOut else { return }
        laidOut = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let centre = CGPoint(x: bounds.midX, y: bounds.midY), w = size.width, h = size.height, d = thickness, inset = min(4, w * 0.018)
        for layer in [stage, book] as [CALayer] { layer.bounds = CGRect(origin: .zero, size: size) }
        camera.frame = bounds
        stage.position = centre
        book.position = CGPoint(x: w / 2, y: h / 2)
        // Looked at from a little above.
        #if os(macOS)
        stage.transform = CATransform3DMakeRotation(0.05, 1, 0, 0)
        let up: CGFloat = 1
        #else
        stage.transform = CATransform3DMakeRotation(-0.05, 1, 0, 0)
        let up: CGFloat = -1
        #endif
        func place(_ face: CALayer, _ width: CGFloat, _ height: CGFloat, x: CGFloat = 0, y: CGFloat = 0, z: CGFloat = 0, turn: CGFloat = 0, tip: CGFloat = 0) {
            face.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            face.position = CGPoint(x: w / 2, y: h / 2)
            var transform = CATransform3DMakeTranslation(x, y, z)
            if turn != 0 { transform = CATransform3DRotate(transform, turn, 0, 1, 0) }
            if tip != 0 { transform = CATransform3DRotate(transform, tip, 1, 0, 0) }
            face.transform = transform
        }
        place(front, w, h, z: d / 2)
        place(back, w, h, z: -d / 2, turn: .pi)
        place(spine, d, h, x: -w / 2, turn: -.pi / 2)
        // The pages sit a little inside the covers.
        place(edge, d - 1, h - inset * 2, x: w / 2 - inset, turn: .pi / 2)
        place(top, w - inset, d - 1, x: -inset / 2, y: up * (h / 2 - inset), tip: -up * .pi / 2)
        place(bottom, w - inset, d - 1, x: -inset / 2, y: -up * (h / 2 - inset), tip: up * .pi / 2)
        crease.frame = front.bounds
        shine.frame = front.bounds
        ground.bounds = CGRect(origin: .zero, size: size)
        ground.position = centre
        ground.shadowPath = CGPath(rect: CGRect(x: w * 0.04, y: h * 0.02, width: w * 0.92, height: h * 0.96), transform: nil)
        ground.shadowOffset = CGSize(width: 0, height: up * -14)
        CATransaction.commit()
        start()
    }

    // MARK: Turning

    private var still: Bool { ContinuousMotion.reduced }

    private func moved(to window: Bool) {
        watchers.forEach(NotificationCenter.default.removeObserver); watchers = []
        guard window else { started = false; resume?.cancel(); book.removeAllAnimations(); ground.removeAnimation(forKey: "turn"); return }
        #if os(iOS) || os(tvOS)
        // The system drops a view's animations when the app leaves the screen.
        watchers = [NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.swayFromHere() }
        }]
        #endif
        start()
    }

    private func start() {
        guard !started, window != nil, laidOut.width > 0 else { return }
        started = true
        set(yaw)
        guard !still else { return }
        guard swingsIn else { swayFromHere(); return }
        swingsIn = false
        turn(from: -1.35, to: Self.rest, seconds: 1.1, curve: CAMediaTimingFunction(controlPoints: 0.16, 0.84, 0.3, 1)) { [weak self] in self?.swayFromHere() }
    }

    private func set(_ angle: CGFloat) {
        yaw = angle
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        book.transform = CATransform3DMakeRotation(angle, 0, 1, 0)
        ground.transform = CATransform3DMakeScale(Self.breadth(angle, thickness / max(laidOut.width, 1)), 1, 1)
        CATransaction.commit()
    }

    /// How wide the book looks from the front at `angle`, for its ground.
    private static func breadth(_ angle: CGFloat, _ depth: CGFloat) -> CGFloat { max(0.12, abs(cos(angle)) + abs(sin(angle)) * depth) }

    private func turn(from: CGFloat, to: CGFloat, seconds: Double, curve: CAMediaTimingFunction, then: @escaping () -> Void) {
        set(to)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { if self?.window != nil, self?.yaw == to { then() } } }
        let spin = CABasicAnimation(keyPath: Self.key)
        spin.fromValue = from; spin.toValue = to; spin.duration = seconds; spin.timingFunction = curve
        book.add(spin, forKey: "turn")
        let depth = thickness / max(laidOut.width, 1)
        let cast = CAKeyframeAnimation(keyPath: "transform.scale.x")
        cast.values = (0...12).map { Self.breadth(from + (to - from) * CGFloat($0) / 12, depth) }
        cast.duration = seconds; cast.timingFunction = curve
        ground.add(cast, forKey: "turn")
        CATransaction.commit()
    }

    /// A slow sway about where the book rests, played by the render server for as long as the page shows.
    private func swayFromHere() {
        guard window != nil, !still else { return }
        let sway = CAKeyframeAnimation(keyPath: Self.key)
        sway.values = [0, Self.sway * 0.9, 0, -Self.sway * 0.7, 0].map { yaw + $0 }
        sway.timingFunctions = [.easeOut, .easeIn, .easeOut, .easeIn].map { CAMediaTimingFunction(name: $0) }
        sway.duration = 11
        sway.repeatCount = .infinity
        sway.isRemovedOnCompletion = false
        book.add(sway, forKey: "turn")
    }

    /// The angle on screen now, wherever an animation has it.
    private var seen: CGFloat {
        guard let value = book.presentation()?.value(forKeyPath: Self.key) as? NSNumber else { return yaw }
        // The presentation angle is folded into one turn; keep it on the turn the book is on.
        let angle = CGFloat(value.doubleValue)
        return angle + ((yaw - angle) / (2 * .pi)).rounded() * 2 * .pi
    }

    private var held: CGFloat = 0
    private func grab() {
        resume?.cancel()
        held = seen
        book.removeAnimation(forKey: "turn"); ground.removeAnimation(forKey: "turn")
        set(held)
    }
    private func drag(_ distance: CGFloat) { set(held + distance / max(bounds.width, 1) * 2.2) }
    private func release(_ speed: CGFloat) {
        let from = yaw, push = max(-5, min(5, speed / max(bounds.width, 1) * 0.6))
        let settle: () -> Void = { [weak self] in
            // Left as it was turned for a while, then back to its cover the short way.
            self?.resume = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self else { return }
                let home = Self.rest + ((self.yaw - Self.rest) / (2 * .pi)).rounded() * 2 * .pi
                if self.still { self.set(home); return }
                self.turn(from: self.yaw, to: home, seconds: 1.3, curve: CAMediaTimingFunction(name: .easeInEaseOut)) { [weak self] in self?.swayFromHere() }
            }
        }
        if still || abs(push) < 0.02 { settle(); return }
        turn(from: from, to: from + push, seconds: 0.9, curve: CAMediaTimingFunction(controlPoints: 0.1, 0.8, 0.3, 1), then: settle)
    }

    #if os(iOS)
    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began: grab()
        case .changed: drag(gesture.translation(in: self).x)
        case .ended, .cancelled, .failed: release(gesture.velocity(in: self).x)
        default: break
        }
    }
    /// Only a sideways drag turns the book; the page scrolls under any other.
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: self)
        return abs(speed.x) > abs(speed.y)
    }
    #elseif os(macOS)
    private var pressed: (x: CGFloat, last: CGFloat, time: TimeInterval, speed: CGFloat)?
    override func hitTest(_ point: NSPoint) -> NSView? { turnsByHand ? super.hitTest(point) : nil }
    override func mouseDown(with event: NSEvent) {
        grab()
        pressed = (event.locationInWindow.x, event.locationInWindow.x, event.timestamp, 0)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let was = pressed else { return }
        let x = event.locationInWindow.x, time = max(event.timestamp - was.time, 0.001)
        pressed = (was.x, x, event.timestamp, (x - was.last) / time)
        drag(x - was.x)
    }
    override func mouseUp(with event: NSEvent) {
        guard let was = pressed else { return }
        pressed = nil
        release(event.timestamp - was.time > 0.08 ? 0 : was.speed)
    }
    #endif

    // MARK: Faces

    /// The pages' edge: cream, with the lines between leaves.
    private static let paper: CGImage? = {
        let width = 48, height = 8
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for x in 0..<width {
            let shade = 0.9 + 0.055 * sin(Double(x) * 2.1) + 0.03 * sin(Double(x) * 0.7) - (x < 3 || x > width - 4 ? 0.16 : 0)
            context.setFillColor(CGColor(srgbRed: shade, green: shade * 0.975, blue: shade * 0.91, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        return context.makeImage()
    }()

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    /// A picture reduced to its colours.
    private static func soft(_ image: CGImage) -> CGImage? {
        guard let context = canvas(8, 12) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 12))
        return context.makeImage()
    }

    private static func back(_ cover: CGImage, tint: MangaTint, synopsis: String = "") -> CGImage? {
        // Four times the size it is laid out in: the synopsis is small print.
        guard let context = canvas(640, 960), let soft = soft(cover) else { return nil }
        context.scaleBy(x: 4, y: 4)
        let all = CGRect(x: 0, y: 0, width: 160, height: 240)
        context.interpolationQuality = .high
        context.draw(soft, in: all)
        context.setFillColor(CGColor(srgbRed: tint.red * 0.7, green: tint.green * 0.7, blue: tint.blue * 0.7, alpha: 0.55))
        context.fill(all)
        // The panel and barcode every back cover has. The panel carries the synopsis (#10348), set in the
        // cover's own ink; without one it stays blank, as before.
        context.setFillColor(CGColor(gray: 1, alpha: 0.12))
        context.fill(CGRect(x: 18, y: 76, width: 124, height: 130))
        let words = synopsis.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            let ink = tint.lightness > 0.62 ? CGColor(gray: 0.08, alpha: 0.92) : CGColor(gray: 1, alpha: 0.92)
            let font = CTFontCreateUIFontForLanguage(.system, 8.5, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 8.5, nil)
            var spacing: CGFloat = 2.5
            let style = withUnsafePointer(to: &spacing) { pointer in
                CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: pointer)], 1)
            }
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: ink,
                              kCTParagraphStyleAttributeName: style] as [CFString: Any]
            let path = CGPath(rect: CGRect(x: 26, y: 84, width: 108, height: 114), transform: nil)
            func frame(_ words: String) -> CTFrame? {
                guard let text = CFAttributedStringCreate(nil, words as CFString, attributes as CFDictionary) else { return nil }
                return CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: 0), path, nil)
            }
            if var laid = frame(words) {
                let fits = CTFrameGetVisibleStringRange(laid).length, all = words as NSString
                if fits < all.length, fits > 2 {
                    let end = all.rangeOfComposedCharacterSequence(at: fits - 2).location
                    laid = frame(all.substring(to: end).trimmingCharacters(in: .whitespacesAndNewlines) + "…") ?? laid
                }
                CTFrameDraw(laid, context)
            }
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.9))
        context.fill(CGRect(x: 104, y: 18, width: 38, height: 26))
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        for (index, wide) in [1, 2, 1, 1, 3, 1, 2, 1, 1, 2].enumerated() { context.fill(CGRect(x: 108 + index * 3, y: 23, width: wide, height: 17)) }
        return context.makeImage()
    }

    private static func spine(_ cover: CGImage, title: String, tint: MangaTint, thickness: CGFloat) -> CGImage? {
        let scale: CGFloat = 3, height: CGFloat = 330
        let width = max(12, thickness / 220 * height)
        guard let context = canvas(Int(width * scale), Int(height * scale)) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        if let strip = cover.cropping(to: CGRect(x: 0, y: 0, width: max(1, cover.width / 7), height: cover.height)), let soft = soft(strip) {
            context.interpolationQuality = .high
            context.draw(soft, in: all)
        }
        context.setFillColor(CGColor(srgbRed: tint.red, green: tint.green, blue: tint.blue, alpha: 0.6))
        context.fill(all)
        // Rounded, as a glued spine is: darker toward both edges.
        if let round = CGGradient(colorsSpace: nil, colors: [0.34, 0.04, 0, 0.26].map { CGColor(gray: 0, alpha: $0) } as CFArray, locations: [0, 0.3, 0.55, 1]) {
            context.drawLinearGradient(round, start: .zero, end: CGPoint(x: width, y: 0), options: [])
        }
        let ink = tint.lightness > 0.62 ? CGColor(gray: 0.08, alpha: 1) : CGColor(gray: 1, alpha: 1)
        let size = width * 0.5
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let style = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: ink] as [CFString: Any]
        func line(_ text: String) -> CTLine { CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, style as CFDictionary)) }
        if let upright = MangaBookshelf.upright(title, limit: Int(height * 0.72 / (size * 1.12))) {
            var y = height - 20 - size
            for letter in upright.split(separator: "\n") {
                let line = line(String(letter))
                context.textPosition = CGPoint(x: (width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: y)
                CTLineDraw(line, context)
                y -= size * 1.12
            }
        } else {
            context.saveGState()
            context.translateBy(x: width / 2 - size * 0.34, y: height - 20)
            context.rotate(by: -.pi / 2)
            context.textPosition = .zero
            let whole = line(title)
            CTLineDraw(CTLineCreateTruncatedLine(whole, height * 0.76, .end, line("…")) ?? whole, context)
            context.restoreGState()
        }
        return context.makeImage()
    }
}

#if os(iOS)
extension MangaBookView: UIGestureRecognizerDelegate {}
#endif

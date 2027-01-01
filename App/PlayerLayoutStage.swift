#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// Arranges the player's controls as a layout script says (Sources › Layouts) in place of
/// `PlayerControlsController`'s own arrangement. The controller's buttons stay the ones used, with what they do; this
/// places them, and draws the shapes, texts and buttons the layout adds. The script runs on its own thread, only when
/// what it can see changes; turning the phone arranges its last answer again at once.
@MainActor final class PlayerLayoutStage: PlayerLayoutMeasuring {
    /// What the controls hand over.
    struct Hooks {
        /// The part and whether the video offers it now.
        var part: (String) -> (view: UIView, offered: Bool)?
        var measure: (String, UIView, PlayerLayoutNode, CGFloat?, CGFloat?) -> CGSize
        var style: (UIView, [String: JSONValue]) -> Void
        var run: (PlayerLayoutScript.Command) -> Void
        var keep: () -> Void
        var scrub: (UILongPressGestureRecognizer, UIView) -> Void
        /// Another answer came: lay out again.
        var changed: () -> Void
        /// The layout doesn't work: the controls go back to their own arrangement.
        var failed: (Error) -> Void
    }

    let revision: Int
    private let chrome: UIView
    private let shades: (top: UIView, bottom: UIView)
    private let clock: PlayerClock
    private let hooks: Hooks
    private let watch = ClockWatch()
    private var script: PlayerLayoutScript?
    private var answer: PlayerLayoutScript.Answer?
    private var context: PlayerLayoutContext?
    private var work: Task<Void, Never>?
    /// Handlers waiting to run, and whether the player changed since the last run.
    private var calls: [(handler: Int, value: Double?, run: Int)] = [], stale = false
    private var stopped = false
    /// The views made for the layout, by the item's id.
    private var made: [String: LayoutItemView] = [:]
    private var shown: [PlayerLayoutItem] = []
    private var following = false

    /// An answer is there: the layout is in charge.
    var ready: Bool { answer != nil }
    private(set) var topBar: CGFloat?

    let named: PageData.Covers, assets: [String: Data]

    init(source: LayoutProject, revision: Int, named: PageData.Covers, chrome: UIView, shades: (top: UIView, bottom: UIView), clock: PlayerClock, hooks: Hooks) {
        self.revision = revision; self.named = named; assets = source.assets; self.chrome = chrome; self.shades = shades; self.clock = clock; self.hooks = hooks
        work = Task { [weak self] in
            do {
                let script = try await PlayerLayoutScript.load(source)
                guard let self, !self.stopped else { return }
                self.script = script
                self.work = nil
                self.advance()
            } catch { self?.fail(error) }
        }
    }

    func stop() {
        stopped = true
        work?.cancel()
        watch.stop()
        for view in made.values { view.removeFromSuperview() }
        made = [:]; shown = []; script = nil; answer = nil
    }

    // MARK: The script

    func update(_ next: PlayerLayoutContext) {
        guard next != context else { return }
        context = next
        stale = true
        advance()
    }

    func call(_ handler: Int, _ value: Double? = nil) {
        hooks.keep()
        // A layout that is still busy with ten taps doesn't need the eleventh.
        guard calls.count < 10 else { return }
        calls.append((handler, value, answer?.run ?? 0))
        advance()
    }

    /// One run at a time; what changes meanwhile is one more run after it.
    private func advance() {
        guard !stopped, work == nil, let script, let context, stale || !calls.isEmpty else { return }
        let call = calls.isEmpty ? nil : calls.removeFirst()
        if call == nil { stale = false }
        work = Task { [weak self] in
            do {
                let next = if let call { try await script.call(call.handler, value: call.value, of: call.run) } else { try await script.render(context) }
                guard let self, !self.stopped else { return }
                self.work = nil
                next.commands.forEach(self.hooks.run)
                let changed = self.answer?.view != next.view
                self.answer = next
                if changed { self.hooks.changed() }
                self.advance()
            } catch { self?.fail(error) }
        }
    }

    private func fail(_ error: Error) {
        guard !stopped else { return }
        hooks.failed(error)
    }

    // MARK: Sizes

    nonisolated func size(of node: PlayerLayoutNode, width: CGFloat?, height: CGFloat?) -> CGSize? {
        MainActor.assumeIsolated {
            switch node.kind {
            case .part:
                guard let name = node.part, let part = hooks.part(name), part.offered || node.options["keepsPlace"] == .bool(true) else { return nil }
                return hooks.measure(name, part.view, node, width, height)
            case .text: return LayoutItemView.size(text: node.options, width: width)
            case .icon:
                let size = LayoutItemView.symbol(node.options)?.size ?? .zero
                return CGSize(width: ceil(size.width), height: ceil(size.height))
            default: return .zero
            }
        }
    }

    // MARK: Places

    /// `whole`: the screen, past the safe area `bounds` keeps to. `apart`: parts that fade on their own, outside `chrome`.
    func place(in bounds: CGRect, whole: CGRect, classic: Bool, scrubbing: Bool, parts: [(name: String, view: UIView)], apart: Set<String>) {
        guard let answer else { return }
        let first = shown.isEmpty
        let result = PlayerLayoutEngine.arrange(answer.view, in: bounds, host: self)
        topBar = result.topBar
        let old = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        shown = result.items
        shades.top.isHidden = true; shades.bottom.isHidden = true
        var used: Set<String> = [], placed: Set<String> = [], order: [UIView] = []
        for item in result.items {
            let view: UIView
            // How it is scaled; nil where something else moves it.
            var turn: CGAffineTransform? = CGAffineTransform(scaleX: item.scale, y: item.scale)
            var drawn = item.scale
            switch item.content {
            case .shade:
                let height = CGFloat(item.options["height"]?.number ?? 150), bottom = item.options["edge"]?.string == "bottom"
                let shade = bottom ? shades.bottom : shades.top
                shade.isHidden = false
                shade.frame = CGRect(x: whole.minX, y: bottom ? whole.maxY - height : whole.minY, width: whole.width, height: height)
                continue
            case .part(let name):
                // A part is one view: the first place it was given is where it is.
                guard placed.insert(name).inserted, let part = hooks.part(name) else { continue }
                view = part.view
                view.isHidden = !part.offered
                hooks.style(view, item.options)
                if apart.contains(name) { turn = nil; drawn = 1 } else {
                    if view.superview !== chrome { chrome.addSubview(view) }
                    order.append(view)
                }
            default:
                used.insert(item.id)
                let own: LayoutItemView
                if let kept = made[item.id], kept.suits(item) { own = kept } else {
                    made[item.id]?.removeFromSuperview()
                    own = LayoutItemView(item)
                    own.stage = self
                    chrome.addSubview(own)
                    made[item.id] = own
                }
                own.apply(item, classic: classic)
                if item.liveOffset != nil { turn = nil }
                view = own
                order.append(own)
            }
            // Bounds and centre: a pressed button is scaled.
            let set = { [turn, drawn] in
                view.bounds = CGRect(x: 0, y: 0, width: item.frame.width / drawn, height: item.frame.height / drawn)
                view.center = CGPoint(x: item.frame.midX, y: item.frame.midY)
                if let turn, view.transform != turn { view.transform = turn }
            }
            if let motion = item.motion, !first, let before = old[item.id], before.frame != item.frame, view.window != nil, !UIAccessibility.isReduceMotionEnabled {
                // The controls lay out without animation; this move is asked for.
                let enabled = UIView.areAnimationsEnabled
                UIView.setAnimationsEnabled(true)
                if motion > 0 {
                    UIView.animate(withDuration: min(motion, 5), delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut], animations: set)
                } else {
                    UIView.animate(springDuration: 0.4, bounce: 0.2, options: [.beginFromCurrentState, .allowUserInteraction], animations: set)
                }
                UIView.setAnimationsEnabled(enabled)
            } else { set() }
        }
        for (name, view) in parts where !placed.contains(name) { view.isHidden = true }
        for (id, view) in made where !used.contains(id) { view.removeFromSuperview(); made[id] = nil }
        // Later ones lie over earlier ones.
        let current = chrome.subviews.filter { view in order.contains { $0 === view } }
        if current.map(ObjectIdentifier.init) != order.map(ObjectIdentifier.init) { for view in order { chrome.bringSubviewToFront(view) } }
        fade(scrubbing: scrubbing, apart: apart)
        followLive()
    }

    /// What makes way while the seek bar is held.
    func fade(scrubbing: Bool, apart: Set<String>) {
        for item in shown {
            let view: UIView?
            if case .part(let name) = item.content { view = apart.contains(name) ? nil : hooks.part(name)?.view } else { view = made[item.id] }
            let alpha = item.scrubs && scrubbing ? 0 : item.opacity
            if let view, view.alpha != alpha { view.alpha = alpha }
        }
    }

    // MARK: Live values

    var visible = false { didSet { if visible != oldValue { followLive() } } }

    /// Follows the video's clock (four readings a second) while something on the screen moves with it.
    private func followLive() {
        let live = made.values.filter(\.isLive)
        for view in live { view.follow(clock, glides: false) }
        let wanted = visible && !live.isEmpty
        guard wanted != following else { return }
        following = wanted
        guard wanted else { return watch.stop() }
        let clock = clock
        watch.start { _ = (clock.position, clock.duration, clock.scrubbing, clock.bufferedRanges) } changed: { [weak self] in
            guard let self else { return }
            for view in self.made.values where view.isLive { view.follow(clock, glides: true) }
        }
    }

    fileprivate func scrub(_ press: UILongPressGestureRecognizer, across view: UIView) { hooks.scrub(press, view) }
    fileprivate func keep() { hooks.keep() }
}

/// A shape, glass, text, symbol or touch area a layout adds.
private final class LayoutItemView: UIView, UIGestureRecognizerDelegate {
    weak var stage: PlayerLayoutStage?
    private var item: PlayerLayoutItem
    private let label: UILabel?, picture: UIImageView?, surface: PlayerSurfaceView?
    /// What a shape draws; a live width is this one's, inside the item's own frame.
    private let fill: LayoutFill?
    private var cover: (UIView & UIContentView)?, coverAddress: String?
    private let pressed: UIView?
    private var fraction: CGFloat = 1
    private var tap: Int?

    init(_ item: PlayerLayoutItem) {
        self.item = item
        label = item.content == .text ? UILabel() : nil
        picture = item.content == .icon ? UIImageView() : nil
        surface = item.content == .glass ? PlayerSurfaceView() : nil
        fill = item.content == .shape ? LayoutFill() : nil
        var button = false, press = false, drag = false
        if case .touch(_, let long, let dragged, let scrub, let isButton, let name) = item.content {
            button = isButton; press = long != nil; drag = dragged != nil || scrub
            pressed = isButton ? UIView() : nil
            super.init(frame: .zero)
            isAccessibilityElement = isButton
            accessibilityTraits = .button
            accessibilityLabel = name.isEmpty ? L10n.text("Button") : name
        } else {
            pressed = nil
            super.init(frame: .zero)
        }
        for view in [label, picture, surface, fill, pressed].compactMap({ $0 as UIView? }) { addSubview(view) }
        pressed?.backgroundColor = .white.withAlphaComponent(0.2)
        pressed?.alpha = 0
        pressed?.isUserInteractionEnabled = false
        picture?.contentMode = .center
        label?.numberOfLines = 0
        // The glass takes the taps between its buttons, so they keep the controls up.
        switch item.content {
        case .touch, .glass: isUserInteractionEnabled = true
        default: isUserInteractionEnabled = false
        }
        if press || drag {
            let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            recognizer.minimumPressDuration = drag ? 0 : 0.5
            recognizer.allowableMovement = drag ? .greatestFiniteMagnitude : 10
            addGestureRecognizer(recognizer)
        }
        if button { accessibilityIdentifier = "player.layout.button" }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The same kind of view can go on showing the item.
    func suits(_ next: PlayerLayoutItem) -> Bool {
        switch (item.content, next.content) {
        case (.touch(_, let a, let b, let c, let d, _), .touch(_, let e, let f, let g, let h, _)):
            (a == nil) == (e == nil) && (b == nil) == (f == nil) && c == g && d == h
        default: item.content == next.content
        }
    }

    func apply(_ next: PlayerLayoutItem, classic: Bool) {
        item = next
        let options = next.options
        surface?.radius = options["radius"]?.number.map { CGFloat(min(1000, max(0, $0))) }
        surface?.set(classic: classic, clear: options["style"]?.string == "clear", tint: UIColor(layout: options["tint"]?.string))
        if let label {
            label.font = Self.font(options)
            label.textColor = UIColor(layout: options["color"]?.string) ?? .white
            label.textAlignment = .center
            // Drawn at the size it shows at, not stretched.
            label.contentScaleFactor = max(1, traitCollection.displayScale) * max(1, next.scale)
            if let text = options["text"]?.string { label.text = text }
        }
        if let picture { picture.image = Self.symbol(options); picture.tintColor = UIColor(layout: options["color"]?.string) ?? .white }
        fill?.apply(options)
        if next.content == .cover {
            layer.cornerRadius = CGFloat(min(1000, max(0, options["radius"]?.number ?? 0))); layer.cornerCurve = .continuous; clipsToBounds = true
            show(cover: options["address"]?.string ?? "")
        }
        if case .touch(let tap, _, _, _, _, let name) = next.content { self.tap = tap; if !name.isEmpty { accessibilityLabel = name } }
        let shadow = options["shadow"]?.object
        layer.shadowRadius = CGFloat(min(60, max(0, shadow?["radius"]?.number ?? 0)))
        layer.shadowColor = (UIColor(layout: shadow?["color"]?.string) ?? .black).cgColor
        layer.shadowOpacity = shadow == nil ? 0 : 1
        layer.shadowOffset = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label?.frame = bounds; picture?.frame = bounds; cover?.frame = bounds; surface?.frame = bounds
        let side = min(bounds.width, bounds.height)
        pressed?.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        pressed?.layer.cornerRadius = side / 2
        placeFill()
    }
    /// The cover of what plays, or a picture of the layout's. Drawn anew only when it is another one.
    private func show(cover address: String) {
        guard address != coverAddress else { return }
        coverAddress = address
        let found = URL(string: address).flatMap { stage?.named.find($0) }, picture = stage?.assets[address].flatMap(UIImage.init(data:))
        let face = UIHostingConfiguration {
            Color.clear.overlay { if let picture { Image(uiImage: picture).resizable().scaledToFill() } else { PosterImage(url: found?.url, headers: found?.headers ?? [:]) } }.clipped()
        }.margins(.all, 0)
        if let cover { cover.configuration = face } else { let made = face.makeContentView(); made.frame = bounds; made.isUserInteractionEnabled = false; addSubview(made); cover = made }
    }
    private func placeFill() { fill?.frame = CGRect(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height); fill?.layoutIfNeeded() }

    // MARK: Following the video

    var isLive: Bool { item.liveWidth != nil || item.liveOffset != nil || PlayerLayoutLive(text: item.options) != nil }

    func follow(_ clock: PlayerClock, glides: Bool) {
        func value(_ live: PlayerLayoutLive) -> CGFloat {
            let duration = clock.duration, position = clock.scrubbing ?? clock.position
            let raw: Double = switch live.name {
            case .progress: duration > 0 ? position / duration : 0
            case .buffered: duration > 0 ? (clock.bufferedRanges.filter { $0.lowerBound <= position + 1 }.map(\.upperBound).max() ?? position) / duration : 0
            case .time: position
            case .duration: duration
            case .remaining: max(0, duration - position)
            }
            let scaled = live.from + (live.to - live.from) * raw
            return scaled.isFinite ? CGFloat(min(1e6, max(-1e6, scaled))) : 0
        }
        if let label, let live = PlayerLayoutLive(text: item.options) {
            let text = live.name == .progress || live.name == .buffered ? "\(Int(value(live) * 100))%" : SeekBar<EmptyView>.format(Double(value(live)))
            if label.text != text { label.text = text }
        }
        var moves: (() -> Void)?, distance: CGFloat = 0
        if let live = item.liveWidth {
            let next = min(1, max(0, value(live)))
            if next != fraction { distance = abs(next - fraction) * bounds.width; fraction = next; moves = { self.placeFill() } }
        }
        if let live = item.liveOffset {
            let next = CGAffineTransform(scaleX: item.scale, y: item.scale).concatenating(
                CGAffineTransform(translationX: min(4, max(-4, value(live))) * min(item.travel, 20_000), y: 0))
            if next != transform { distance = max(distance, abs(next.tx - transform.tx)); let before = moves; moves = { before?(); self.transform = next } }
        }
        guard let moves else { return }
        // From one reading of the clock to the next in one linear move, as the seek bar's handle; a move within one pixel
        // has no way to glide, and four animations a second for it kept the screen drawing.
        if glides, distance > 1 / max(1, traitCollection.displayScale), clock.scrubbing == nil, window != nil {
            UIView.animate(withDuration: 0.27, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction], animations: moves)
        } else { moves() }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { show(true) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { show(false) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        show(false)
        guard let point = touches.first?.location(in: self), bounds.insetBy(dx: -20, dy: -20).contains(point) else { return }
        if let tap { stage?.call(tap) } else { stage?.keep() }
    }
    override func accessibilityActivate() -> Bool { if let tap { stage?.call(tap); return true } else { return false } }
    private func show(_ down: Bool) {
        guard let pressed else { return }
        UIView.animate(withDuration: down ? 0.08 : 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { pressed.alpha = down ? 1 : 0 }
    }

    @objc private func held(_ press: UILongPressGestureRecognizer) {
        guard case .touch(_, let long, let drag, let scrub, _, _) = item.content else { return }
        if scrub { stage?.scrub(press, across: self); return }
        if let drag, press.state == .ended, bounds.width > 0 { stage?.call(drag, Double(min(1, max(0, press.location(in: self).x / bounds.width)))) }
        if let long, press.state == .began { UIImpactFeedbackGenerator(style: .medium).impactOccurred(); stage?.call(long) }
    }

    // MARK: Texts and symbols

    static func font(_ options: [String: JSONValue]) -> UIFont {
        let font = options["font"]?.object
        let size = min(200, max(6, CGFloat(font?["size"]?.number ?? 14)))
        return .monospacedDigitSystemFont(ofSize: size, weight: UIFont.Weight(layout: font?["weight"]?.string))
    }
    static func size(text options: [String: JSONValue], width: CGFloat?) -> CGSize {
        // A time keeps the room of a long one, so its neighbours stay where they are.
        let text = PlayerLayoutLive(text: options).map { $0.name == .progress || $0.name == .buffered ? "100%" : "0:00:00" } ?? options["text"]?.string ?? ""
        let room = width.map { $0.isFinite && $0 > 0 ? $0 : .greatestFiniteMagnitude } ?? .greatestFiniteMagnitude
        let size = (text as NSString).boundingRect(with: CGSize(width: room, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                                                   attributes: [.font: font(options)], context: nil).size
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
    static func symbol(_ options: [String: JSONValue]) -> UIImage? {
        let size = min(200, max(6, CGFloat(options["size"]?.number ?? 17)))
        return PlayerIcon.uiImage(options["name"]?.string ?? "", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }
}

/// A shape's colour or gradient, corners and edge.
private final class LayoutFill: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private var radius: CGFloat?
    init() { super.init(frame: .zero); isUserInteractionEnabled = false }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func apply(_ options: [String: JSONValue]) {
        radius = options["capsule"] != nil || options["circle"] != nil ? nil : CGFloat(max(0, options["radius"]?.number ?? 0))
        let colors = options["fill"]?.object?["gradient"]?.array?.compactMap { UIColor(layout: $0.string)?.cgColor } ?? []
        // One colour makes no gradient.
        (layer as? CAGradientLayer)?.colors = colors.count > 1 ? colors : nil
        backgroundColor = colors.count > 1 ? .clear : colors.first.map(UIColor.init(cgColor:)) ?? UIColor(layout: options["fill"]?.string) ?? (options["stroke"] == nil ? .white : .clear)
        let stroke = options["stroke"]?.object
        layer.borderWidth = CGFloat(min(100, max(0, stroke?["width"]?.number ?? 0)))
        layer.borderColor = UIColor(layout: stroke?["color"]?.string)?.cgColor
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(radius ?? .greatestFiniteMagnitude, min(bounds.width, bounds.height) / 2)
    }
}

private extension PlayerLayoutLive {
    init?(text options: [String: JSONValue]) { self.init(value: options["text"]) }
}

extension UIColor {
    /// "#rgb", "#rrggbb", "#rrggbbaa", or a name.
    convenience init?(layout text: String?) {
        guard let text else { return nil }
        let names: [String: UIColor] = ["white": .white, "black": .black, "clear": .clear, "red": .systemRed, "orange": .systemOrange, "yellow": .systemYellow,
                                        "green": .systemGreen, "blue": .systemBlue, "purple": .systemPurple, "pink": .systemPink, "gray": .systemGray, "teal": .systemTeal]
        if let named = names[text.lowercased()] { self.init(cgColor: named.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor); return }
        guard text.hasPrefix("#") else { return nil }
        var digits = String(text.dropFirst())
        if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
        if digits.count == 6 { digits += "ff" }
        guard digits.count == 8, let value = UInt32(digits, radix: 16) else { return nil }
        func part(_ shift: UInt32) -> CGFloat { CGFloat((value >> shift) & 0xff) / 255 }
        self.init(red: part(24), green: part(16), blue: part(8), alpha: part(0))
    }
}

extension UIFont.Weight {
    /// The weight a layout names; regular for one it doesn't.
    init(layout name: String?) {
        self = switch name { case "light": .light; case "medium": .medium; case "semibold": .semibold; case "bold": .bold; case "heavy": .heavy; default: .regular }
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

/// iPhone before iOS 26: the tab bar as a glass capsule that floats over the page, as iOS 26 draws its own. The system's
/// band across the foot of the screen cut the page off and stood apart from the capsule of the mini player above it.
///
/// It is still the system's `UITabBar`, with its badges, long press, VoiceOver and hiding: only its background is off
/// (`blendingTabBar`), and a capsule lies behind its items, which are drawn in to fit it. The bar keeps its height, so
/// every page keeps its safe area.
///
/// Nothing runs while it stands still. The glass is one system blur; the shadow, the rim and the light on it are one small
/// picture, drawn once for each look and stretched, so no shadow or mask is worked out while a page scrolls under it.
struct FloatingTabBar: UIViewRepresentable {
    /// The open tab: a change slides the highlight to it.
    let section: AppSection
    /// The chosen tab's colour, light or dark as the bar is just now. The system keeps to the app's own appearance for it.
    let accent: ThemePalette

    /// The capsule's distance from the screen's sides, as iOS 26's; the mini player above takes the same.
    static let margin: CGFloat = 21
    @MainActor static let inUse: Bool = {
        if #available(iOS 26, *) { return false }
        return UIDevice.current.userInterfaceIdiom == .phone
    }()

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.plate.paint(light: UIColor(accent.accentLight), dark: UIColor(accent.accentDark))
        view.attachSoon()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.plate.removeFromSuperview() }

    /// Only a place to find the window's tab bar from.
    final class Anchor: UIView {
        fileprivate let plate = Plate()
        private var waiting = false
        override func didMoveToWindow() { super.didMoveToWindow(); attachSoon() }
        override func layoutSubviews() { super.layoutSubviews(); attachSoon() }

        /// After SwiftUI has given the bar its items and its selection.
        func attachSoon() {
            guard !waiting else { return }
            waiting = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.waiting = false
                guard let window = self.window, let tabs = Self.tabs(in: window.rootViewController) else { return }
                // An iPhone with a Home button has no room under its bar for the capsule to float over.
                let room: CGFloat = window.safeAreaInsets.bottom == 0 ? 22 : 0
                if tabs.additionalSafeAreaInsets.bottom != room { tabs.additionalSafeAreaInsets.bottom = room }
                FloatingBarLook.shared.tabs = tabs
                let bar = tabs.tabBar
                if self.plate.superview !== bar {
                    self.plate.frame = bar.bounds
                    bar.insertSubview(self.plate, at: 0)
                }
                self.plate.place()
            }
        }

        private static func tabs(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children { if let tabs = tabs(in: child) { return tabs } }
            return nil
        }
    }

    /// Behind the bar's items, over its whole width.
    fileprivate final class Plate: UIView {
        private let glass = GlassPlateView()
        private let highlight = UIView()
        private var placed = false
        private var accents: [UIColor] = []
        private var chosen = UIColor.label
        private var itemWidth: CGFloat = 0
        private var watched: [UITabBarItem] = []
        private var watches: [NSKeyValueObservation] = []
        /// Where each tab belongs, for a bar this wide; empty when the bar lies flat (landscape), as the system sets it.
        private var seats: [(button: UIView, frame: CGRect)] = []
        private var seatedWidth: CGFloat = 0
        private var seatWatches: [NSKeyValueObservation] = []

        init() {
            super.init(frame: .zero)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(glass)
            highlight.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.13) : UIColor(white: 0, alpha: 0.07) }
            addSubview(highlight)
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Plate, _) in view.report() }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Each page gives the bar and its tab an appearance of its own as it comes up (`toolbarBackground`), with the
        /// system's spacing, and the tab's wins over the bar's. Both are fitted as they are set, before they are drawn.
        private func watch(_ bar: UITabBar) {
            guard watches.isEmpty || watched != bar.items ?? [] else { return }
            watched = bar.items ?? []
            watches = [bar.observe(\.standardAppearance) { [weak self] bar, _ in MainActor.assumeIsolated { self?.fit(bar) } },
                       bar.observe(\.scrollEdgeAppearance) { [weak self] bar, _ in MainActor.assumeIsolated { self?.fit(bar) } }]
            // SwiftUI clears the page's choice of light or dark whenever it updates the bar.
            watches.append(bar.observe(\.overrideUserInterfaceStyle) { _, _ in MainActor.assumeIsolated { FloatingBarLook.shared.turn() } })
            // The highlight sets off with the tap, before the page it opens is built.
            watches.append(bar.observe(\.selectedItem) { [weak self] _, _ in MainActor.assumeIsolated {
                self?.place()
                // Once the tab is open: the bar takes its look then, not when the tab left has faded out.
                DispatchQueue.main.async { FloatingBarLook.shared.turn() }
            } })
            for item in watched {
                watches.append(item.observe(\.standardAppearance) { [weak self] item, _ in MainActor.assumeIsolated { self?.fit(item) } })
                watches.append(item.observe(\.scrollEdgeAppearance) { [weak self] item, _ in MainActor.assumeIsolated { self?.fit(item) } })
                // Turning the labels off only empties the titles; nothing else asks for a new placing, so the
                // icons kept the labelled drop until a tap changed the selection (#10318, reported again).
                watches.append(item.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated {
                    DispatchQueue.main.async { [weak self] in self?.place() }
                } })
            }
        }

        func paint(light: UIColor, dark: UIColor) {
            guard accents != [light, dark] else { return }
            accents = [light, dark]
            chosen = UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }

        /// Draws the items in to the capsule, and those not chosen in the text's colour, as iOS 26 does.
        private func fit(_ bar: UITabBar) {
            if let fitted = fitted(bar.standardAppearance) { bar.standardAppearance = fitted }
            if let fitted = fitted(bar.scrollEdgeAppearance) { bar.scrollEdgeAppearance = fitted }
        }

        private func fit(_ item: UITabBarItem) {
            if let fitted = fitted(item.standardAppearance) { item.standardAppearance = fitted }
            if let fitted = fitted(item.scrollEdgeAppearance) { item.scrollEdgeAppearance = fitted }
        }

        /// Nil when it fits already, which also ends the round that setting it starts.
        private func fitted(_ appearance: UITabBarAppearance?) -> UITabBarAppearance? {
            guard let appearance, itemWidth > 0, appearance.stackedItemPositioning != .centered || appearance.stackedItemWidth != itemWidth
                    || appearance.stackedLayoutAppearance.selected.iconColor != chosen else { return nil }
            let fitted = appearance.copy() as! UITabBarAppearance
            fitted.stackedItemPositioning = .centered
            fitted.stackedItemWidth = itemWidth
            fitted.stackedItemSpacing = 0.01
            for layout in [fitted.stackedLayoutAppearance, fitted.inlineLayoutAppearance, fitted.compactInlineLayoutAppearance] {
                layout.normal.iconColor = .label
                layout.normal.titleTextAttributes[.foregroundColor] = UIColor.label
                layout.selected.iconColor = chosen
                layout.selected.titleTextAttributes[.foregroundColor] = chosen
            }
            for state in [fitted.stackedLayoutAppearance.normal, fitted.stackedLayoutAppearance.selected] { state.titleTextAttributes[.font] = Self.font }
            return fitted
        }

        /// The mini player above turns light or dark with the bar.
        private func report() {
            let dark = traitCollection.userInterfaceStyle == .dark
            guard window != nil, FloatingBarLook.shared.dark != dark else { return }
            withAnimation(FloatingBarLook.shared.dark == nil || UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.25)) { FloatingBarLook.shared.dark = dark }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private static let font = UIFont.systemFont(ofSize: 10, weight: .medium)
        private static let inner: CGFloat = 4
        /// iOS 26's height, and how far down its tabs sit in it.
        private static let tall: CGFloat = 62, drop: CGFloat = 6
        /// How much further down icons without names sit, to stand in the middle.
        private static let namelessDrop: CGFloat = 7

        private static func nameWidth(_ item: UITabBarItem) -> CGFloat {
            max(28, ((item.title ?? "") as NSString).size(withAttributes: [.font: font]).width.rounded(.up))
        }

        /// Each tab as wide as its name asks, the room left over shared out evenly, as iOS 26 does.
        private static func widths(_ items: [UITabBarItem], in room: CGFloat) -> [CGFloat] {
            let ends = [0, items.count - 1]
            // The capsule's ends are round, so the first and the last take a little more.
            let wanted = items.indices.map { nameWidth(items[$0]) + (ends.contains($0) ? 10 : 0) }
            let least = items.indices.map { min(ends.contains($0) ? 62 : 44, room / CGFloat(items.count)) }
            var low = -room, high = room
            for _ in 0..<24 {
                let middle = (low + high) / 2
                if items.indices.reduce(0, { $0 + max(least[$1], wanted[$1] + middle) }) > room { high = middle } else { low = middle }
            }
            return items.indices.map { max(least[$0], wanted[$0] + low) }
        }

        /// The bar puts its tabs back in equal places whenever it lays itself out; they return to their seats before they are drawn.
        private func seat(_ buttons: [UIView]) {
            guard seatWatches.isEmpty || seats.map(\.button) != buttons else { return }
            seatWatches = buttons.flatMap { button in
                [button.observe(\.frame) { [weak self] button, _ in MainActor.assumeIsolated { self?.settle(button) } },
                 button.observe(\.center) { [weak self] button, _ in MainActor.assumeIsolated { self?.settle(button) } }]
            }
        }

        private func settle(_ button: UIView) {
            guard let bar = superview, bar.bounds.width == seatedWidth, bar.traitCollection.verticalSizeClass != .compact,
                  let seat = seats.first(where: { $0.button === button })?.frame, button.frame != seat else { return }
            UIView.performWithoutAnimation { button.frame = seat }
        }

        /// The capsule is taller than the tabs in it: a touch on its edge goes to the tab it is over.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard glass.frame.contains(point) else { return nil }
            return seats.first { $0.frame.minX <= point.x && point.x < $0.frame.maxX }?.button
        }

        /// Turned, or the bar changed height.
        override func layoutSubviews() {
            super.layoutSubviews()
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

        func place() {
            guard let bar = superview as? UITabBar, bar.bounds.width > 0, let items = bar.items, !items.isEmpty else { return }
            let inner = Self.inner, margin = FloatingTabBar.margin
            let room = bar.bounds.width - bar.safeAreaInsets.left - bar.safeAreaInsets.right - 2 * (margin + inner)
            FloatingBarLook.shared.bar = bar
            itemWidth = min(130, (room / CGFloat(items.count)).rounded(.down))
            watch(bar)
            fit(bar)
            watched.forEach(fit)
            bar.layoutIfNeeded()
            let buttons = bar.subviews.filter { $0 is UIControl && !$0.isHidden && $0.bounds.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }
            guard let first = buttons.first, let last = buttons.last else { return }
            let height: CGFloat, capsule: CGRect
            if bar.traitCollection.verticalSizeClass != .compact, buttons.count == items.count {
                height = Self.tall
                capsule = CGRect(x: margin, y: 0, width: bar.bounds.width - 2 * margin, height: height)
                seat(buttons)
                var x = margin + inner
                // With the names off the system still leaves their room under the icons, which then sat high (#10318).
                let nameless = items.allSatisfy { ($0.title ?? "").isEmpty }
                let top = Self.drop + (nameless ? Self.namelessDrop : 0)
                seatedWidth = bar.bounds.width
                seats = zip(buttons, Self.widths(items, in: room)).map { button, width in
                    defer { x += width }
                    return (button, CGRect(x: x, y: top, width: width, height: 48))
                }
                buttons.forEach(settle)
            } else {
                seats = []
                seatWatches = []
                height = 42
                let left = max(margin, first.frame.minX - inner), right = min(bar.bounds.width - margin, last.frame.maxX + inner)
                capsule = CGRect(x: left, y: (first.frame.midY - height / 2).rounded(), width: right - left, height: height)
            }
            UIView.performWithoutAnimation { glass.frame = capsule }
            guard let selected = bar.selectedItem, let index = items.firstIndex(of: selected), buttons.indices.contains(index) else {
                highlight.isHidden = true
                return
            }
            var button = buttons[index].frame
            if !seats.isEmpty {
                // Wide enough that its round ends clear the name, reaching a little past the tab's own place if need be.
                let name = Self.nameWidth(selected)
                let wide = max(button.width, name + 2 * min(14, max(8, button.width - name - 2)))
                button = button.insetBy(dx: (button.width - wide) / 2, dy: 0)
            }
            let left = max(button.minX, capsule.minX + inner), right = min(button.maxX, capsule.maxX - inner)
            let mark = CGRect(x: left, y: capsule.minY + inner, width: right - left, height: height - 2 * inner)
            guard highlight.frame != mark || highlight.isHidden else { return }
            let slides = placed && !highlight.isHidden && !UIAccessibility.isReduceMotionEnabled && window != nil
            highlight.isHidden = false
            placed = true
            let move = { [highlight] in highlight.frame = mark; highlight.layer.cornerRadius = mark.height / 2 }
            if slides {
                UIView.animate(springDuration: 0.4, bounce: 0.18, options: [.beginFromCurrentState, .allowUserInteraction], animations: move)
                // It swells a little on its way, like a drop.
                let swell = CAKeyframeAnimation(keyPath: "transform.scale")
                swell.values = [1, 1.12, 1]
                swell.keyTimes = [0, 0.4, 1]
                swell.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
                swell.duration = 0.42
                highlight.layer.add(swell, forKey: "swell")
            } else {
                UIView.performWithoutAnimation(move)
            }
        }
    }
}

/// A capsule of glass before iOS 26: the page behind it lightly blurred and kept vivid under a bright, clean tint, a thin
/// rim of light, and a wide, faint shadow around it, never under it, so the glass stays clear.
///
/// The system's materials are all blurred to fog and greyed. A blur stopped partway in is the public way to a clearer one,
/// and costs no more than a whole one. It is set again when the app comes back or changes between light and dark.
final class GlassPlateView: UIView {
    private let blur = UIVisualEffectView(effect: nil)
    private var hold: UIViewPropertyAnimator?
    private let tint = UIView()
    private let edge = UIImageView()
    /// Room around the capsule for its shadow.
    private static let spread: CGFloat = 44
    private static var drawn: [String: UIImage] = [:]

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        blur.clipsToBounds = true
        tint.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 0.26) : UIColor(white: 1, alpha: 0.62) }
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blur.contentView.addSubview(tint)
        addSubview(blur)
        addSubview(edge)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GlassPlateView, _) in view.setNeedsLayout(); view.holdBlur() }
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification, UIAccessibility.reduceTransparencyStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(holdBlur), name: name, object: nil)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 0, bounds.width >= bounds.height else { return }
        blur.frame = bounds
        blur.layer.cornerRadius = bounds.height / 2
        tint.frame = blur.contentView.bounds
        edge.frame = bounds.insetBy(dx: -Self.spread, dy: -Self.spread)
        edge.image = Self.edge(height: bounds.height, dark: traitCollection.userInterfaceStyle == .dark, scale: traitCollection.displayScale)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        holdBlur()
    }

    @objc private func holdBlur() {
        hold?.stopAnimation(true)
        hold = nil
        blur.effect = nil
        guard window != nil else { return }
        let whole = UIBlurEffect(style: .systemUltraThinMaterial)
        guard !UIAccessibility.isReduceTransparencyEnabled else { blur.effect = whole; return }
        let hold = UIViewPropertyAnimator(duration: 1, curve: .linear) { [blur] in blur.effect = whole }
        hold.fractionComplete = traitCollection.userInterfaceStyle == .dark ? 0.3 : 0.4
        self.hold = hold
        // Ended where it stands once it has been drawn, so no animation is left behind to keep the app busy. Kept until
        // then even when the bar goes first: UIKit ends the app over a paused animator released unfinished (99bb3070e7bd).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard hold.state == .active else { return }
            hold.stopAnimation(false)
            hold.finishAnimation(at: .current)
            self?.hold = nil
        }
    }

    /// Everything on the glass but the blur, in one picture whose middle stretches.
    private static func edge(height: CGFloat, dark: Bool, scale: CGFloat) -> UIImage {
        let key = "\(height)|\(dark)|\(scale)"
        if let image = drawn[key] { return image }
        let cap = spread + (height / 2).rounded(.up)
        let size = CGSize(width: cap * 2 + 2, height: height + spread * 2)
        let capsule = CGRect(x: spread, y: spread, width: size.width - spread * 2, height: height)
        let path = UIBezierPath(roundedRect: capsule, cornerRadius: height / 2).cgPath
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { drawing in
            let context = drawing.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            func gradient(_ stops: [(CGFloat, CGFloat)]) -> CGGradient {
                CGGradient(colorsSpace: space, colors: stops.map { UIColor(white: 1, alpha: $0.1).cgColor } as CFArray, locations: stops.map(\.0))!
            }
            let top = CGPoint(x: 0, y: capsule.minY), bottom = CGPoint(x: 0, y: capsule.maxY)
            // The shadow, outside the capsule only.
            context.saveGState()
            context.addRect(CGRect(origin: .zero, size: size))
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.setShadow(offset: CGSize(width: 0, height: 8), blur: 36, color: UIColor(white: 0, alpha: dark ? 0.32 : 0.12).cgColor)
            context.addPath(path)
            context.setFillColor(UIColor.black.cgColor)
            context.fillPath()
            context.restoreGState()
            // Light from above, on the glass.
            context.saveGState()
            context.addPath(path)
            context.clip()
            context.drawLinearGradient(gradient(dark ? [(0, 0.05), (0.5, 0)] : [(0, 0.12), (0.5, 0)]), start: top, end: bottom, options: [])
            context.restoreGState()
            // The rim, bright at the top, faint at the middle, catching some light again at the bottom.
            context.saveGState()
            context.addPath(UIBezierPath(roundedRect: capsule.insetBy(dx: 0.5, dy: 0.5), cornerRadius: height / 2 - 0.5).cgPath)
            context.setLineWidth(1)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(gradient(dark ? [(0, 0.3), (0.5, 0.08), (1, 0.18)] : [(0, 0.9), (0.5, 0.35), (1, 0.75)]), start: top, end: bottom, options: [])
            context.restoreGState()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: size.height / 2 - 0.5, left: cap, bottom: size.height / 2 - 0.5, right: cap), resizingMode: .stretch)
        drawn[key] = image
        return image
    }
}

private struct GlassPlate: UIViewRepresentable {
    func makeUIView(context: Context) -> GlassPlateView { GlassPlateView() }
    func updateUIView(_ view: GlassPlateView, context: Context) {}
}

/// Light or dark for the floating tab bar and the mini player: some pages paint themselves (`barsColorScheme`), whatever
/// the setting. SwiftUI's own `toolbarColorScheme` turns only the chosen tab's ink before iOS 26, not the bar.
@MainActor @Observable final class FloatingBarLook {
    static let shared = FloatingBarLook()
    fileprivate(set) var dark: Bool?
    /// What the page on screen paints itself in; nil for one that follows the app.
    private(set) var page: ColorScheme?
    @ObservationIgnored fileprivate weak var bar: UITabBar? { didSet { if bar !== oldValue { turn() } } }
    @ObservationIgnored fileprivate weak var tabs: UITabBarController?
    /// The pages on screen that have a say, the latest to appear last. A page under another, or in another tab, has left the window.
    @ObservationIgnored private var pages: [Weak] = []
    private struct Weak { weak var page: FloatingBarInk.Marker? }

    fileprivate func came(_ page: FloatingBarInk.Marker) {
        pages.removeAll { $0.page == nil || $0.page === page }
        pages.append(Weak(page: page))
        turn()
    }

    fileprivate func left(_ page: FloatingBarInk.Marker) {
        pages.removeAll { $0.page == nil || $0.page === page }
        turn()
    }

    /// iOS 18 fades from one tab to the next, and the one left stays in the window until then: the bar kept its dark look
    /// over a light page for over half a second, then snapped (#10297).
    private func isLeaving(_ page: UIView) -> Bool {
        guard let tabs, let all = tabs.viewIfLoaded, let open = tabs.selectedViewController?.viewIfLoaded else { return false }
        return page.isDescendant(of: all) && !page.isDescendant(of: open)
    }

    fileprivate func turn() {
        let style = pages.last { $0.page.map { !isLeaving($0) } ?? false }?.page?.style ?? .unspecified
        let scheme: ColorScheme? = style == .unspecified ? nil : style == .dark ? .dark : .light
        let turns = page != scheme
        if turns { page = scheme }
        guard let bar, bar.overrideUserInterfaceStyle != style else { return }
        // Set again with no fade when SwiftUI only cleared it. A new page's look fades in: it used to snap (#10710).
        guard turns, bar.window != nil, !UIAccessibility.isReduceMotionEnabled else { bar.overrideUserInterfaceStyle = style; return }
        UIView.transition(with: bar, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
            bar.overrideUserInterfaceStyle = style
        }
    }
}

/// Lies in a page that paints itself, and says so while it is on screen.
struct FloatingBarInk: UIViewRepresentable {
    let scheme: ColorScheme?

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        let style: UIUserInterfaceStyle = scheme.map { $0 == .dark ? .dark : .light } ?? .unspecified
        guard view.style != style else { return }
        view.style = style
        if view.window != nil { FloatingBarLook.shared.turn() }
    }

    final class Marker: UIView {
        fileprivate var style = UIUserInterfaceStyle.unspecified
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { FloatingBarLook.shared.came(self) } else { FloatingBarLook.shared.left(self) }
        }
    }
}

private struct FloatingBarGlass: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background { GlassPlate() }.environment(\.colorScheme, FloatingBarLook.shared.dark.map { $0 ? .dark : .light } ?? scheme)
    }
}

extension View {
    /// The mini player's capsule: the tab bar's own glass where that floats (`FloatingTabBar`), the system's elsewhere.
    @ViewBuilder func floatingBarGlass() -> some View {
        if FloatingTabBar.inUse { modifier(FloatingBarGlass()) } else { glassSurface(.regular.interactive(), in: Capsule()) }
    }
}
#endif

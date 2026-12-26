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

    func updateUIView(_ view: Anchor, context: Context) { view.attachSoon() }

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
                let room: CGFloat = window.safeAreaInsets.bottom == 0 ? 10 : 0
                if tabs.additionalSafeAreaInsets.bottom != room { tabs.additionalSafeAreaInsets.bottom = room }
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
        private var itemWidth: CGFloat = 0
        private var watched: [UITabBarItem] = []
        private var watches: [NSKeyValueObservation] = []

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(glass)
            highlight.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.08) }
            addSubview(highlight)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// Each page gives the bar and its tab an appearance of its own as it comes up (`toolbarBackground`), with the
        /// system's spacing, and the tab's wins over the bar's. Both are fitted as they are set, before they are drawn.
        private func watch(_ bar: UITabBar) {
            guard watches.isEmpty || watched != bar.items ?? [] else { return }
            watched = bar.items ?? []
            watches = [bar.observe(\.standardAppearance) { [weak self] bar, _ in MainActor.assumeIsolated { self?.fit(bar) } },
                       bar.observe(\.scrollEdgeAppearance) { [weak self] bar, _ in MainActor.assumeIsolated { self?.fit(bar) } }]
            // The highlight sets off with the tap, before the page it opens is built.
            watches.append(bar.observe(\.selectedItem) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } })
            for item in watched {
                watches.append(item.observe(\.standardAppearance) { [weak self] item, _ in MainActor.assumeIsolated { self?.fit(item) } })
                watches.append(item.observe(\.scrollEdgeAppearance) { [weak self] item, _ in MainActor.assumeIsolated { self?.fit(item) } })
            }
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
            guard let appearance, itemWidth > 0, appearance.stackedItemPositioning != .centered || appearance.stackedItemWidth != itemWidth else { return nil }
            let fitted = appearance.copy() as! UITabBarAppearance
            fitted.stackedItemPositioning = .centered
            fitted.stackedItemWidth = itemWidth
            fitted.stackedItemSpacing = 0.01
            for layout in [fitted.stackedLayoutAppearance, fitted.inlineLayoutAppearance, fitted.compactInlineLayoutAppearance] {
                layout.normal.iconColor = .label
                layout.normal.titleTextAttributes[.foregroundColor] = UIColor.label
            }
            return fitted
        }

        /// Turned, or the bar changed height.
        override func layoutSubviews() {
            super.layoutSubviews()
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

        func place() {
            guard let bar = superview as? UITabBar, bar.bounds.width > 0, let items = bar.items, !items.isEmpty else { return }
            let inner: CGFloat = 4
            let room = bar.bounds.width - bar.safeAreaInsets.left - bar.safeAreaInsets.right - 2 * (FloatingTabBar.margin + inner)
            let width = min(130, (room / CGFloat(items.count)).rounded(.down))
            itemWidth = width
            watch(bar)
            fit(bar)
            watched.forEach(fit)
            bar.layoutIfNeeded()
            let buttons = bar.subviews.filter { $0 is UIControl && !$0.isHidden && $0.bounds.width > 0 }.sorted { $0.frame.minX < $1.frame.minX }
            guard let first = buttons.first, let last = buttons.last else { return }
            let height: CGFloat = first.bounds.height > 40 ? 58 : 42
            let left = max(FloatingTabBar.margin, first.frame.minX - inner), right = min(bar.bounds.width - FloatingTabBar.margin, last.frame.maxX + inner)
            let capsule = CGRect(x: left, y: (first.frame.midY - height / 2).rounded(), width: right - left, height: height)
            UIView.performWithoutAnimation { glass.frame = capsule }
            guard let selected = bar.selectedItem, let index = items.firstIndex(of: selected), buttons.indices.contains(index) else {
                highlight.isHidden = true
                return
            }
            let button = buttons[index].frame
            let mark = CGRect(x: max(button.minX, capsule.minX + inner), y: capsule.minY + inner,
                              width: min(button.maxX, capsule.maxX - inner) - max(button.minX, capsule.minX + inner), height: height - 2 * inner)
            guard highlight.frame != mark || highlight.isHidden else { return }
            let slides = placed && !highlight.isHidden && !UIAccessibility.isReduceMotionEnabled && window != nil
            highlight.isHidden = false
            placed = true
            let move = { [highlight] in highlight.frame = mark; highlight.layer.cornerRadius = mark.height / 2 }
            if slides {
                UIView.animate(springDuration: 0.4, bounce: 0.18, options: [.beginFromCurrentState, .allowUserInteraction], animations: move)
            } else {
                UIView.performWithoutAnimation(move)
            }
        }
    }
}

/// A capsule of glass before iOS 26: the page behind it blurred and kept vivid, a bright rim that thins out toward the
/// middle, light falling on its top, and a soft shadow around it, never under it, so the glass stays clear.
final class GlassPlateView: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let tint = UIView()
    private let edge = UIImageView()
    /// Room around the capsule for its shadow.
    private static let spread: CGFloat = 26
    private static var drawn: [String: UIImage] = [:]

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        blur.clipsToBounds = true
        tint.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.08, green: 0.08, blue: 0.095, alpha: 0.18) : UIColor(white: 1, alpha: 0.14) }
        tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blur.contentView.addSubview(tint)
        addSubview(blur)
        addSubview(edge)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GlassPlateView, _) in view.setNeedsLayout() }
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
            // The shadow and a hairline, outside the capsule only.
            context.saveGState()
            context.addRect(CGRect(origin: .zero, size: size))
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.setShadow(offset: CGSize(width: 0, height: 5), blur: 20, color: UIColor(white: 0, alpha: dark ? 0.4 : 0.16).cgColor)
            context.addPath(path)
            context.setFillColor(UIColor.black.cgColor)
            context.fillPath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.addPath(path)
            context.setStrokeColor(UIColor(white: 0, alpha: dark ? 0.35 : 0.08).cgColor)
            context.setLineWidth(1)
            context.strokePath()
            context.restoreGState()
            // Light from above, on the glass.
            context.saveGState()
            context.addPath(path)
            context.clip()
            context.drawLinearGradient(gradient(dark ? [(0, 0.07), (0.5, 0)] : [(0, 0.28), (0.5, 0)]), start: top, end: bottom, options: [])
            context.restoreGState()
            // The rim, bright at the top, faint at the middle, catching some light again at the bottom.
            context.saveGState()
            context.addPath(UIBezierPath(roundedRect: capsule.insetBy(dx: 0.5, dy: 0.5), cornerRadius: height / 2 - 0.5).cgPath)
            context.setLineWidth(1)
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(gradient(dark ? [(0, 0.38), (0.5, 0.1), (1, 0.2)] : [(0, 0.95), (0.5, 0.4), (1, 0.7)]), start: top, end: bottom, options: [])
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

extension View {
    /// The mini player's capsule: the tab bar's own glass where that floats (`FloatingTabBar`), the system's elsewhere.
    @ViewBuilder func floatingBarGlass() -> some View {
        if FloatingTabBar.inUse { background { GlassPlate() } } else { glassSurface(.regular.interactive(), in: Capsule()) }
    }
}
#endif

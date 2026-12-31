#if os(macOS)
import SwiftUI
import QuartzCore

// How the Mac moves from one thing to the next. A page being opened keeps the main thread busy just when something has to
// move, so nothing here is a SwiftUI animation: each is handed to the system's render server once, and it draws every frame
// whatever the app is doing. Only places, sizes of one layer and opacity change; no view is laid out again on the way.

@MainActor enum MacMotion {
    static let curve = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
    static let flight = 0.38, page = 0.36, slide = 0.25, fade = 0.2
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func disablingActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

// MARK: Covers in flight

/// Carries a cover over the window from one place to another. Frames are in the window's content, y down (SwiftUI's `.global`).
@MainActor final class MacCoverFlights {
    static let shared = MacCoverFlights()
    enum Fade { case none, away, back }
    fileprivate weak var stage: MacFlightView?
    private var current: (layer: CALayer, picture: CGImage, landed: () -> Void)?

    /// False when it can't fly (Reduce Motion, no window): `landed` isn't called then.
    /// `panel`: a card with its own surface, whose panel grows while what is on it keeps its size and its corner.
    @discardableResult
    func fly(_ picture: CGImage, from: CGRect, radius: CGFloat, to: CGRect, radius end: CGFloat, fade: Fade = .none, panel: NSColor? = nil, landed: @escaping () -> Void = {}) -> Bool {
        guard !MacMotion.reduced, let stage, stage.window != nil, from.width > 1, to.width > 1 else { return false }
        // Turned round on its way: it goes on from where it is.
        var from = from, opacity: Float?
        if let current {
            if let seen = current.layer.presentation(), current.picture === picture { from = stage.global(seen.frame); opacity = seen.opacity }
            finish(current.layer, dissolves: false)
        }
        let layer = CALayer()
        layer.contents = picture
        layer.contentsGravity = .resizeAspectFill
        if let panel {
            layer.backgroundColor = panel.cgColor
            // The layers here are y down, and a gravity is named as if they weren't.
            layer.contentsGravity = .bottomLeft
            layer.contentsScale = CGFloat(picture.width) / max(1, fade == .away ? from.width : to.width)
        }
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        layer.minificationFilter = .trilinear
        let start = stage.local(from), goal = stage.local(to)
        MacMotion.disablingActions {
            layer.frame = goal
            layer.cornerRadius = end
            layer.opacity = fade == .away ? 0 : 1
            stage.sky.addSublayer(layer)
        }
        func step(_ key: String, _ a: Any, _ b: Any) -> CABasicAnimation {
            let step = CABasicAnimation(keyPath: key)
            step.fromValue = a; step.toValue = b
            return step
        }
        var steps: [CAAnimation] = [
            step("position", NSValue(point: CGPoint(x: start.midX, y: start.midY)), NSValue(point: CGPoint(x: goal.midX, y: goal.midY))),
            step("bounds", NSValue(rect: CGRect(origin: .zero, size: start.size)), NSValue(rect: CGRect(origin: .zero, size: goal.size))),
            step("cornerRadius", radius, end)
        ]
        if fade != .none {
            let change = CAKeyframeAnimation(keyPath: "opacity")
            change.values = fade == .away ? [opacity ?? 1, opacity ?? 1, 0] : [opacity ?? 0, 1, 1]
            change.keyTimes = fade == .away ? [0, 0.12, 0.8] : [0, 0.35, 1]
            change.fillMode = .forwards
            steps.append(change)
        }
        let group = CAAnimationGroup()
        group.animations = steps
        group.duration = MacMotion.flight
        group.timingFunction = MacMotion.curve
        current = (layer, picture, landed)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak layer] in MainActor.assumeIsolated { if let layer { self?.finish(layer, dissolves: true) } } }
        layer.add(group, forKey: "flight")
        CATransaction.commit()
        return true
    }

    private func finish(_ layer: CALayer, dissolves: Bool) {
        guard let current, current.layer === layer else { return }
        self.current = nil
        current.landed()
        guard dissolves, layer.opacity > 0 else { MacMotion.disablingActions { layer.removeFromSuperlayer() }; return }
        // The real cover stands under it by now, with its badges and its light: the flown one melts into it.
        let melt = CABasicAnimation(keyPath: "opacity")
        melt.fromValue = 1; melt.toValue = 0
        melt.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.03
        melt.duration = 0.12
        melt.fillMode = .both
        melt.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { MacMotion.disablingActions { layer.removeFromSuperlayer() } } }
        layer.add(melt, forKey: "melt")
        CATransaction.commit()
    }

    /// Most of a cover can be seen, so something can leave it or come back to it.
    fileprivate func sees(_ frame: CGRect) -> Bool {
        guard let stage, frame.width > 1, frame.height > 1 else { return false }
        let seen = frame.intersection(stage.global(stage.bounds))
        return !seen.isNull && seen.width * seen.height >= frame.width * frame.height * 0.4
    }
}

/// Over the whole window. It takes no clicks.
struct MacFlightLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MacFlightView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

private final class MacFlightView: NSView {
    /// The covers' parent, y down.
    let sky = CALayer()
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        sky.isGeometryFlipped = true
        layer?.addSublayer(sky)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); MacMotion.disablingActions { sky.frame = bounds } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MacCoverFlights.shared.stage = self }
    }
    /// Where this view starts in the window's content.
    private var origin: CGPoint {
        frameInContent.origin
    }
    func local(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: -origin.x, dy: -origin.y) }
    func global(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: origin.x, dy: origin.y) }
}

private extension NSView {
    /// This view in its window's content, y down, as SwiftUI's `.global`.
    var frameInContent: CGRect {
        guard let content = window?.contentView else { return .zero }
        let frame = convert(bounds, to: content)
        return content.isFlipped ? frame : CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// One cover that can open a page. A link hands it to its label, the cover in there marks itself (`zoomCover`), and the page
/// opens from it: into its own cover (`coverLanding`), or opening out over the page when it has none. Without a picture, out
/// of sight or with Reduce Motion the page only fades in.
@MainActor @Observable final class CoverZoom {
    /// The picture the cover shows, handed over by whatever draws it.
    @ObservationIgnored var picture: CGImage?
    /// The same, large, for a small cover that grows a lot.
    @ObservationIgnored var large: CGImage?
    /// A card without a picture draws itself when it is needed (`growsIntoPage`), and says what its panel looks like.
    @ObservationIgnored fileprivate var drawing: ((CGSize) -> CGImage?)?
    @ObservationIgnored fileprivate var panel: NSColor?
    fileprivate var flies: Bool { picture != nil || drawing != nil }
    @ObservationIgnored fileprivate var place: (@MainActor () -> CGRect)?
    @ObservationIgnored fileprivate var radius: CGFloat = 0
    @ObservationIgnored fileprivate var landing: (frame: CGRect, radius: CGFloat)?
    /// The page it opens, from the moment the page is built until it goes.
    @ObservationIgnored private var route: UUID?
    @ObservationIgnored private var coming = false
    /// Where the cover stood when its page was opened. A reader folds the sidebar away, which moves the cover before it flies.
    @ObservationIgnored private var start: CGRect?
    /// The cover is on its way back to its place, which stays empty until then.
    fileprivate private(set) var away = false
    private var arrivals = 0
    /// The page's own cover waits for the one that is flying to it.
    var waits: Bool { _ = arrivals; return coming }

    /// The page is about to be built. Asked again whenever SwiftUI builds it anew; only the first time counts.
    func prepare(_ page: UUID) {
        guard route != page else { return }
        route = page
        landing = nil
        coming = flies && !MacMotion.reduced
        start = coming ? place?() : nil
    }

    fileprivate func arrive(over page: CGRect) {
        guard coming else { return }
        guard let start = start ?? place?(), MacCoverFlights.shared.sees(start), let picture = large ?? picture ?? drawing?(start.size) else { arrived(); return }
        let flies = if let landing, MacCoverFlights.shared.sees(landing.frame) {
            MacCoverFlights.shared.fly(picture, from: start, radius: radius, to: landing.frame, radius: landing.radius) { [weak self] in self?.arrived() }
        } else {
            MacCoverFlights.shared.fly(picture, from: start, radius: radius, to: fit(picture, in: page), radius: radius, fade: .away, panel: panel) { [weak self] in self?.arrived() }
        }
        if !flies { arrived() }
    }
    private func arrived() { coming = false; arrivals += 1 }

    fileprivate func leave(from page: CGRect) {
        route = nil
        guard !MacMotion.reduced, flies else { return }
        let landing = landing
        // The page scrolled its cover away: there is nothing to go back from.
        if let landing, !MacCoverFlights.shared.sees(landing.frame) { return }
        // Once the list is back in its place.
        DispatchQueue.main.async {
            guard let end = self.place?(), MacCoverFlights.shared.sees(end), let picture = self.large ?? self.picture ?? self.drawing?(end.size) else { return }
            self.away = MacCoverFlights.shared.fly(picture, from: landing?.frame ?? self.fit(picture, in: page), radius: landing?.radius ?? self.radius,
                                                   to: end, radius: self.radius, fade: landing == nil ? .back : .none, panel: self.panel) { [weak self] in self?.away = false }
        }
    }

    /// The picture whole in the page, for a page with no cover of its own. A card becomes the page.
    private func fit(_ picture: CGImage, in page: CGRect) -> CGRect {
        if self.picture == nil { return page }
        let scale = min(page.width / CGFloat(max(1, picture.width)), page.height / CGFloat(max(1, picture.height)))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        return CGRect(x: page.midX - size.width / 2, y: page.midY - size.height / 2, width: size.width, height: size.height)
    }
}

extension EnvironmentValues {
    /// The cover around a picture, for the picture to hand itself to.
    @Entry var coverPicture: CoverZoom? = nil
    /// The cover this page was opened from.
    @Entry var coverLanding: CoverZoom? = nil
    /// The card is drawn to fly, over a panel that grows: it leaves its own surface out.
    @Entry var cardFlies = false
}

extension View {
    /// The page's own cover, which the one that opened the page becomes.
    func coverLanding(cornerRadius: CGFloat) -> some View { modifier(CoverLanding(cornerRadius: cornerRadius)) }
    /// On every page: one a level down slides in from the right and Back slides it away again, as in System Settings. One
    /// opened from a cover fades in instead, while its cover flies in and back.
    func macPage(from cover: CoverZoom? = nil, fades: Bool = true) -> some View {
        environment(\.coverLanding, cover).background { MacPageMark(cover: cover, fades: fades) }
    }
}

/// `zoomCover` on the Mac.
struct MacCoverMark: ViewModifier {
    let zoom: CoverZoom, cornerRadius: CGFloat
    func body(content: Content) -> some View {
        content
            .environment(\.coverPicture, zoom)
            .opacity(zoom.away ? 0 : 1)
            .background {
                // Asked for its place when the page opens or closes, and never while it scrolls.
                GeometryReader { proxy in
                    Color.clear.onAppear {
                        zoom.place = { proxy.frame(in: .global) }
                        zoom.radius = cornerRadius
                    }
                }
            }
    }
}

/// A card that opens a page and has no cover: the card itself grows into the page, and the page goes back into it. It is drawn
/// once, when it is clicked or returned to.
struct MacGrowingCard<Card: View>: View {
    let card: Card, cornerRadius: CGFloat, hasPanel: Bool
    @Environment(\.self) private var environment
    var body: some View {
        if let zoom = environment.coverZoom {
            let _ = prepare(zoom)
            card.modifier(MacCoverMark(zoom: zoom, cornerRadius: cornerRadius))
        } else {
            card
        }
    }
    private func prepare(_ zoom: CoverZoom) {
        let dark = environment.colorScheme == .dark
        zoom.panel = hasPanel ? NSColor(white: dark ? 0.17 : 0.98, alpha: 1) : nil
        zoom.drawing = { [card, environment] size in
            let renderer = ImageRenderer(content: card.frame(width: size.width, height: size.height)
                .environment(\.coverZoom, nil).environment(\.iconActive, false).environment(\.cardFlies, true).environment(\.self, environment))
            renderer.scale = 2
            return renderer.cgImage
        }
    }
}

/// The large book of a comic's or novel's page: where the page's cover lands, and what its reader opens from.
struct MacBookCover: ViewModifier {
    let reader: CoverZoom, picture: CGImage?
    func body(content: Content) -> some View {
        let _ = reader.picture = picture
        content.modifier(MacCoverMark(zoom: reader, cornerRadius: 4)).coverLanding(cornerRadius: 4)
    }
}

private struct CoverLanding: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.coverLanding) private var zoom
    func body(content: Content) -> some View {
        content
            .opacity(zoom?.waits == true ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { zoom?.landing = ($0, cornerRadius) }
    }
}

@MainActor enum MacPages {
    /// Back was chosen just now, so the page that goes returns its cover.
    static var goesBack = false { didSet { since = CACurrentMediaTime() } }
    private static var since = 0.0
    fileprivate static func takesBack() -> Bool { defer { goesBack = false }; return goesBack && CACurrentMediaTime() - since < 1.5 }
    /// Which way the stack is going, from the moment its path changes until the page shows.
    enum Way { case across, deeper, back }
    static var way = Way.across { didSet { set = CACurrentMediaTime() } }
    private static var set = 0.0, slid = 0.0
    /// The page on screen came from a cover, so it fades away as it came.
    private static var topHasCover = false
    /// Pages are sliding: what a page fills in meanwhile must not cut that short.
    fileprivate static var slides: Bool { CACurrentMediaTime() - slid < MacMotion.page }

    /// A page has come into the window: pushed, returned to, or another section's.
    fileprivate static func turn(_ page: NSView, hasCover: Bool) {
        let way = CACurrentMediaTime() - set < 1.5 ? way : .across
        self.way = .across
        let fades = way == .across || (way == .back ? topHasCover : hasCover)
        topHasCover = hasCover
        if !fades, !MacMotion.reduced { slide(page, back: way == .back) } else if !slides { fade(page, column: true) }
    }
    private static func slide(_ view: NSView, back: Bool) {
        guard let layer = host(view, column: true) else { return }
        let push = CATransition()
        push.type = .push
        push.subtype = back ? .fromLeft : .fromRight
        push.duration = MacMotion.page
        push.timingFunction = MacMotion.curve
        layer.add(push, forKey: "crossfade")
        slid = CACurrentMediaTime()
    }
    fileprivate static func fade(_ view: NSView, column: Bool) {
        guard let layer = host(view, column: column) else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = MacMotion.fade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(fade, forKey: "crossfade")
    }
    /// SwiftUI keeps each AppKit view in a wrapper of its own; what moves is the hosting view around it, with all it draws, or
    /// the whole detail column's: the last one inside the split view. Looked for from the page that came, as a view of the
    /// stack's own leaves the window with the stack's first page.
    private static func host(_ view: NSView, column: Bool) -> CALayer? {
        guard view.window != nil else { return nil }
        let around = sequence(first: view, next: \.superview).prefix { !($0 is NSSplitView) }
            .filter { String(describing: type(of: $0)).hasPrefix("NSHostingView") }
        return (column ? around.last : around.first)?.layer
    }
}

/// The stack puts a new page into the window a moment after its path changed, so the page itself says when.
private struct MacPageMark: NSViewRepresentable {
    let cover: CoverZoom?
    let fades: Bool
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_ view: Mark, context: Context) { view.cover = cover; view.fades = fades }

    final class Mark: NSView {
        var cover: CoverZoom?
        var fades = true
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            if fades { MacPages.turn(self, hasCover: cover?.flies == true) }
            // Not from inside this pass: the page is still being placed.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.cover?.arrive(over: self.frameInContent)
            }
        }
        override func viewWillMove(toWindow next: NSWindow?) {
            super.viewWillMove(toWindow: next)
            guard next == nil, window != nil, let cover, MacPages.takesBack() else { return }
            cover.leave(from: frameInContent)
        }
    }
}

// MARK: Fades

extension View {
    /// What this shows fades into what it shows next, when `value` changes: the column (or window) it is in fades, over a
    /// picture of how it looked, so neither page is drawn again on the way.
    func macCrossfade(_ value: some Equatable, column: Bool = false) -> some View { background { MacCrossfade(value: value, column: column) } }
}

private struct MacCrossfade<Value: Equatable>: NSViewRepresentable {
    let value: Value
    /// The detail column, whose pages fade too.
    let column: Bool
    final class Memory { var value: Value?; init() {} }
    func makeCoordinator() -> Memory { Memory() }
    func makeNSView(context: Context) -> NSView {
        let view = Clear()
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        defer { context.coordinator.value = value }
        if let before = context.coordinator.value, before != value, column || !MacPages.slides { MacPages.fade(view, column: column) }
    }
    private final class Clear: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
}

// MARK: The selected row

struct MacSelection: Equatable {
    let id: String
    let bounds: Anchor<CGRect>
}

private struct MacSelections: PreferenceKey {
    static let defaultValue: [String: MacSelection] = [:]
    static func reduce(value: inout [String: MacSelection], nextValue: () -> [String: MacSelection]) { value.merge(nextValue()) { $1 } }
}

extension View {
    /// One of a list's choices; the chosen one of each `group` is lit by `macHighlights` around the list.
    func macSelected(_ selected: Bool, id: String, in group: String) -> some View {
        anchorPreference(key: MacSelections.self, value: .bounds) { selected ? [group: MacSelection(id: id, bounds: $0)] : [:] }
    }
    /// Draws the light behind the chosen rows, and slides it to the next one chosen.
    func macHighlights(_ groups: [String], color: Color, radius: CGFloat) -> some View {
        backgroundPreferenceValue(MacSelections.self) { chosen in
            GeometryReader { proxy in
                ForEach(groups, id: \.self) { group in
                    MacHighlight(id: chosen[group]?.id, frame: chosen[group].map { proxy[$0.bounds] }, color: color, radius: radius)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct MacHighlight: NSViewRepresentable {
    let id: String?
    let frame: CGRect?
    let color: Color
    let radius: CGFloat
    func makeNSView(context: Context) -> Light { Light() }
    func updateNSView(_ view: Light, context: Context) {
        view.show(id: id, frame: frame, color: color.resolve(in: context.environment).cgColor, radius: radius)
    }

    final class Light: NSView {
        private let sky = CALayer(), light = CALayer()
        private var id: String?
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            sky.isGeometryFlipped = true
            light.cornerCurve = .continuous
            light.opacity = 0
            sky.addSublayer(light)
            layer?.addSublayer(sky)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); MacMotion.disablingActions { sky.frame = bounds } }

        func show(id: String?, frame: CGRect?, color: CGColor, radius: CGFloat) {
            let moved = self.id != nil && id != nil && self.id != id, seen = light.presentation()
            let appears = (self.id == nil) != (id == nil)
            self.id = id
            let from = (position: seen?.position ?? light.position, bounds: seen?.bounds ?? light.bounds, opacity: seen?.opacity ?? light.opacity)
            MacMotion.disablingActions {
                light.backgroundColor = color
                light.cornerRadius = min(radius, (frame?.height ?? radius * 2) / 2)
                light.opacity = frame == nil ? 0 : 1
                if let frame, light.frame != frame { light.frame = frame }
            }
            func run(_ key: String, _ value: Any, _ time: Double) {
                let step = CABasicAnimation(keyPath: key)
                step.fromValue = value
                step.duration = time
                step.timingFunction = MacMotion.curve
                light.add(step, forKey: key)
            }
            if appears { light.removeAllAnimations(); if window != nil { run("opacity", from.opacity, 0.15) } }
            guard moved, window != nil else { return }
            if MacMotion.reduced { run("opacity", 0, 0.15); return }
            run("position", NSValue(point: from.position), MacMotion.slide)
            run("bounds", NSValue(rect: from.bounds), MacMotion.slide)
        }
    }
}
#endif

#if os(iOS)
import SwiftUI
import TVCore

/// What a page of views and the 3D scene behind it (`"scene"` in project.json, ScriptAssets/layouts/guide.md) know of each other:
/// the room the views leave for it (`SceneSpace()`), the fingers in that room, and whether it can be drawn.
@MainActor @Observable final class LayoutStage {
    /// Without a scene the script puts something else in its place (`page.scene` is false).
    var failed = false
    @ObservationIgnored weak var space: UIView? { didSet { place() } }
    @ObservationIgnored fileprivate(set) weak var ground: LayoutGroundView?
    @ObservationIgnored fileprivate var moment: [Double]?
    /// The file of the scene, where this page has one that can be drawn.
    func file(_ project: LayoutProject, _ page: LayoutProject.Page) -> String? { failed || !RecapFilmView.isAvailable ? nil : project.pages[page]?.scene }
    fileprivate func place() { ground?.place() }
    /// Where the song is, in seconds, and how long it is.
    func tell(_ now: [Double]) { moment = now; ground?.scene?.show(moment: now) }
}

/// The scene, behind the whole of what is seen of the page: it stands still while the views scroll over it, and is told
/// where their room for it is. ThreeRT holds one page at a time, so it runs only while the page is on screen.
struct LayoutSceneGround: View {
    let project: LayoutProject
    let page: LayoutProject.Page
    let file: String
    let data: PageData
    let stage: LayoutStage
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var onScreen = false
    @State private var starts = 0
    /// This start of it has drawn. Not shared: when the page is made anew, the old one leaves after the new one came.
    @State private var ready = false

    var body: some View {
        ZStack {
            if onScreen {
                Ground(project: project, file: file, data: data, stage: stage, dark: scheme == .dark, still: still, ready: { withAnimation(.easeOut(duration: 0.35)) { ready = true } }, freed: {
                    ready = false
                    Task { await PageSceneTrial.over(); starts += 1 }
                }).id(starts).opacity(ready ? 1 : 0)
            }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false; ready = false }
        // A scene that neither draws nor fails (its shaders never finish compiling, say) would leave the room
        // the script left for it blank for good, since the script only puts something else there once the
        // scene is known to have failed (#11846). Give it as long as a trial gives it, then fail it the same
        // way, so the script's own fallback stands there instead.
        .task(id: "\(starts)-\(onScreen)") {
            guard onScreen else { return }
            // Called off when the scene starts again or leaves: that is no failure.
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard onScreen, !ready, !stage.failed else { return }
            NSLog("LayoutProject: scene %@: didn't start within 10 seconds", file)
            Diagnostics.shared.record(.warning, "layout", "scene didn't start within 10 seconds: \(file)")
            withAnimation { stage.failed = true }
        }
    }

    private struct Ground: UIViewRepresentable {
        let project: LayoutProject, file: String, data: PageData, stage: LayoutStage, dark: Bool, still: Bool
        let ready: @MainActor () -> Void, freed: @MainActor () -> Void
        func makeUIView(context: Context) -> LayoutGroundView {
            let scene = PageScene.SceneView(project: project, entry: file, source: data, clear: true, freed: freed, ready: ready, failed: { reason in
                NSLog("LayoutProject: scene %@: %@", file, reason)
                Diagnostics.shared.record(.warning, "layout", "scene failed: \(reason.prefix(200))")
                withAnimation { stage.failed = true }
            })
            let view = LayoutGroundView(scene, stage)
            stage.ground = view
            return view
        }
        func updateUIView(_ view: LayoutGroundView, context: Context) { view.show(data.value, dark: dark, still: still) }
        static func dismantleUIView(_ view: LayoutGroundView, coordinator: ()) { view.close() }
    }
}

/// Keeps the scene over what is seen of the scroll view it lies in, and in step with it: UIKit says where that is in
/// the same frame.
final class LayoutGroundView: UIView {
    fileprivate private(set) var scene: PageScene.SceneView?
    private let stage: LayoutStage
    private weak var scroll: UIScrollView?
    private var follows: [NSKeyValueObservation] = []
    private var asked: (data: JSONValue, dark: Bool, still: Bool)?

    fileprivate init(_ scene: PageScene.SceneView, _ stage: LayoutStage) {
        self.scene = scene; self.stage = stage
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(scene)
        if let moment = stage.moment { scene.show(moment: moment) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    fileprivate func close() { follows = []; scene?.close(); scene = nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        follows = []
        var above = superview
        while let view = above, !(view is UIScrollView) { above = view.superview }
        scroll = window == nil ? nil : above as? UIScrollView
        if let scroll {
            follows = [scroll.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } },
                       scroll.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } }]
        }
        place()
    }
    override func layoutSubviews() { super.layoutSubviews(); place() }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); place() }
    fileprivate func show(_ data: JSONValue, dark: Bool, still: Bool) { asked = (data, dark, still); place() }

    fileprivate func place() {
        guard let scene, let window, let asked else { return }
        let seen = scroll.map { convert($0.bounds, from: $0) } ?? bounds
        guard seen.width > 16, seen.height > 16 else { return }
        if scene.frame != seen { UIView.performWithoutAnimation { scene.frame = seen } }
        if let space = stage.space, space.window != nil { scene.show(place: space.convert(space.bounds, to: scene)) }
        let safe = scroll?.adjustedContentInset ?? window.safeAreaInsets
        scene.show(data: asked.data, dark: asked.dark, still: asked.still, safe: .init(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right))
    }
}

/// `SceneSpace()`: the room a script's views leave for the scene behind them. Taps and sideways drags in it are the scene's;
/// up and down still scrolls the page or puts the player away.
struct LayoutSceneSpace: UIViewRepresentable {
    let stage: LayoutStage
    func makeUIView(context: Context) -> Space { let view = Space(); view.stage = stage; stage.space = view; return view }
    func updateUIView(_ view: Space, context: Context) { if stage.space !== view { stage.space = view } }

    final class Space: UIView, UIGestureRecognizerDelegate {
        fileprivate weak var stage: LayoutStage?
        override init(frame: CGRect) {
            super.init(frame: frame)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
            pan.delegate = self
            addGestureRecognizer(pan)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() { super.layoutSubviews(); stage?.place() }
        override func didMoveToWindow() { super.didMoveToWindow(); stage?.place() }
        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: self)
            return abs(speed.x) > abs(speed.y)
        }
        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard let scene = stage?.ground?.scene else { return }
            scene.touch("down", tap.location(in: scene)); scene.touch("up", .zero)
        }
        @objc private func dragged(_ pan: UIPanGestureRecognizer) {
            guard let scene = stage?.ground?.scene else { return }
            let point = pan.location(in: scene)
            switch pan.state {
            case .began: let far = pan.translation(in: scene); scene.touch("down", CGPoint(x: point.x - far.x, y: point.y - far.y)); scene.touch("move", point)
            case .changed: scene.touch("move", point)
            case .ended: scene.touch("up", point)
            default: scene.touch("cancel", point)
            }
        }
    }
}

/// The 3D scene of a player layout, over the video and under the controls, with which it comes and goes. Only while the
/// player fills the screen: in a page, the page's own scene has ThreeRT.
@MainActor final class LayoutPlayerScene {
    private let project: LayoutProject, file: String, chrome: UIView, clock: PlayerClock, data: PageData
    private var scene: PageScene.SceneView?, timer: Timer?, failed = false
    init?(_ project: LayoutProject, chrome: UIView, clock: PlayerClock, named: PageData.Covers, run: @escaping (PlayerLayoutScript.Command) -> Void) {
        guard RecapFilmView.isAvailable, let file = project.pages[.player]?.scene else { return nil }
        self.project = project; self.file = file; self.chrome = chrome; self.clock = clock
        data = PageData(.player, named: named)
        data.playerRun = run
    }
    /// `plays`: false before a video plays and when it can't, whose message nothing covers. `room` is the controls' own, inside the safe area; `whole` the screen.
    func show(_ context: PlayerLayoutContext, room: CGRect, whole: CGRect, visible: Bool, plays: Bool) {
        guard !context.inline, !failed else { return stop() }
        scene?.isHidden = !plays
        let visible = visible && plays
        data.player(context, visible: visible)
        if scene == nil { guard visible else { return }; start() }
        guard let scene else { return }
        scene.frame = whole
        chrome.sendSubviewToBack(scene)
        scene.show(place: room.offsetBy(dx: -whole.minX, dy: -whole.minY))
        tell()
        scene.show(data: data.value, dark: true, still: UIAccessibility.isReduceMotionEnabled,
                   safe: .init(top: room.minY - whole.minY, leading: room.minX - whole.minX, bottom: whole.maxY - room.maxY, trailing: whole.maxX - room.maxX))
        scene.rest(!visible)
        if visible, timer == nil { timer = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tell() } } }
        else if !visible { timer?.invalidate(); timer = nil }
    }
    private func tell() { scene?.show(moment: [clock.position, clock.duration]) }
    private func start() {
        let made = PageScene.SceneView(project: project, entry: file, source: data, clear: true, freed: { [weak self] in self?.stop() }, ready: { [weak self] in
            guard let scene = self?.scene else { return }
            UIView.animate(withDuration: 0.25) { scene.alpha = 1 }
        }, failed: { [weak self] reason in
            NSLog("LayoutProject: scene player: %@", reason)
            self?.failed = true; self?.stop()
        })
        made.alpha = 0; made.isUserInteractionEnabled = false; made.accessibilityElementsHidden = true
        chrome.insertSubview(made, at: 0)
        scene = made
    }
    func stop() { timer?.invalidate(); timer = nil; scene?.close(); scene?.removeFromSuperview(); scene = nil }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI
import TVCore

// A Mac with a touch display. A finger never hovers, and macOS gives its touches to gesture recognizers only: not to
// `sendEvent`, not to event monitors (Apple's TN3212). What the app did by those needs a way of its own here.

/// Whether a hero is being swiped, for its buttons: let go over one, the same press must not also open the title.
@MainActor final class MacHeroDrag {
    fileprivate(set) var moved = false
    fileprivate var sideways: Bool?
    fileprivate var settling: (id: Int, finish: () -> Void)?
    fileprivate var count = 0

    /// Ends a page still on its way, so a new swipe starts from where it was going.
    fileprivate func finish(_ id: Int? = nil) {
        guard let settling, id == nil || settling.id == id else { return }
        self.settling = nil
        settling.finish()
    }
}

/// A hero's pages on the Mac: one at a time, moving with a finger or a mouse drag to the next one or back. Not a scroll
/// view: in the split view's detail that takes the sidebar's width as a content inset, which shifted every page.
struct MacHeroPager<Page: View>: View {
    let ids: [String]
    let index: Int
    let width: CGFloat
    let height: CGFloat
    let drag: MacHeroDrag
    /// The fractional page and whether a swipe is moving it, for the backdrop's mix of the two covers.
    let progress: (CGFloat) -> Void
    let dragging: (Bool) -> Void
    let select: (Int) -> Void
    @ViewBuilder let page: (Int) -> Page

    @State private var offset: CGFloat = 0
    /// The page beside this one that is showing: 1 the next, -1 the one before.
    @State private var side = 0
    @GestureState private var held = false

    private struct Shown: Identifiable { let id: String, at: Int, x: CGFloat }
    private var shown: [Shown] {
        guard ids.indices.contains(index) else { return [] }
        var pages = [Shown(id: ids[index], at: index, x: 0)]
        if side != 0, ids.count > 1 {
            let at = HeroLoop.title(at: index + side, count: ids.count)
            pages.append(Shown(id: ids[at], at: at, x: CGFloat(side) * width))
        }
        return pages
    }

    var body: some View {
        ZStack {
            ForEach(shown) { shown in
                page(shown.at).frame(width: width, height: height)
                    .offset(x: shown.x + offset)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .simultaneousGesture(swipe, isEnabled: ids.count > 1)
        // Taken over by the page's scrolling, a drag ends without `onEnded`.
        .onChange(of: held) { _, held in
            guard !held, drag.sideways != nil else { return }
            release(turns: false)
        }
        .onDisappear {
            drag.finish()
            drag.sideways = nil; drag.moved = false
            dragging(false)
        }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($held) { _, held, _ in held = true }
            .onChanged { value in
                let moved = value.translation
                if drag.sideways == nil {
                    let sideways = HeroSwipe.isSideways(dx: moved.width, dy: moved.height)
                    drag.sideways = sideways
                    guard sideways else { return }
                    drag.finish()
                    drag.moved = true
                    dragging(true)
                }
                guard drag.sideways == true else { return }
                let x = min(width, max(-width, moved.width))
                side = HeroSwipe.side(dx: x)
                offset = x
                progress(CGFloat(index) - x / max(1, width))
            }
            .onEnded { value in
                release(turns: HeroSwipe.turns(dx: value.translation.width, velocity: value.velocity.width, width: width))
            }
    }

    private func release(turns: Bool) {
        let sideways = drag.sideways == true
        drag.sideways = nil
        guard sideways else { return }
        // The button under the finger hears of the same release, before or after this.
        Task { try? await Task.sleep(for: .milliseconds(80)); if drag.sideways != true { drag.moved = false } }
        let turns = turns && side != 0, target = HeroLoop.title(at: index + side, count: ids.count)
        drag.count += 1
        let id = drag.count
        drag.settling = (id, {
            var still = Transaction(); still.disablesAnimations = true
            withTransaction(still) {
                if turns { select(target) }
                offset = 0; side = 0
                dragging(false)
            }
        })
        withAnimation(ContinuousMotion.settle, completionCriteria: .logicallyComplete) {
            offset = turns ? -CGFloat(side) * width : 0
            progress(HeroSwipe.rest(index: index, side: side, turns: turns))
        } completion: { drag.finish(id) }
    }
}

extension View {
    /// Controls that show under the pointer: a tap by a finger shows them too, for a few seconds.
    func onHoverOrTouch(_ shown: Binding<Bool>) -> some View { modifier(HoverOrTouch(shown: shown)) }
}

private struct HoverOrTouch: ViewModifier {
    @Binding var shown: Bool
    @State private var hide: Task<Void, Never>?

    func body(content: Content) -> some View {
        let hovering = content.onHover { hide?.cancel(); shown = $0 }
        if #available(macOS 27, *) {
            hovering.simultaneousGesture(TapGesture(inputKinds: .directTouch).onEnded {
                shown = true
                hide?.cancel()
                hide = Task {
                    guard (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                    shown = false
                }
            })
        } else {
            hovering
        }
    }
}

/// Hears every finger on a view and what is in it without ever recognizing anything, so the controls there work as before.
final class TouchObserver: NSGestureRecognizer {
    /// Points in the window.
    var began: (NSPoint) -> Void = { _ in }
    /// `tap`: one finger, let go soon and where it came down.
    var ended: (_ tap: Bool) -> Void = { _ in }
    private var start: (point: NSPoint, time: ContinuousClock.Instant)?
    private var last = NSPoint.zero
    private var isTap = false

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = .direct
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func location(in view: NSView?) -> NSPoint { view?.convert(last, from: nil) ?? last }
    override func canPrevent(_ other: NSGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: NSGestureRecognizer) -> Bool { false }
    // A mouse is the window's business.
    override func mouseDown(with event: NSEvent) { state = .failed }
    override func rightMouseDown(with event: NSEvent) { state = .failed }
    override func otherMouseDown(with event: NSEvent) { state = .failed }

    private func fingers(_ event: NSEvent) -> [NSTouch] { event.allTouches().filter { $0.type == .direct } }
    private func point(_ touch: NSTouch) -> NSPoint { view.map { $0.convert(touch.location(in: $0), to: nil) } ?? .zero }

    override func touchesBegan(with event: NSEvent) {
        let fingers = fingers(event)
        guard start == nil, let finger = fingers.first else { isTap = false; return }
        last = point(finger)
        start = (last, .now)
        isTap = fingers.count == 1
        began(last)
    }
    override func touchesMoved(with event: NSEvent) {
        guard let start, let finger = fingers(event).first else { return }
        last = point(finger)
        if hypot(last.x - start.point.x, last.y - start.point.y) > 10 { isTap = false }
    }
    override func touchesEnded(with event: NSEvent) {
        guard !fingers(event).contains(where: { !$0.phase.isDisjoint(with: .touching) }) else { return }
        finish(tap: isTap && (start.map { $0.time.duration(to: .now) < .milliseconds(400) } ?? false))
    }
    override func touchesCancelled(with event: NSEvent) { finish(tap: false) }
    private func finish(tap: Bool) {
        if start != nil { start = nil; ended(tap) }
        state = .failed
    }
    override func reset() {
        super.reset()
        if start != nil { start = nil; ended(false) }
    }
}
#endif

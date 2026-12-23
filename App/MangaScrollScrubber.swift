#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// The `UIScrollView` behind the vertical reader's `ScrollView` (#8586): where it is and how long its column is, read
/// only by the scrubber, so a scrolled frame redraws the bar and not the pages.
@MainActor @Observable final class MangaScrollController {
    private(set) var offset: CGFloat = 0
    private(set) var content: CGFloat = 0
    private(set) var viewport: CGFloat = 0
    /// Bumped while a finger, or what it threw, scrolls the column; auto scroll doesn't keep the bar up.
    private(set) var activity = 0
    @ObservationIgnored private weak var scroll: UIScrollView?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []

    var progress: Double {
        MangaScrubberGeometry.progress(offset: Double(offset), content: Double(content), viewport: Double(viewport))
    }

    func attach(_ scroll: UIScrollView) {
        guard self.scroll !== scroll else { return }
        self.scroll = scroll
        // UIKit changes both on the main thread.
        observers = [
            scroll.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.read() } },
            scroll.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.read() } },
        ]
        read()
    }

    private func read() {
        guard let scroll else { return }
        let insets = scroll.adjustedContentInset
        let place = scroll.contentOffset.y + insets.top
        let length = scroll.contentSize.height + insets.top + insets.bottom
        if offset != place { offset = place }
        if content != length { content = length }
        if viewport != scroll.bounds.height { viewport = scroll.bounds.height }
        if scroll.isDragging || scroll.isDecelerating { activity += 1 }
    }

    func scroll(to fraction: Double, animated: Bool) {
        guard let scroll else { return }
        let y = CGFloat(MangaScrubberGeometry.offset(fraction: fraction, content: Double(content), viewport: Double(viewport)))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y - scroll.adjustedContentInset.top), animated: animated)
    }
}

/// Put inside the scrolled column: hands over the scroll view around it once it is on screen.
struct MangaScrollViewFinder: UIViewRepresentable {
    let controller: MangaScrollController

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.controller = controller
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.controller = controller }

    final class Probe: UIView {
        weak var controller: MangaScrollController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var node = superview
            while let current = node {
                if let scroll = current as? UIScrollView { controller?.attach(scroll); return }
                node = current.superview
            }
        }
    }
}

/// A thin scrubber at the right edge of the vertical reader (#8586). It shows while the reader is scrolled by hand and
/// fades shortly after. Dragging it scrolls the column continuously; a tap on the track goes there and a double tap goes
/// back to the top.
struct MangaScrollScrubber: View {
    let controller: MangaScrollController
    var hideDelay: TimeInterval = 0.9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var visible = false
    @State private var dragging = false
    @State private var hovering = false
    @State private var lastTap = Date.distantPast
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let track = max(0, geo.size.height - 16)
            let thumb = min(track, CGFloat(MangaScrubberGeometry.thumbHeight(viewport: Double(controller.viewport), content: Double(controller.content))))
            let thumbY = CGFloat(controller.progress) * max(0, track - thumb)
            let active = dragging || hovering
            let scrolls = controller.content > controller.viewport + 1
            let shown = scrolls && (visible || active)
            let edge = MangaScrubberGeometry.edgeLayout(width: Double(geo.size.width), active: active)
            let hitWidth = CGFloat(edge.hitWidth)

            // Keep the idle indicator at the very edge with a hairline track, not a stripe across the text (#8969).
            // White with a dark edge is still legible over both black and white pages. The wider drag/hover state
            // makes the control easier to follow only while the reader is interacting with it.
            ZStack(alignment: .top) {
                Capsule().fill(.black.opacity(active ? 0.35 : 0.15))
                    .frame(width: CGFloat(edge.trackWidth), height: track)
                Capsule().fill(.white.opacity(active ? 0.95 : 0.8))
                    .frame(width: CGFloat(edge.thumbWidth), height: thumb)
                    .shadow(color: .black.opacity(0.5), radius: active ? 1.2 : 0.5)
                    .offset(y: thumbY)
            }
            .padding(.trailing, CGFloat(edge.inset))
            .frame(width: hitWidth, height: track, alignment: .topTrailing)
            // Give the thumb and track a larger touch target than their drawing. Inactive, this strip only takes
            // touches at the outer edge; elsewhere, the page keeps its own taps and scroll gestures.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        show()
                        guard dragging || abs(value.translation.height) > 4 else { return }
                        dragging = true
                        scrub(at: value.location.y, thumb: thumb, track: track, animated: false)
                    }
                    .onEnded { value in
                        if !dragging {
                            if Date().timeIntervalSince(lastTap) < 0.3 {
                                controller.scroll(to: 0, animated: !reduceMotion)
                                lastTap = .distantPast
                            } else {
                                lastTap = Date()
                                scrub(at: value.location.y, thumb: thumb, track: track, animated: !reduceMotion)
                            }
                        }
                        dragging = false
                        scheduleHide()
                    }
            )
            .onHover { inside in
                hovering = inside
                if inside { show() } else { scheduleHide() }
            }
            .position(x: geo.size.width - hitWidth / 2, y: geo.size.height / 2)
            .opacity(shown ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shown)
            .allowsHitTesting(shown)
        }
        // VoiceOver scrolls the pages themselves.
        .accessibilityHidden(true)
        .onChange(of: controller.activity) { show(); scheduleHide() }
        .onDisappear { hideTask?.cancel() }
    }

    private func scrub(at y: CGFloat, thumb: CGFloat, track: CGFloat, animated: Bool) {
        controller.scroll(to: MangaScrubberGeometry.fraction(dragY: Double(y), thumbHeight: Double(thumb), trackHeight: Double(track)),
                          animated: animated)
    }

    private func show() {
        hideTask?.cancel()
        if !visible { visible = true }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(hideDelay))
            guard !Task.isCancelled, !dragging, !hovering else { return }
            visible = false
        }
    }
}
#endif

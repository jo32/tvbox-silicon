#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// The vertical reader's content height, measured from inside its scrolling column (#8586).
struct MangaScrollHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Finds the `UIScrollView` behind SwiftUI's `ScrollView` so the scrubber can set its offset directly:
/// the thumb follows the pages during a drag instead of jumping a page at a time.
@MainActor final class MangaScrollController {
    weak var scroll: UIScrollView?
    func attach(_ scroll: UIScrollView) { self.scroll = scroll }
    func scroll(to fraction: Double, contentHeight: CGFloat, viewport: CGFloat, animated: Bool) {
        guard let scroll else { return }
        let y = CGFloat(MangaScrubberGeometry.offset(fraction: fraction,
                                                     content: Double(contentHeight), viewport: Double(viewport)))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: animated)
    }
}

private struct MangaScrollViewFinder: UIViewRepresentable {
    let attach: @MainActor (UIScrollView) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        // The SwiftUI scroll view is a superview only after the column is mounted.
        DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator else { return }
            MainActor.assumeIsolated {
                var node: UIView? = view
                while let current = node {
                    if let scroll = current as? UIScrollView { coordinator.attach?(scroll); return }
                    node = current.superview
                }
            }
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.attach = attach }

    @MainActor final class Coordinator {
        var attach: (@MainActor (UIScrollView) -> Void)?
    }
}

/// A low-profile vertical scrubber at the right edge of the manga column (#8586). It appears while the
/// reader scrolls, stays while the pointer or a drag is on it, and fades 1.5 s after scrolling stops.
/// The thumb is the viewport/content share of the track (at least 40 pt) and dragging it scrolls the
/// column continuously; a tap on the track scrolls with UIKit's animation and a double tap returns to top.
struct MangaScrollScrubber: View {
    let progress: Double
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    /// Bumped by the reader's `.onScroll`, so the bar shows and its hide timer restarts.
    let activity: Int
    let onScrub: (Double, Bool) -> Void
    let onTop: () -> Void
    var hideDelay: TimeInterval = 1.5

    @State private var visible = false
    @State private var dragging = false
    @State private var hovering = false
    @State private var lastTap = Date.distantPast
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let track = max(0, geo.size.height - 16)
            let thumb = CGFloat(MangaScrubberGeometry.thumbHeight(viewport: Double(viewportHeight),
                                                                  content: Double(contentHeight)))
            let travel = max(0, track - thumb)
            let thumbY = CGFloat(min(1, max(0, progress))) * travel
            let active = dragging || hovering
            let hitWidth: CGFloat = 24

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(active ? 0.08 : 0.04))
                    .frame(width: active ? 8 : 4, height: track)
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(active ? 0.5 : 0.3))
                    .frame(width: active ? 10 : 5, height: thumb)
                    .offset(y: thumbY)
                if dragging {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .offset(x: -44, y: thumbY)
                }
            }
            .frame(width: hitWidth, height: track)
            .position(x: geo.size.width - hitWidth / 2 - 4, y: geo.size.height / 2)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        dragging = true
                        show()
                        scrub(at: value.location.y, thumb: thumb, track: track, animated: false)
                    }
                    .onEnded { value in
                        dragging = false
                        let moved = abs(value.translation.height) > 4 || abs(value.translation.width) > 4
                        if !moved {
                            // A tap on the track jumps there smoothly; the second tap in 0.3 s goes to the top.
                            if Date().timeIntervalSince(lastTap) < 0.3 {
                                onTop(); lastTap = .distantPast
                            } else {
                                lastTap = Date()
                                scrub(at: value.location.y, thumb: thumb, track: track, animated: true)
                            }
                        }
                        scheduleHide()
                    }
            )
            .onHover { hovering = $0; if $0 { show() } else { scheduleHide() } }
            .opacity(visible || active ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: visible || active)
            .allowsHitTesting(visible || active)
            .accessibilityLabel(L10n.text("Position"))
            .accessibilityHint(L10n.text("Back to Top"))
        }
        .onAppear { show(); scheduleHide() }
        .onChange(of: activity) { show(); scheduleHide() }
        .onDisappear { hideTask?.cancel() }
    }

    private func scrub(at y: CGFloat, thumb: CGFloat, track: CGFloat, animated: Bool) {
        let fraction = MangaScrubberGeometry.fraction(dragY: Double(y), thumbHeight: Double(thumb),
                                                      trackHeight: Double(track))
        onScrub(fraction, animated)
    }

    private func show() {
        hideTask?.cancel()
        visible = true
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(hideDelay))
            guard !dragging, !hovering else { return }
            withAnimation(.easeOut(duration: 0.25)) { visible = false }
        }
    }
}
#endif

#if os(iOS)
import SwiftUI
import UIKit

/// iOS 26 minimizes the phone's tab bar while a page scrolls down (Settings › Appearance & Tab Bar › Collapse Tab Bar
/// When Scrolling), but brings it back only at the very top of the page or with a tap on the small button left of it,
/// so people lost their tabs (#3923). Checked on the iOS 27.2 simulator with a bare TabView: scrolling back up left it
/// minimized. Now any downward drag, which scrolls a page back up, brings the bar back: `RootView` switches the
/// minimizing off for a moment, which expands the bar, then on again for the next scroll down.
///
/// The drag is watched on the window, alongside every scroll view's own pan, so no page needs to report its scrolling.
struct TabBarScrollUpWatcher: UIViewRepresentable {
    var scrolledUp: @MainActor () -> Void

    func makeUIView(context: Context) -> Anchor {
        // Only a place to find the window from; touches go to the pages as before.
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { context.coordinator.parent = self }
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.detach() }
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.attach(self) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TabBarScrollUpWatcher
        private weak var anchor: UIView?
        private var pan: UIPanGestureRecognizer?
        /// Once per drag.
        private var fired = false
        init(parent: TabBarScrollUpWatcher) { self.parent = parent }

        func attach(_ anchor: UIView) {
            guard anchor.window !== pan?.view else { return }
            detach()
            guard let window = anchor.window else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesEnded = false
            pan.delegate = self
            pan.name = "tabBar.scrollUp"
            window.addGestureRecognizer(pan)
            self.pan = pan
            self.anchor = anchor
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        /// Only for the tabs themselves: not under a sheet or the full-screen player.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchor, let window = anchor.window else { return false }
            var top = window.rootViewController
            while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
            return top.map { anchor.isDescendant(of: $0.view) } ?? false
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began: fired = false
            case .changed:
                guard !fired, let view = pan.view else { return }
                let moved = pan.translation(in: view)
                // Down, and mostly down: a sideways swipe along a row of chips or posters doesn't count.
                if moved.y > 30, moved.y > abs(moved.x) * 1.5 {
                    fired = true
                    parent.scrolledUp()
                }
            default: break
            }
        }
    }
}
#endif

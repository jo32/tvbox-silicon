#if os(iOS)
import SwiftUI
import UIKit

/// iOS 26 minimizes the phone's tab bar while a page scrolls down (Settings › Appearance & Tab Bar › Collapse Tab Bar
/// When Scrolling), but brings it back only at the very top of the page or with a tap on the small button left of it,
/// so people lost their tabs (#3923). Checked on the iOS 27.2 simulator with a bare TabView: scrolling back up left it
/// minimized. Now any downward drag, which scrolls a page back up, brings the bar back: the minimizing goes off for a
/// moment, which expands the bar, then on again for the next scroll down.
///
/// Not while the bar is still minimizing, though. Switched within about 0.8 s of the mini player going inline, UIKit
/// put the tabs back at once but left the mini player in the bar's row, drawn expanded over the tabs: on the iOS 27.2.1
/// phone it stayed so (#5309). A scroll up that comes that soon waits until the mini player has been inline for a
/// second, and is dropped if the page scrolls down again meanwhile.
///
/// It is switched on the tab bar controller itself, not through SwiftUI's `tabBarMinimizeBehavior`: from RootView's
/// state, each switch updated the whole root view and had SwiftUI hand the tab bar its full configuration again, about
/// 40 ms of main thread as the bar came back.
///
/// The drag is watched on the window, alongside every scroll view's own pan, so no page needs to report its scrolling.
struct TabBarScrollUpWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor {
        // Only a place to find the window from; touches go to the pages as before.
        let view = Anchor()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) {}
    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) { coordinator.detach() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Anchor: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() { super.didMoveToWindow(); coordinator?.attach(self) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var anchor: UIView?
        private var pan: UIPanGestureRecognizer?
        /// Once per drag.
        private var fired = false
        /// Runs while a scroll up waits for the bar to stop moving, and while the bar comes back.
        private var link: CADisplayLink?
        private var step = Step.idle
        /// When the current step started, and the minimizing to put back.
        private var since: CFTimeInterval = 0
        /// `UITabBarController.MinimizeBehavior`, as its raw value (iOS 26).
        private var behavior = 0
        private weak var tabs: UITabBarController?
        /// The accessory (the mini player) whose placement is followed, and since when it has been inline: the bar
        /// minimized. 0 while it isn't.
        private weak var accessory: UIView?
        private var registration: (any UITraitChangeRegistration)?
        private var inlineSince: CFTimeInterval = 0
        /// Where the mini player was on screen as the bar began to come back, until it has started to rise.
        private var playerFrom: CGRect?

        private enum Step {
            case idle
            /// A scroll up came while the bar was still minimizing: it expands once that is over.
            case waiting
            /// Minimizing is off and the bar is coming back; it goes on again once the bar and the accessory are in place.
            case expanding(tries: Int)
            /// Minimizing is back on: a last look that the accessory followed the bar.
            case checking(tries: Int)
        }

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
            // Collapse Tab Bar When Scrolling went off (this view goes with it), or the window: SwiftUI's own setting
            // stands, nothing to put back.
            stop()
        }

        /// A scroll up: bring a minimized bar back, but never while it is still minimizing. Switched within about
        /// 0.8 s of the mini player going inline, UIKit expanded the tabs at once but left the mini player in the bar's
        /// row, drawn expanded over the tabs, until minimizing came back on (iOS 27.2 simulator: every switch within
        /// 0.53 s, some up to 0.78 s, none from 1.09 s; on the phone it could stay so, #5309).
        private func scrolledUp() {
            guard #available(iOS 26, *), case .idle = step,
                  let tabs = Self.tabBarController(in: anchor?.window?.rootViewController) else { return }
            follow(tabs)
            let behavior = tabs.tabBarMinimizeBehavior
            guard behavior != .never else { return }
            self.tabs = tabs
            self.behavior = behavior.rawValue
            since = CACurrentMediaTime()
            if settled {
                expand(tabs)
            } else {
                note("scroll up: waits for the bar to settle")
                go(.waiting)
            }
        }

        /// A scroll down before the bar came back: it stays minimized, as the page asks.
        private func scrolledDown() {
            guard case .waiting = step else { return }
            note("scroll up: dropped, scrolling down again")
            stop()
        }

        @available(iOS 26, *)
        private func expand(_ tabs: UITabBarController) {
            note(String(format: "scroll up: expand (%.2f s after the drag)", CACurrentMediaTime() - since))
            let small = Self.plate(of: tabs.tabBar)
            playerFrom = Self.accessoryPlate(tabs).map { $0.convert($0.bounds, to: nil) }
            tabs.tabBarMinimizeBehavior = .never
            tabs.view.layoutIfNeeded()
            if let small, let full = Self.plate(of: tabs.tabBar) { grow(tabs.tabBar, from: small, to: full) }
            raisePlayer(tabs)
            go(.expanding(tries: 0))
        }

        /// The glass plate the bar draws its tabs, or the one button left of them, on: its frame in the bar.
        private static func plate(of bar: UITabBar) -> CGRect? {
            bar.subviews.filter { !$0.isHidden && $0.alpha > 0.01 && $0.bounds.width > 40 && $0.bounds.height < 80 }
                .max { $0.bounds.width < $1.bounds.width }?.frame
        }

        /// UIKit glides into the minimized bar but, with minimizing switched off, puts the tabs back in one frame, inside
        /// an animation block too (#11859). So they grow out of the button they were folded into. Only on screen: the
        /// layer animation leaves the bar's own frame alone. No fade, which glass draws without what is behind it.
        private func grow(_ bar: UITabBar, from small: CGRect, to full: CGRect) {
            guard full.width > small.width * 1.5 else { return }
            spring(bar, from: small, to: full, center: CGPoint(x: bar.bounds.midX, y: bar.bounds.midY))
        }

        /// Draws `view` with its part at `full` starting out at `small`, both in the coordinates `center` (the middle of
        /// the view) is in.
        private func spring(_ view: UIView, from small: CGRect, to full: CGRect, center: CGPoint) {
            guard !UIAccessibility.isReduceMotionEnabled, full.width > 0, full.height > 0 else { return }
            let x = small.width / full.width, y = small.height / full.height
            let start = CATransform3DConcat(CATransform3DMakeScale(x, y, 1), CATransform3DMakeTranslation(
                small.midX - center.x - (full.midX - center.x) * x, small.midY - center.y - (full.midY - center.y) * y, 0))
            let spring = CASpringAnimation(perceptualDuration: 0.35, bounce: 0.12)
            spring.keyPath = "transform"
            spring.fromValue = NSValue(caTransform3D: start)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.duration = spring.settlingDuration
            view.layer.add(spring, forKey: "tabBar.grow")
        }

        /// The mini player with its glass: the largest view around its content that is still about its size.
        @available(iOS 26, *)
        private static func accessoryPlate(_ tabs: UITabBarController) -> UIView? {
            guard let content = tabs.bottomAccessory?.contentView, content.window != nil, content.bounds.width > 0 else { return nil }
            var plate: UIView = content
            while let next = plate.superview, next !== tabs.view, next.bounds.width < content.bounds.width + 40, next.bounds.height < content.bounds.height + 40 { plate = next }
            return plate
        }

        /// The mini player sits beside the button while the bar is minimized, and UIKit puts it back above the tabs in one
        /// frame too (#11669). It rises from there with them, on the same spring.
        @available(iOS 26, *)
        private func raisePlayer(_ tabs: UITabBarController) {
            guard let from = playerFrom, let plate = Self.accessoryPlate(tabs), let parent = plate.superview else { return }
            let to = parent.convert(CGRect(x: plate.center.x - plate.bounds.width / 2, y: plate.center.y - plate.bounds.height / 2, width: plate.bounds.width, height: plate.bounds.height), to: nil)
            guard from.minY - to.minY > 10 else { return }
            playerFrom = nil
            note("scroll up: mini player \(from) to \(to) in \(type(of: plate))")
            spring(plate, from: parent.convert(from, from: nil), to: parent.convert(to, from: nil), center: plate.center)
        }

        private func go(_ next: Step) {
            step = next
            since = CACurrentMediaTime()
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        private func stop() {
            link?.invalidate()
            link = nil
            step = .idle
        }

        @objc private func tick() {
            guard #available(iOS 26, *), let tabs else { return stop() }
            advance(tabs)
        }

        @available(iOS 26, *)
        private func advance(_ tabs: UITabBarController) {
            let waited = CACurrentMediaTime() - since
            switch step {
            case .idle:
                stop()
            case .waiting:
                // The minimizing takes under a second; past 1.5 s something else keeps the bar busy, so go ahead.
                if settled || waited > 1.5 { expand(tabs) }
            case .expanding(let tries):
                // 400 ms with minimizing off, as before: the bar is back.
                guard waited > 0.4 else { return raisePlayer(tabs) }
                playerFrom = nil
                if tabs.tabBarMinimizeBehavior == .never { tabs.tabBarMinimizeBehavior = .init(rawValue: behavior) ?? .automatic }
                note(String(format: "scroll up: minimizing on again (%.2f s)", waited))
                go(.checking(tries: tries))
            case .checking(let tries):
                // A safety net: had UIKit still left the mini player in the bar's row (the simulator always set it
                // right within 0.55 s of minimizing coming back on), switch once more to have the two laid out again.
                guard waited > 0.7 else { return }
                if Self.accessoryInBarRow(tabs), tries < 2 {
                    note("scroll up: accessory left in the bar's row, laying out again")
                    tabs.tabBarMinimizeBehavior = .never
                    go(.expanding(tries: tries + 1))
                } else {
                    stop()
                }
            }
        }

        /// The bar has finished minimizing, or isn't minimized: the mini player inline for a second at least, or not
        /// inline. With no mini player there is nothing to get out of step.
        private var settled: Bool { inlineSince == 0 || CACurrentMediaTime() - inlineSince >= 1 }

        /// Follows the mini player's placement from its trait, from the first drag on (each drag looks again, as the
        /// mini player comes and goes with the music).
        @available(iOS 26, *)
        private func follow(_ tabs: UITabBarController) {
            let content = tabs.bottomAccessory?.contentView
            guard content !== accessory else { return }
            if let registration, let accessory { accessory.unregisterForTraitChanges(registration) }
            registration = nil
            accessory = content
            guard let content else { return inlineSince = 0 }
            // Found already inline, it may have only just got there: count from now.
            inlineSince = content.traitCollection.tabAccessoryEnvironment == .inline ? CACurrentMediaTime() : 0
            registration = content.registerForTraitChanges([UITraitTabAccessoryEnvironment.self]) { [weak self] (view: UIView, _: UITraitCollection) in
                let inline = view.traitCollection.tabAccessoryEnvironment == .inline
                MainActor.assumeIsolated { self?.inlineSince = inline ? CACurrentMediaTime() : 0 }
            }
        }

        /// The accessory drawn expanded (not in its inline look) yet sitting in the tab bar's row: what a switch
        /// mid-minimize left behind.
        private static func accessoryInBarRow(_ tabs: UITabBarController) -> Bool {
            guard #available(iOS 26, *), let content = tabs.bottomAccessory?.contentView, content.window != nil else { return false }
            guard content.traitCollection.tabAccessoryEnvironment == .regular else { return false }
            let accessory = content.convert(content.bounds, to: nil), bar = tabs.tabBar.convert(tabs.tabBar.bounds, to: nil)
            return accessory.midY > bar.minY
        }

        private func note(_ text: String) {
            #if DEBUG
            QAFrameGaps.note(text)
            #endif
        }

        private static func tabBarController(in controller: UIViewController?) -> UITabBarController? {
            guard let controller else { return nil }
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children { if let tabs = tabBarController(in: child) { return tabs } }
            return nil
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
            case .began:
                fired = false
                if #available(iOS 26, *), let tabs = Self.tabBarController(in: anchor?.window?.rootViewController) { follow(tabs) }
            case .changed:
                guard !fired, let view = pan.view else { return }
                let moved = pan.translation(in: view)
                // Mostly up or down: a sideways swipe along a row of chips or posters doesn't count.
                guard abs(moved.y) > 30, abs(moved.y) > abs(moved.x) * 1.5 else { return }
                // Up (the page scrolls down) can still turn into a scroll up within the same drag.
                if moved.y < 0 { return scrolledDown() }
                fired = true
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "qaNoScrollUpWatcher") { return }
                #endif
                scrolledUp()
            default: break
            }
        }
    }
}
#endif

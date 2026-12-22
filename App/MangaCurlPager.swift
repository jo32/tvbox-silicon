#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// A turn asked for by a tap, the slider or auto-advance, played with the curl.
struct MangaCurlRequest: Equatable {
    var id = 0
    var forward = true
}

/// The manga paged reader's curl, built the way the novel reader's has been shipped (#1437, #7892, #8149): UIKit's
/// own page curl over the same screens the slide turn draws (#8408).
///
/// The leaf is single-sided, so UIKit shows the page's mirrored content on its back — the paper-book look asked for
/// here — and `setViewControllers` takes exactly one controller, which is what the edge spine accepts. The shadow,
/// the settling bounce and the "speed + displacement" decision on release are UIKit's own, driven by the finger.
/// Only the screens next to the one being read are built ahead of the gesture, so there is no blank frame on a turn.
/// Taps stay the reader's (sides turn, the middle shows the controls) and arrive as `request`.
struct MangaCurlPager: UIViewControllerRepresentable {
    /// The screen being read: an index into the chapter's screens, `count` being the end screen.
    let place: Int
    /// Chapter, screen count and pixel width: a change rebuilds the pages in place instead of curling between them.
    let key: String
    let request: MangaCurlRequest
    let rightToLeft: Bool
    /// The paper behind the leaf, so a turn never flashes white over a dark reader.
    let paper: Color
    let count: Int
    /// A zoomed page pans inside its own scroll view; the curl must not take that drag.
    let zoomed: Binding<Bool>
    let step: (Int, Bool) -> Int?
    let page: (Int) -> AnyView
    let moved: (Int) -> Void
    let blocked: (Int, Bool) -> Void

    /// A right-to-left comic is bound on its right: the leaf lifts from the left edge, which to UIKit is a turn back.
    /// The reader makes a new pager when the direction changes, so the spine never moves under a page.
    fileprivate var spine: UIPageViewController.SpineLocation { rightToLeft ? .max : .min }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                              options: [.spineLocation: NSNumber(value: spine.rawValue)])
        controller.isDoubleSided = false
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        for recognizer in controller.gestureRecognizers where recognizer is UITapGestureRecognizer {
            recognizer.isEnabled = false
        }
        controller.view.backgroundColor = UIColor(paper)
        controller.view.semanticContentAttribute = .forceLeftToRight
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.handled = request.id
        coordinator.key = key
        coordinator.current = place
        coordinator.prime(afresh: true)
        controller.setViewControllers([coordinator.host(place)], direction: .forward, animated: false)
        applyZoomGate(controller)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        controller.view.backgroundColor = UIColor(paper)
        applyZoomGate(controller)
        guard !coordinator.animating else { return }
        if coordinator.key != key || coordinator.current != place {
            coordinator.key = key
            coordinator.current = place
            coordinator.prime(afresh: true)
            controller.setViewControllers([coordinator.host(place)], direction: .forward, animated: false)
        } else {
            // The page on screen keeps up with the reader (its chrome hides the running head and page count).
            for case let host as Host in controller.viewControllers ?? [] {
                host.rootView = page(host.place)
                host.view.backgroundColor = UIColor(paper)
            }
        }
        if request.id != coordinator.handled {
            coordinator.handled = request.id
            guard let target = step(place, request.forward) else { return }
            coordinator.animating = true
            controller.setViewControllers([coordinator.host(target)], direction: request.forward != rightToLeft ? .forward : .reverse,
                                          animated: true) { [weak coordinator] _ in
                guard let coordinator else { return }
                coordinator.animating = false
                coordinator.current = target
                coordinator.prime()
                coordinator.parent?.moved(target)
            }
        }
    }

    /// Only a pan on an unzoomed page may turn one. Re-enabled as soon as the page returns to 1×.
    private func applyZoomGate(_ controller: UIPageViewController) {
        let panEnabled = !zoomed.wrappedValue
        for recognizer in controller.gestureRecognizers where recognizer is UIPanGestureRecognizer {
            recognizer.isEnabled = panEnabled
        }
        controller.view.isUserInteractionEnabled = true
    }

    /// One screen, hosted for UIKit; it lays out edge to edge as the slide pages do.
    final class Host: UIHostingController<AnyView> {
        let place: Int
        init(place: Int, rootView: AnyView) {
            self.place = place
            super.init(rootView: rootView)
            safeAreaRegions = []
            view.backgroundColor = .clear
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: MangaCurlPager?
        var key = ""
        var current = 0
        var handled = 0
        var animating = false
        /// Neighbouring screens are laid out before the finger reaches them, rather than on the turn's first frame.
        private var primed: [Int: Host] = [:]

        func host(_ place: Int) -> Host {
            if let cached = primed[place] { return cached }
            let host = Host(place: place, rootView: parent?.page(place) ?? AnyView(EmptyView()))
            if let parent { host.view.backgroundColor = UIColor(parent.paper) }
            primed[place] = host
            return host
        }

        /// Lays out the screens beside the one being read and lets go of the rest, so a long chapter doesn't keep every
        /// page it has shown. `afresh` when the pages themselves changed.
        func prime(afresh: Bool = false) {
            if afresh { primed.removeAll() }
            guard let parent else { return }
            primed = primed.filter { abs($0.key - current) <= 1 }
            let neighbours = MangaTurnDecision.neighbours(at: current, count: parent.count)
            for index in [neighbours.previous, neighbours.next].compactMap({ $0 }) { _ = host(index) }
        }

        /// The next screen in reading order.
        private func neighbour(of controller: UIViewController, forward: Bool) -> UIViewController? {
            guard let parent, let host = controller as? Host else { return nil }
            guard let target = parent.step(host.place, forward) else {
                parent.blocked(host.place, forward)
                return nil
            }
            return self.host(target)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, forward: parent?.rightToLeft == true)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, forward: parent?.rightToLeft != true)
        }

        /// Keep the edge spine on rotation, as the novel reader does.
        func pageViewController(_ pageViewController: UIPageViewController,
                                spineLocationFor orientation: UIInterfaceOrientation) -> UIPageViewController.SpineLocation {
            pageViewController.isDoubleSided = false
            return parent?.spine ?? .min
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                willTransitionTo pendingViewControllers: [UIViewController]) {
            animating = true
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            animating = false
            guard completed, let host = pageViewController.viewControllers?.first as? Host else { return }
            current = host.place
            prime()
            parent?.moved(host.place)
        }
    }
}
#endif

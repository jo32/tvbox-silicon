#if os(iOS)
import SwiftUI
import TVCore
import UIKit

/// A turn asked for by a tap or the chapter's end, played with the curl.
struct NovelCurlRequest: Equatable {
    var id = 0
    var forward = true
}

/// The page layout turned with a curl, as in Books (仿真翻页, #1437/#1452): UIKit's own page curl over the same pages
/// the slide turn draws. A finger drags the corner; taps stay the reader's (sides turn, the middle shows the controls)
/// and come in as `request`, so UIKit's own tap-to-turn is off. Only the pages on screen and the one being turned to
/// are made, as the slide turn does. The leaf is double-sided, its back blank paper in the page colour: single-sided,
/// UIKit shows the front mirrored through white paper, glaring against a dark page (#7268). With the edge spine
/// UIKit takes the front alone when the page is set without a turn and the front with the leaf's back for an
/// animated turn (`NovelCurlPageSet`); any other count raises NSInvalidArgumentException (#7892, #8149).
struct NovelCurlPager: UIViewControllerRepresentable {
    let place: NovelPlace
    let key: NovelPageKey
    let request: NovelCurlRequest
    /// The page colour, for the back of the leaf.
    let paper: Color
    /// The place one screen on or back, nil at the book's ends or before the next chapter is fetched.
    let step: (NovelPlace, Bool) -> NovelPlace?
    /// Swipe from Side Edges to Go Back is on: such a drag must not curl the page as well.
    var guardsEdges = false
    let page: (NovelPlace) -> AnyView
    /// A turn finished on this place.
    let moved: (NovelPlace) -> Void
    /// A finger reached a chapter that isn't fetched yet.
    let blocked: (NovelPlace, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIPageViewController {
        // The spine is pinned at the edge when the controller is made (`spineLocation` is read-only after), and the
        // flag is set after it, so the leaf stays double-sided in every orientation.
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                              options: [.spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)])
        controller.isDoubleSided = NovelCurlPageSet.reader.isDoubleSided
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        for recognizer in controller.gestureRecognizers where recognizer is UITapGestureRecognizer { recognizer.isEnabled = false }
        let edge = UIPanGestureRecognizer()
        edge.cancelsTouchesInView = false
        edge.delegate = context.coordinator
        controller.view.addGestureRecognizer(edge)
        for recognizer in controller.gestureRecognizers where recognizer is UIPanGestureRecognizer { recognizer.require(toFail: edge) }
        controller.view.backgroundColor = UIColor(paper)
        context.coordinator.parent = self
        context.coordinator.handled = request.id
        context.coordinator.key = key
        controller.setViewControllers(pageSet(place, in: controller, coordinator: context.coordinator, back: nil),
                                      direction: .forward, animated: false)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        controller.view.backgroundColor = UIColor(paper)
        guard !coordinator.animating else { return }
        if coordinator.key != key || coordinator.shown(controller) != place {
            // Another chapter opened, or the type changed: the page is set again where reading is.
            coordinator.key = key
            controller.setViewControllers(pageSet(place, in: controller, coordinator: coordinator, back: nil),
                                          direction: .forward, animated: false)
        } else {
            // The page on screen keeps up with the reader (its controls hide the running head and the page count),
            // and a leaf's back still in the set takes the page colour again if the theme changed.
            for case let host as Host in controller.viewControllers ?? [] {
                host.rootView = host.isBack ? AnyView(paper) : page(host.place)
                host.view.backgroundColor = UIColor(paper)
            }
        }
        if request.id != coordinator.handled {
            coordinator.handled = request.id
            guard let target = step(place, request.forward) else { return }
            coordinator.animating = true
            // Front of the page turned to, and the blank back of the leaf turning away: the two
            // controllers UIKit needs for a double-sided leaf with the edge spine.
            let pages = pageSet(target, in: controller, coordinator: coordinator,
                                back: request.forward ? place : target)
            controller.setViewControllers(pages, direction: request.forward ? .forward : .reverse, animated: true) { [weak coordinator] _ in
                coordinator?.animating = false
                coordinator?.parent?.moved(target)
            }
        }
    }

    /// The front alone when the page is set without a turn (`back` nil), or the front together with the blank
    /// back of the leaf turning away for an animated turn of the double-sided leaf. The count follows the
    /// controller's own flag at the moment of the call, as UIKit checks it (`NovelCurlPageSet`): two without a
    /// turn closed the reader on opening a book (builds 95 and 97), one with a turn on the first tap (build 96).
    private func pageSet(_ place: NovelPlace, in controller: UIPageViewController, coordinator: Coordinator,
                         back: NovelPlace?) -> [Host] {
        let set: NovelCurlPageSet = controller.isDoubleSided ? .leafWithBack : .single
        guard set.viewControllerCount(animated: back != nil) == 2, let back else { return [coordinator.host(place)] }
        return [coordinator.host(place), coordinator.back(back)]
    }

    /// One side of a page, hosted for UIKit; it lays out edge to edge as the slide pages do.
    final class Host: UIHostingController<AnyView> {
        let place: NovelPlace
        /// The blank back of this place's leaf, not the page itself.
        let isBack: Bool
        init(place: NovelPlace, isBack: Bool = false, rootView: AnyView) {
            self.place = place
            self.isBack = isBack
            super.init(rootView: rootView)
            safeAreaRegions = []
            view.backgroundColor = .clear
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: NovelCurlPager?
        var key: NovelPageKey?
        var handled = 0
        var animating = false

        // The edge guard: only touches in a side edge, only while the back gesture is on, only drags inward.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard parent?.guardsEdges == true, let view = recognizer.view else { return false }
            let point = touch.location(in: view)
            return NovelBackGesture.inLeadingEdge(point) || NovelBackGesture.inTrailingEdge(point, in: view.bounds.size)
        }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) else { return false }
            return (pan.location(in: view).x < view.bounds.midX) == (velocity.x > 0)
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func host(_ place: NovelPlace) -> Host {
            let host = Host(place: place, rootView: parent?.page(place) ?? AnyView(EmptyView()))
            if let parent { host.view.backgroundColor = UIColor(parent.paper) }
            return host
        }
        /// The back of a leaf: blank paper in the page colour, as in Books.
        func back(_ place: NovelPlace) -> Host {
            let host = Host(place: place, isBack: true, rootView: AnyView(parent?.paper ?? Color.clear))
            if let parent { host.view.backgroundColor = UIColor(parent.paper) }
            return host
        }
        /// The page being read: the front in the set, never a leaf's back beside it.
        func shown(_ controller: UIPageViewController) -> NovelPlace? {
            (controller.viewControllers?.first { ($0 as? Host)?.isBack == false } as? Host)?.place
        }

        /// UIKit reads the sides in order — a page's front, its back, the next page's front — so each side's
        /// neighbour is the next side in that sequence. A front only offers its back when there is a page to
        /// turn to, and the page before only as its back, so the book's ends and an unfetched chapter still
        /// stop the finger where they did single-sided.
        private func neighbour(of controller: UIViewController, forward: Bool) -> UIViewController? {
            guard let parent, let host = controller as? Host else { return nil }
            let place = host.place
            if host.isBack {
                if !forward { return self.host(place) }
                guard let target = parent.step(place, true) else { parent.blocked(place, true); return nil }
                return self.host(target)
            }
            guard let target = parent.step(place, forward) else { parent.blocked(place, forward); return nil }
            return back(forward ? place : target)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, forward: false)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, forward: true)
        }
        /// Keep the edge spine on rotation too, and reassert the double-sided flag UIKit may reset
        /// while applying it. The reader is full screen in every orientation; it has no two-page spread.
        func pageViewController(_ pageViewController: UIPageViewController,
                                spineLocationFor orientation: UIInterfaceOrientation) -> UIPageViewController.SpineLocation {
            pageViewController.isDoubleSided = NovelCurlPageSet.reader.isDoubleSided
            return .min
        }
        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            animating = true
        }
        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            animating = false
            if completed, let place = shown(pageViewController) { parent?.moved(place) }
        }
    }
}
#endif

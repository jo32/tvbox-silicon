import Foundation

/// Tracks who is holding a UIKit-hidden tab bar down, so a page that leaves cannot strand the dock (#11030).
///
/// On iOS 17 and 18 the iPhone's floating dock is the system `UITabBar` plus `FloatingTabBar`'s capsule inside it.
/// `App/SitesView.swift`'s `HoldTabBarHidden` hides that bar with `isHidden = true` while the watch page or the
/// full-screen player cover is up, and hands it back on `viewWillDisappear` / `dismantleUIViewController`. When the
/// player cover and its pushed watch page leave together, a late `viewDidLayoutSubviews` can hide the bar again
/// after that hand-back, or the controller that hid it never gets the disappear callback; the bar then stays hidden
/// on the root page and the dock is gone. This ledger is UIKit-free so both sides can be tested: the holders report
/// whether they are still on screen, and the settle check restores the bar only when no holder remains.
public final class TabBarHiddenLedger {
    /// Object identities of holders whose view is currently attached to a window.
    private var onScreen = Set<ObjectIdentifier>()
    /// Whether a holder of this app hid the bar (as opposed to SwiftUI hiding it on its own).
    private var hiddenByApp = false

    public init() {}

    /// The bar was hidden by a holder; do not show it again while this holder is on screen.
    public func hide(owner: AnyObject) {
        onScreen.insert(ObjectIdentifier(owner))
        hiddenByApp = true
    }

    /// A holder began hiding the bar while another already had it hidden (watch page plus player cover).
    public func note(owner: AnyObject, visible: Bool) {
        let id = ObjectIdentifier(owner)
        if visible { onScreen.insert(id) } else { onScreen.remove(id) }
    }

    /// The holder left: returns whether no other holder needs the bar hidden any more.
    @discardableResult public func leave(owner: AnyObject) -> Bool {
        onScreen.remove(ObjectIdentifier(owner))
        return shouldRestore
    }

    /// Whether a hand-back or settle check should show the bar again.
    public var shouldRestore: Bool { hiddenByApp && onScreen.isEmpty }

    /// Whether the bar is currently marked as hidden by one of our holders.
    public var isHiddenByApp: Bool { hiddenByApp }

    /// The bar has been shown again; clear the hide and any stale holder identities.
    public func markShown() {
        hiddenByApp = false
        onScreen.removeAll()
    }
}

/// Delays for the post-transition settle checks that catch a late hide after a holder has left (#11030).
public enum TabBarHiddenRecovery {
    public static let delays: [Double] = [0.1, 0.6, 1.5]
}

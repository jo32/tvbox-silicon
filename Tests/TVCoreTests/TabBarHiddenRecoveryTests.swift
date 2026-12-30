import Foundation
import Testing
@testable import TVCore

/// The iPhone dock vanished after returning from a Bilibili watch page to Watch Now (#11030). On iOS 17/18
/// `HoldTabBarHidden` hides `UITabBar.isHidden` directly and hands it back on a UIKit disappear callback that can
/// be missed or overtaken by a late layout pass; the shared ledger lets only a holder that is actually still on
/// screen keep the bar down, and gives the settle check a single decision to make.
@Suite struct TabBarHiddenRecoveryTests {
    private final class Holder {}

    @Test func leavingTheOnlyHolderRestoresTheBar() {
        let ledger = TabBarHiddenLedger()
        let page = Holder()
        ledger.hide(owner: page)
        #expect(ledger.isHiddenByApp)
        #expect(!ledger.shouldRestore)
        #expect(ledger.leave(owner: page))
        #expect(ledger.shouldRestore)
        ledger.markShown()
        #expect(!ledger.isHiddenByApp)
        #expect(!ledger.shouldRestore)
    }

    @Test func watchPageAndPlayerCoverMustBothLeave() {
        let ledger = TabBarHiddenLedger()
        let page = Holder(), cover = Holder()
        ledger.hide(owner: page)
        ledger.note(owner: cover, visible: true)
        #expect(!ledger.leave(owner: cover), "cover leaving over a watch page must keep the bar hidden")
        #expect(ledger.shouldRestore)
        #expect(ledger.leave(owner: page), "watch page leaving last must restore the bar")
    }

    @Test func lateHideAfterHandBackIsStillRecovered() {
        let ledger = TabBarHiddenLedger()
        let page = Holder()
        ledger.hide(owner: page)
        #expect(ledger.leave(owner: page))
        ledger.markShown()
        // A late `viewDidLayoutSubviews` re-hides the bar after `handBack()` has already cleared the owner.
        ledger.note(owner: page, visible: true)
        ledger.hide(owner: page)
        #expect(!ledger.shouldRestore)
        ledger.note(owner: page, visible: false)
        #expect(ledger.shouldRestore, "settle check must restore a bar hidden by the late layout pass")
    }

    @Test func swiftUIOwnedHideIsNeverRestoredByTheLedger() {
        let ledger = TabBarHiddenLedger()
        let page = Holder()
        ledger.note(owner: page, visible: true)
        #expect(!ledger.isHiddenByApp)
        #expect(!ledger.leave(owner: page))
    }

    @Test func settleDelaysCoverTheTransitionAndStayBounded() {
        #expect(TabBarHiddenRecovery.delays == [0.1, 0.6, 1.5])
        #expect(TabBarHiddenRecovery.delays.allSatisfy { $0 > 0 && $0 <= 2 })
    }
}

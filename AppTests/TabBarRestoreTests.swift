import XCTest
@testable import PlaybackHistoryQA

#if os(iOS)
@MainActor final class TabBarRestoreTests: XCTestCase {
    /// After a watch page leaves, Watch Now must get the tab bar back. A hide that stayed put left the dock
    /// gone until the app was restarted (#10187).
    func testBarComesBackWhenThePageOnTopDoesNotHideIt() {
        XCTAssertTrue(TabBarRestore.shouldShow(barHidden: true, topHoldsBar: false),
                      "Watch Now must get the tab bar back after a watch page leaves")
        XCTAssertFalse(TabBarRestore.shouldShow(barHidden: true, topHoldsBar: true),
                       "another watch page keeps the bar hidden")
        XCTAssertFalse(TabBarRestore.shouldShow(barHidden: false, topHoldsBar: false),
                       "a bar that is already showing is left alone")
    }

    /// The zoom pop's completion used to hide the bar whenever UIKit reported the transition cancelled.
    /// After a finished pop that hid the dock on Watch Now until restart (#10187).
    func testCancelledPopHidesTheBarOnlyWhileAHidingPageIsStillOnTop() {
        XCTAssertTrue(TabBarRestore.shouldHideAfterCancel(topHoldsBar: true),
                      "a cancelled pop keeps the watch page's hidden bar")
        XCTAssertFalse(TabBarRestore.shouldHideAfterCancel(topHoldsBar: false),
                       "a finished pop must not hide the bar on Watch Now")
    }
}
#endif

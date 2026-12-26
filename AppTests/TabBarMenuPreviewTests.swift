import XCTest
@testable import PlaybackHistoryQA

#if os(iOS)
import UIKit

@MainActor final class TabBarMenuPreviewTests: XCTestCase {
    /// The long-press menu sits on the whole tab bar. UIKit hides the preview view, so that view must not be the bar
    /// itself: otherwise the icons vanish until the menu finishes dismissing (#10029).
    func testPreviewLeavesTheLiveTabBarInPlace() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let bar = UITabBar(frame: CGRect(x: 16, y: 760, width: 358, height: 64))
        bar.items = [UITabBarItem(title: "More", image: nil, tag: 0)]
        window.addSubview(bar)
        window.isHidden = false
        defer {
            TabBarMenuPreview.removePlatter(from: window)
            window.isHidden = true
        }
        window.layoutIfNeeded()

        let preview = try XCTUnwrap(TabBarMenuPreview.targetedPreview(for: bar))
        XCTAssertFalse(preview.view === bar)
        XCTAssertTrue(preview.view.isDescendant(of: window))
        XCTAssertFalse(bar.isHidden)
        XCTAssertEqual(bar.alpha, 1)
        XCTAssertTrue(bar.window === window)

        let again = try XCTUnwrap(TabBarMenuPreview.targetedPreview(for: bar))
        XCTAssertTrue(again.view === preview.view, "highlight and dismiss share one platter")

        TabBarMenuPreview.removePlatter(from: window)
        XCTAssertFalse(preview.view.isDescendant(of: window))
        XCTAssertTrue(bar.isDescendant(of: window))
    }

    func testPreviewNeedsAWindow() {
        let bar = UITabBar(frame: CGRect(x: 0, y: 0, width: 320, height: 49))
        XCTAssertNil(TabBarMenuPreview.targetedPreview(for: bar))
    }
}
#endif

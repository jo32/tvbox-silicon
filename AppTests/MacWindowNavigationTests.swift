#if os(macOS)
import SwiftUI
import XCTest
@testable import PlaybackHistoryQA

@MainActor final class MacWindowNavigationTests: XCTestCase {
    private func window(_ navigation: MacWindowNavigation, paths: @escaping () -> MacWindowNavigation.Paths) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        attach(navigation, to: window, paths: paths)
        return window
    }

    private func attach(_ navigation: MacWindowNavigation, to window: NSWindow, paths: @escaping () -> MacWindowNavigation.Paths) {
        let host = NSHostingView(rootView: MacWindowCloseObserver(navigation: navigation, paths: paths))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }

    func testOnlyTheLastWindowHandsOffItsStacksOnce() throws {
        let navigation = MacWindowNavigation()
        let first = window(navigation) { [.music: NavigationPath([1])] }
        let sections = SectionPaths()
        sections.path(for: .discover).path = NavigationPath([4])
        let last = window(navigation) {
            sections.snapshot(showing: .music, detailPath: NavigationPath([2, 3]))
        }
        first.close()
        XCTAssertNil(navigation.take())
        last.close()
        let paths = try XCTUnwrap(navigation.take())
        let reopened = SectionPaths()
        XCTAssertEqual(reopened.restore(paths, showing: .music), NavigationPath([2, 3]))
        XCTAssertEqual(reopened.path(for: .discover).path, NavigationPath([4]))
        XCTAssertNil(navigation.take())
    }

    func testClosingAfterGoingBackUsesTheLatestPath() throws {
        let navigation = MacWindowNavigation()
        let main = window(navigation) { [.music: NavigationPath([1, 2])] }
        let host = try XCTUnwrap(main.contentView as? NSHostingView<MacWindowCloseObserver>)
        host.rootView = MacWindowCloseObserver(navigation: navigation) { [.music: NavigationPath([1])] }
        host.layoutSubtreeIfNeeded()
        main.close()
        XCTAssertEqual(navigation.take()?[.music], NavigationPath([1]))
    }

    func testClosingAtTheRootDoesNotBringBackAnArchivedPage() {
        let sections = SectionPaths()
        sections.path(for: .music).path = NavigationPath([1])
        let paths = sections.snapshot(showing: .music, detailPath: NavigationPath())
        XCTAssertTrue(SectionPaths().restore(paths, showing: .music).isEmpty)
    }

    func testRebuildingAClosedWindowForAnotherProfileDoesNotBlockTheLastWindow() {
        let closed = window(MacWindowNavigation()) { [:] }
        closed.close()
        let current = MacWindowNavigation()
        let live = window(current) { [.settings: NavigationPath([1])] }
        // A profile change can rebuild a scene AppKit has already closed.
        attach(current, to: closed) { [:] }
        withExtendedLifetime(closed) { live.close() }
        XCTAssertEqual(current.take()?[.settings], NavigationPath([1]))
    }
}
#endif

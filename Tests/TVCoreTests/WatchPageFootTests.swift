import Foundation
import Testing
@testable import TVCore

@Test func watchPageFootKeepsTheHomeIndicatorOnceThePageFillsTheBottom() {
    // iPhone with a home indicator: the page fills the screen, so the last row still clears it.
    #expect(WatchPageFoot.scrollPadding(homeIndicator: 34) == 58)
    // No home indicator: the page keeps the padding it already had.
    #expect(WatchPageFoot.scrollPadding(homeIndicator: 0) == 24)
    // A negative inset is treated as none, so a bad reading cannot shrink the foot.
    #expect(WatchPageFoot.scrollPadding(homeIndicator: -10) == 24)
}

@Test func watchPageFootDoesNotReserveAHiddenTabBar() {
    // The jumping clip in #10120 was the hidden tab bar's 49 pt strip. Filling the screen
    // leaves only the home indicator in the foot padding, never that strip.
    let homeIndicator: CGFloat = 34
    let hiddenTabBarStrip: CGFloat = 49
    #expect(WatchPageFoot.scrollPadding(homeIndicator: homeIndicator) == WatchPageFoot.basePadding + homeIndicator)
    #expect(WatchPageFoot.scrollPadding(homeIndicator: homeIndicator) != WatchPageFoot.basePadding + homeIndicator + hiddenTabBarStrip)
}

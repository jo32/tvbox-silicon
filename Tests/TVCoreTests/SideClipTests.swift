import CoreGraphics
import Testing
@testable import TVCore

/// iPhone Duo's outer screen upright (#6206, #8492): 466 pt wide, 84 pt of it beside the camera and the side bar,
/// so Watch Now's hero pages are 382 pt wide and 573 pt tall (`DiscoverLayout.heroHeight`).
private let page = CGRect(x: 0, y: 0, width: 382, height: 573)
/// A long name's title frame (80% of the page, centred), on this page and on the next one.
private func title(onPage index: Int) -> CGRect {
    CGRect(x: CGFloat(index) * 382 + 382 * 0.1, y: 573 - 236, width: 382 * 0.8, height: 120)
}

@Test func sideClipKeepsThePagersOwnWidth() {
    let clip = SideClip.rect(page)
    #expect(clip.minX == page.minX && clip.maxX == page.maxX)
    #expect(clip.contains(title(onPage: 0)))
    // The strip beside the page (382 to 466 pt) is where the next page's title showed under the side bar.
    #expect(!clip.intersects(title(onPage: 1)))
    #expect(!clip.intersects(CGRect(x: 382, y: 0, width: 84, height: 573)))
}

@Test func sideClipReachesPastTheTopAndTheFoot() {
    let clip = SideClip.rect(page)
    #expect(clip.minY == -SideClip.reach && clip.maxY == 573 + SideClip.reach)
    // A frame that doesn't start at the origin keeps its own edges.
    let moved = SideClip.rect(CGRect(x: 20, y: 40, width: 300, height: 200))
    #expect(moved.minX == 20 && moved.width == 300 && moved.midY == 140)
}

@Test func sideClipChangesNothingOnAScreenWithoutSideInsets() {
    // An ordinary iPhone upright: the pager is the screen's whole width, and so is its clip.
    let phone = CGRect(x: 0, y: 0, width: 402, height: 603)
    #expect(SideClip.rect(phone).minX == 0 && SideClip.rect(phone).width == 402)
}

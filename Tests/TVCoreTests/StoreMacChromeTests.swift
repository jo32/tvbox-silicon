import CoreGraphics
import Testing
@testable import TVCore

@Test func storeMacChromePadsTheTitleOutOfTheWindowedToolbar() {
    // A 692-point window whose toolbar covers the top 52 points: the store title would otherwise
    // sit under the back button, and the page would keep that same overflow.
    let overlap = StoreMacChrome.overlap(viewMinY: 0, viewMaxY: 692, layoutMinY: 0, layoutMaxY: 640)
    #expect(overlap.top == 52)
    #expect(overlap.bottom == 0)
}

@Test func storeMacChromeLeavesAPageAlreadyInsideTheContentLayout() {
    let overlap = StoreMacChrome.overlap(viewMinY: 0, viewMaxY: 640, layoutMinY: 0, layoutMaxY: 640)
    #expect(overlap == StoreMacChrome.Overlap(top: 0, bottom: 0))
}

@Test func storeMacChromePadsAPageThatRunsPastTheBottom() {
    let overlap = StoreMacChrome.overlap(viewMinY: -20, viewMaxY: 640, layoutMinY: 0, layoutMaxY: 640)
    #expect(overlap.top == 0)
    #expect(overlap.bottom == 20)
}

import Testing
@testable import TVCore

@Suite("IPadSidebarPlacement")
struct IPadSidebarPlacementTests {
    @Test("startsInTopBar resolves remembered and explicit placements")
    func startsInTopBar() {
        #expect(IPadSidebarPlacement.remember.startsInTopBar(remembered: false) == false)
        #expect(IPadSidebarPlacement.remember.startsInTopBar(remembered: true) == true)
        #expect(IPadSidebarPlacement.sidebar.startsInTopBar(remembered: true) == false)
        #expect(IPadSidebarPlacement.topBar.startsInTopBar(remembered: false) == true)
    }
}

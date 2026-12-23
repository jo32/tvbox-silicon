import Foundation
import Testing
@testable import TVCore

@Test func dockedPanelTilesUseTheCardRatherThanTheMovingList() {
    // #9006: the 336pt card itself stayed the same size during the drag. A List which
    // traded a side margin for its safe area could cross the 320pt four-column threshold.
    let cardWidth: CGFloat = 336
    let nominalWidth = PlayerPanelLayout.tileWidth(panelWidth: cardWidth)
    #expect(nominalWidth == 304)
    #expect(PlayerPanelLayout.tileColumns(contentWidth: nominalWidth) == 3)
    #expect(PlayerPanelLayout.tileColumns(contentWidth: nominalWidth + PlayerPanelLayout.inset) == 4)
}

@Test func dockedPanelTilesStillRespondToActualWindowChanges() {
    func across(_ width: CGFloat) -> Int {
        PlayerPanelLayout.tileColumns(contentWidth: PlayerPanelLayout.tileWidth(panelWidth: width))
    }
    #expect(across(380) == 4)
    #expect(across(600) == 4)
    #expect(across(352) == 4)
    #expect(across(351) == 3)
    #expect(across(270) == 3)
    #expect(across(269) == 2)
    #expect(across(0) == 1)
    #expect(across(.infinity) == 1)
}

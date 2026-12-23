import Testing
@testable import TVCore

@Suite struct EpisodeSidePanelTests {
    @Test func wideLandscapePlayerShowsSidePanel() {
        #expect(EpisodeSidePanel.offered(width: 700, height: 330, inline: false))
        #expect(EpisodeSidePanel.offered(width: 1024, height: 768, inline: false))
    }

    @Test func inlinePortraitNarrowOrUnmeasuredPlayerKeepsSheet() {
        #expect(!EpisodeSidePanel.offered(width: 700, height: 330, inline: true))
        #expect(!EpisodeSidePanel.offered(width: 768, height: 1024, inline: false))
        #expect(!EpisodeSidePanel.offered(width: 500, height: 330, inline: false))
        #expect(!EpisodeSidePanel.offered(width: 700, height: 200, inline: false))
        #expect(!EpisodeSidePanel.offered(width: 0, height: 0, inline: false))
        #expect(!EpisodeSidePanel.offered(width: .infinity, height: 330, inline: false))
    }

    @Test func panelWidthStaysBelowHalfAndHasUpperBound() {
        #expect(EpisodeSidePanel.width(for: 600) == 270)
        #expect(EpisodeSidePanel.width(for: 1200) == 360)
        #expect(EpisodeSidePanel.width(for: 0) == 0)
        #expect(EpisodeSidePanel.width(for: .infinity) == 0)
    }
}

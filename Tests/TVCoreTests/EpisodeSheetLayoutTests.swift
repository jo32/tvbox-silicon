import Testing
@testable import TVCore

@Suite struct EpisodeSheetLayoutTests {
    @Test func explicitGridOverridesLongNames() {
        // The #10850 report: Grid View picked, long episode names, still one column.
        #expect(!EpisodeSheetLayout.singleColumn(listOnly: false, chosen: true, longNames: true))
        #expect(!EpisodeSheetLayout.singleColumn(listOnly: false, chosen: true, longNames: false))
    }

    @Test func explicitListIsAlwaysOneColumn() {
        #expect(EpisodeSheetLayout.singleColumn(listOnly: true, chosen: true, longNames: true))
        #expect(EpisodeSheetLayout.singleColumn(listOnly: true, chosen: true, longNames: false))
    }

    @Test func neverPickedKeepsTheOldFallback() {
        // No pick yet: long names still fall back to rows, short names still get the grid.
        #expect(EpisodeSheetLayout.singleColumn(listOnly: false, chosen: false, longNames: true))
        #expect(!EpisodeSheetLayout.singleColumn(listOnly: false, chosen: false, longNames: false))
    }

    @Test func savedListViewSurvivesWithoutAPick() {
        // A List View saved before `chosen` existed is still a list, not reset to the grid.
        #expect(EpisodeSheetLayout.singleColumn(listOnly: true, chosen: false, longNames: false))
        #expect(EpisodeSheetLayout.singleColumn(listOnly: true, chosen: false, longNames: true))
    }
}

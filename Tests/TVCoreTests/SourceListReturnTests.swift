import Testing
@testable import TVCore

@Test func returningToASourceListGoesBackToTheOpenedSource() {
    let keys = (0..<20).map { "site\($0)" }
    #expect(SourceListReturn.target(lastOpened: "site12", keys: keys, searching: false, picking: false) == "site12")
    // Among the first few it is already on screen; scrolling would push the top of the list away.
    #expect(SourceListReturn.target(lastOpened: "site4", keys: keys, searching: false, picking: false) == nil)
    #expect(SourceListReturn.target(lastOpened: "site5", keys: keys, searching: false, picking: false) == "site5")
    // Nothing opened, gone from the list, searching, or picking: stay put.
    #expect(SourceListReturn.target(lastOpened: nil, keys: keys, searching: false, picking: false) == nil)
    #expect(SourceListReturn.target(lastOpened: "gone", keys: keys, searching: false, picking: false) == nil)
    #expect(SourceListReturn.target(lastOpened: "site12", keys: keys, searching: true, picking: false) == nil)
    #expect(SourceListReturn.target(lastOpened: "site12", keys: keys, searching: false, picking: true) == nil)
}

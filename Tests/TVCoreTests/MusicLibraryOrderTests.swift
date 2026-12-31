import Foundation
import Testing
@testable import TVCore

/// My Library keeps the listener's order, also for a place that goes away and comes back (#10917).
@Test func musicLibraryOrderSurvivesAbsentPlaces() {
    let arrange = { (ids: [String], saved: String) in MusicLibraryOrder.arrange(ids, saved: saved) { $0 } }
    #expect(arrange(["a", "b", "c"], "") == ["a", "b", "c"])
    let saved = MusicLibraryOrder.storing(["c", "b", "a"], preserving: "")
    #expect(arrange(["a", "b", "c"], saved) == ["c", "b", "a"])
    #expect(arrange(["a", "c"], saved) == ["c", "a"])
    let moved = MusicLibraryOrder.storing(["a", "c"], preserving: saved)
    #expect(arrange(["a", "b", "c"], moved) == ["a", "c", "b"])
    #expect(arrange(["a", "b", "c", "d"], saved) == ["c", "d", "b", "a"])
}

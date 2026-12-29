import CoreGraphics
import Testing
@testable import TVCore

@Test func swipeHistoryAddsCrossedCardsWithoutSelectingTheBoundingRectangle() {
    let frames = ["a": CGRect(x: 0, y: 0, width: 10, height: 10),
                  "b": CGRect(x: 20, y: 20, width: 10, height: 10),
                  "untouched": CGRect(x: 20, y: 0, width: 10, height: 10)]
    var selected: Set<String> = ["previous"]
    var swipe = HistorySwipeSelection(start: CGPoint(x: 5, y: 5), adding: true)
    swipe.visit(CGPoint(x: 25, y: 25), frames: frames, eligible: Set(frames.keys), selected: &selected)
    #expect(selected == ["a", "b", "previous"])
    swipe.visit(CGPoint(x: 5, y: 5), frames: frames, eligible: Set(frames.keys), selected: &selected)
    #expect(selected == ["a", "b", "previous"])
}

@Test func swipeHistoryRemovesAndIgnoresStaleFrames() {
    let frames = ["a": CGRect(x: 0, y: 0, width: 10, height: 10),
                  "b": CGRect(x: 20, y: 0, width: 10, height: 10),
                  "hidden": CGRect(x: 40, y: 0, width: 10, height: 10)]
    var selected: Set<String> = ["a", "b", "hidden"]
    var swipe = HistorySwipeSelection(start: CGPoint(x: 5, y: 5), adding: false)
    swipe.visit(CGPoint(x: 45, y: 5), frames: frames, eligible: ["a", "b"], selected: &selected)
    #expect(selected == ["hidden"])
    swipe.visit(CGPoint(x: 5, y: 5), frames: frames, eligible: ["a", "b"], selected: &selected)
    #expect(selected == ["hidden"])
}

/// The bookshelf's drag (#10742): only the books the page shows can be ticked by it, so a book
/// ticked under an earlier search keeps its tick, and a drag starting on a ticked cover unticks the run.
@Test func swipeSelectionOnTheBookshelfOnlyTicksShownBooks() {
    let frames = ["a": CGRect(x: 0, y: 0, width: 10, height: 10),
                  "b": CGRect(x: 20, y: 0, width: 10, height: 10),
                  "c": CGRect(x: 40, y: 0, width: 10, height: 10),
                  "hidden": CGRect(x: 60, y: 0, width: 10, height: 10)]
    var selected: Set<String> = ["hidden"]
    var swipe = HistorySwipeSelection(start: CGPoint(x: 5, y: 5), adding: true)
    swipe.visit(CGPoint(x: 65, y: 5), frames: frames, eligible: ["a", "b", "c"], selected: &selected)
    #expect(selected == ["a", "b", "c", "hidden"])
    var unticking = HistorySwipeSelection(start: CGPoint(x: 45, y: 5), adding: false)
    unticking.visit(CGPoint(x: 5, y: 5), frames: frames, eligible: ["a", "b", "c"], selected: &selected)
    #expect(selected == ["hidden"])
}

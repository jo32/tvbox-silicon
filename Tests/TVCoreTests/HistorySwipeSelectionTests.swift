import CoreGraphics
import Testing
@testable import TVCore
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

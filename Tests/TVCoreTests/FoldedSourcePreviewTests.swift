import Foundation
import Testing
@testable import TVCore

@Test func foldedSourcesPreferRecentEnabledThenExistingOrder() {
    let entries = ["new", "disabled", "recent", "older", "unknown"]
    let dates = ["disabled": Date(timeIntervalSince1970: 100),
                 "recent": Date(timeIntervalSince1970: 30),
                 "older": Date(timeIntervalSince1970: 20)]
    #expect(FoldedSourcePreview.active(entries, enabled: { $0 != "disabled" }) { dates[$0] } ==
            ["recent", "older", "new"])
    #expect(entries == ["new", "disabled", "recent", "older", "unknown"])
}

@Test func foldedSourcesDoNotGuessDatesOrShowDisabledEntries() {
    let entries = [1, 2, 3, 4, 5]
    #expect(FoldedSourcePreview.active(entries, enabled: { $0.isMultiple(of: 2) }) { _ in nil } == [2, 4])
    #expect(FoldedSourcePreview.active(entries, enabled: { _ in false }) { _ in nil }.isEmpty)
    #expect(FoldedSourcePreview.active(entries, enabled: { _ in true }) { _ in nil } == [1, 2, 3])
    #expect(FoldedSourcePreview.active(entries, enabled: { _ in true }) { _ in Date(timeIntervalSince1970: 1) } == [1, 2, 3])
}

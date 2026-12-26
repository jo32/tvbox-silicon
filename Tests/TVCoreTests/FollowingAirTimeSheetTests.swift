import Foundation
import Testing

/// Set Air Time is opened from a context menu. The views can't run in a unit test, so this reads the source:
/// `sheet(isPresented:)` plus `if let` on the captured origin presented a blank sheet (#10084), because the first
/// presentation can still see that origin as nil.
@Test func setAirTimeSheetPresentsWithTheCapturedOrigin() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appending(path: "App/DiscoverFollowing.swift"), encoding: .utf8)
    #expect(text.contains(".sheet(item: $airTimeEdit)"))
    #expect(text.contains("FollowingReferenceTimeEditor(show: show, origin: edit.origin"))
    #expect(!text.contains("if let origin = editOrigin"))
    #expect(!text.contains(".sheet(isPresented: $editingTime)"))
}

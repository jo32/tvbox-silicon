import Testing
@testable import TVCore

@Test func turntableShelfFocusPublishesOnlyWhenTheFrontRecordChanges() {
    #expect(TurntableShelfFocus.published(current: 2, next: 2) == nil)
    #expect(TurntableShelfFocus.published(current: 0, next: 0) == nil)
    #expect(TurntableShelfFocus.published(current: 2, next: 3) == 3)
    #expect(TurntableShelfFocus.published(current: 3, next: 1) == 1)
}

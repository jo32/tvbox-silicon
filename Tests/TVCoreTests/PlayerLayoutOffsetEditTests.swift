import Testing
@testable import TVCore
@Suite struct PlayerLayoutOffsetEditTests {
    @Test func aDragAppendsAfterTheChain() {
        let script = "export default () => HStack(Back().glass(), Title())"
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 12, dy: -4, to: script)
            == "export default () => HStack(Back().glass().offset(12, -4) /* Yingxia preview */, Title())")
        #expect(PlayerLayoutOffsetEdit.applying(part: "Title", dx: 0, dy: 8, to: script)
            == "export default () => HStack(Back().glass(), Title().offset(0, 8) /* Yingxia preview */)")
    }
    @Test func aWrappedPartKeepsItsGlassAndStopsBeforeAlign() {
        let script = "icon(Lock(), size.lock).glass(glass.lock).padding({ horizontal: 16 }).align(lockSide)"
        #expect(PlayerLayoutOffsetEdit.applying(part: "Lock", dx: 6, dy: 10, to: script)
            == "icon(Lock(), size.lock).glass(glass.lock).padding({ horizontal: 16 }).offset(6, 10) /* Yingxia preview */.align(lockSide)")
    }
    @Test func optionsWithBracesAndStringsAreSteppedOver() {
        let script = "HStack(Back(), SeekBar({ thickness: 4 }).font(13, \"medium\"), Tags({ show: [\"range\"] }).size(13))"
        #expect(PlayerLayoutOffsetEdit.applying(part: "SeekBar", dx: -2, dy: 3, to: script)?.contains("SeekBar({ thickness: 4 }).font(13, \"medium\").offset(-2, 3)") == true)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Tags", dx: 1, dy: 1, to: script)?.contains("Tags({ show: [\"range\"] }).size(13).offset(1, 1)") == true)
    }
    @Test func aSecondDragAddsAndDraggingBackRemoves() {
        let once = PlayerLayoutOffsetEdit.applying(part: "Back", dx: 12, dy: -4, to: "Back().glass()")!
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 3, dy: 4, to: once) == "Back().glass().offset(15, 0) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: -12, dy: 4, to: once) == "Back().glass()")
    }
    @Test func aHandWrittenOffsetIsLeftAlone() {
        let script = "Back().offset(5, 5).glass(), Title().offset(1, 2) /* Yingxia preview */"
        let dragged = PlayerLayoutOffsetEdit.applying(part: "Back", dx: 2, dy: 0, to: script)!
        #expect(dragged == "Back().offset(5, 5).glass().offset(2, 0) /* Yingxia preview */, Title().offset(1, 2) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.resettingOffsets(in: dragged) == "Back().offset(5, 5).glass(), Title()")
        #expect(PlayerLayoutOffsetEdit.resettingOffsets(in: "Back().offset(5, 5)") == "Back().offset(5, 5)")
    }
    @Test func whatCannotBePlacedChangesNothing() {
        #expect(PlayerLayoutOffsetEdit.applying(part: "Settings", dx: 4, dy: 4, to: "Back()") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 4, dy: 4, to: "// Back()\nText(\"Back()\")") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 4, dy: 4, to: "Back(") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 0, dy: 0, to: "Back()") == "Back()")
    }
}

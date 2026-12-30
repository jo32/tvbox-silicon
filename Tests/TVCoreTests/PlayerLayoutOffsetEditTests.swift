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
        #expect(PlayerLayoutOffsetEdit.resettingPreviewEdits(in: dragged) == "Back().offset(5, 5).glass(), Title()")
        #expect(PlayerLayoutOffsetEdit.resettingPreviewEdits(in: "Back().offset(5, 5)") == "Back().offset(5, 5)")
    }
    @Test func whatCannotBePlacedChangesNothing() {
        #expect(PlayerLayoutOffsetEdit.applying(part: "Settings", dx: 4, dy: 4, to: "Back()") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 4, dy: 4, to: "// Back()\nText(\"Back()\")") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 4, dy: 4, to: "Back(") == nil)
        #expect(PlayerLayoutOffsetEdit.applying(part: "Back", dx: 0, dy: 0, to: "Back()") == "Back()")
    }
    @Test func scaleStepsClampAndBackAtOneIsRemoved() {
        let once = PlayerLayoutOffsetEdit.settingScale(part: "Back", tenths: 12, to: "Back().glass()")!
        #expect(once == "Back().glass().scale(1.2) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.marked(part: "Back", in: once)?.scale == 1.2)
        #expect(PlayerLayoutOffsetEdit.settingScale(part: "Back", tenths: 25, to: once) == "Back().glass().scale(2) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.settingScale(part: "Back", tenths: 1, to: once) == "Back().glass().scale(0.5) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.settingScale(part: "Back", tenths: 10, to: once) == "Back().glass()")
        // A hand-written scale stays; the marked one multiplies it and resets alone.
        let both = PlayerLayoutOffsetEdit.settingScale(part: "Back", tenths: 12, to: "Back().scale(1.5).glass()")!
        #expect(both == "Back().scale(1.5).glass().scale(1.2) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.resetting(part: "Back", in: both) == "Back().scale(1.5).glass()")
    }
    @Test func hidingWritesOpacityZeroAndShowingRemovesIt() {
        let hidden = PlayerLayoutOffsetEdit.settingHidden(part: "Title", true, to: "Title().opacity(0.8)")!
        #expect(hidden == "Title().opacity(0.8).opacity(0) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.marked(part: "Title", in: hidden)?.hidden == true)
        #expect(PlayerLayoutOffsetEdit.settingHidden(part: "Title", true, to: hidden) == hidden)
        #expect(PlayerLayoutOffsetEdit.settingHidden(part: "Title", false, to: hidden) == "Title().opacity(0.8)")
    }
    @Test func resettingOnePartLeavesTheOthersAndTheHandWritten() {
        let script = "Back().offset(3, 4) /* Yingxia preview */.scale(1.2) /* Yingxia preview */.opacity(0) /* Yingxia preview */, Title().offset(1, 2) /* Yingxia preview */"
        let marked = PlayerLayoutOffsetEdit.marked(part: "Back", in: script)
        #expect(marked?.x == 3 && marked?.y == 4 && marked?.scale == 1.2 && marked?.hidden == true)
        #expect(PlayerLayoutOffsetEdit.resetting(part: "Back", in: script) == "Back(), Title().offset(1, 2) /* Yingxia preview */")
        #expect(PlayerLayoutOffsetEdit.resettingPreviewEdits(in: script) == "Back(), Title()")
        #expect(PlayerLayoutOffsetEdit.hasPreviewEdits(in: "Back().scale(2).opacity(0)") == false)
        #expect(PlayerLayoutOffsetEdit.settingScale(part: "Settings", tenths: 12, to: "Back()") == nil)
        #expect(PlayerLayoutOffsetEdit.settingHidden(part: "Settings", true, to: "Back()") == nil)
        #expect(PlayerLayoutOffsetEdit.resetting(part: "Settings", in: "Back()") == nil)
        #expect(PlayerLayoutOffsetEdit.marked(part: "Settings", in: "Back()") == nil)
    }
    @Test func aDragSnapsToGuidesThenTheGrid() {
        let frame = PlayerLayoutSnap.Frame(x: 100, y: 100, width: 40, height: 40)
        let other = PlayerLayoutSnap.Frame(x: 200, y: 20, width: 40, height: 40)
        // Edges onto the other part's edge lines, guides reported.
        let guided = PlayerLayoutSnap.snapped(dx: 97, dy: -57, frame: frame, others: [other], canvasWidth: 800, canvasHeight: 400)
        #expect(guided.dx == 100 && guided.dy == -60 && guided.guideX == 200 && guided.guideY == 40)
        // Edge onto the canvas edge beats the grid.
        let edged = PlayerLayoutSnap.snapped(dx: -96, dy: 0, frame: frame, others: [], canvasWidth: 800, canvasHeight: 400)
        #expect(edged.dx == -100 && edged.guideX == 0)
        // Near a multiple of eight lands on it; between multiples stays where it was dragged.
        #expect(PlayerLayoutSnap.snapped(dx: 13, dy: 11, frame: frame, others: [], canvasWidth: 800, canvasHeight: 400).dx == 16)
        let free = PlayerLayoutSnap.snapped(dx: 12, dy: -12, frame: frame, others: [], canvasWidth: 800, canvasHeight: 400)
        #expect(free.dx == 12 && free.dy == -12 && free.guideX == nil && free.guideY == nil)
    }
    @Test func previewEditsUndoAndRedoUntilTheScriptMovesOn() {
        var history = PlayerLayoutHistory()
        #expect(!history.canUndo && !history.canRedo)
        history.record(before: "a", after: "a")
        #expect(!history.canUndo)
        history.record(before: "a", after: "b")
        history.record(before: "b", after: "c")
        #expect(history.undo(current: "c") == "b")
        #expect(history.undo(current: "b") == "a")
        #expect(history.undo(current: "a") == nil)
        #expect(history.redo(current: "a") == "b")
        // A new edit after undoing clears redo.
        #expect(history.undo(current: "b") == "a")
        history.record(before: "a", after: "d")
        #expect(!history.canRedo && history.redo(current: "a") == nil)
        // Typing in the code since the edit: undo refuses rather than reverting the typing.
        #expect(history.undo(current: "d typed over") == nil)
        #expect(history.undo(current: "d") == "a")
    }
}

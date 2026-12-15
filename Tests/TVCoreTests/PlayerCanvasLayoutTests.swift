import Foundation
import Testing
@testable import TVCore

// Player-canvas custom buttons (#canvas): the fixed slotted areas and the control bound to each one. A merge that
// drops the layout model, renumbers a slot, or breaks the saved value fails here.

@Test func playerCanvasHasTheTwentyEightFixedSlots() {
    #expect(PlayerCanvasSlots.count == 28)
    #expect(Set(PlayerCanvasSlots.all.map(\.id)).count == 28)
    // Every slot is a real area: fractions stay inside the picture, with a positive size.
    for slot in PlayerCanvasSlots.all {
        #expect(slot.x >= 0 && slot.x < 1)
        #expect(slot.y >= 0 && slot.y < 1)
        #expect(slot.width > 0 && slot.x + slot.width <= 1.001)
        #expect(slot.height > 0 && slot.y + slot.height <= 1.001)
        #expect(PlayerCanvasSlots.slot(id: slot.id) == slot)
    }
    #expect(PlayerCanvasSlots.slot(id: 99) == nil)
}

@Test func playerCanvasLayoutRoundTripsThroughJSON() {
    var layout = PlayerCanvasLayout.empty
    #expect(layout.action(in: 0) == nil)
    layout.set(.playPause, in: 0)
    layout.set(.episodes, in: 6)
    layout.set(.danmaku, in: 22)
    #expect(layout.action(in: 0) == .playPause)
    #expect(layout.action(in: 6) == .episodes)
    #expect(layout.action(in: 22) == .danmaku)

    let data = layout.encoded()!
    let decoded = PlayerCanvasLayout.decode(data)!
    #expect(decoded == layout)
    #expect(decoded.action(in: 6) == .episodes)

    layout.set(nil, in: 6)
    #expect(layout.action(in: 6) == nil)
}

@Test func playerCanvasLayoutDropsUnknownSlotsAndActions() {
    // A layout saved by a newer build: an action this build doesn't know and a slot that no longer exists must not
    // stop the slots that do exist from loading.
    let json = #"{"0":"playPause","5":"brandNewAction","999":"episodes"}"#.data(using: .utf8)!
    let decoded = PlayerCanvasLayout.decode(json)!
    #expect(decoded.action(in: 0) == .playPause)
    #expect(decoded.action(in: 5) == nil)
    #expect(decoded.bindings.count == 1)
    #expect(PlayerCanvasLayout.decode(Data("not json".utf8)) == nil)
}

@Test func playerCanvasActionsHaveDistinctStoredValues() {
    let all = PlayerCanvasAction.allCases
    #expect(Set(all.map(\.rawValue)).count == all.count)
    // Every stored value survives a round trip, so a saved layout never resolves to the wrong control.
    for action in all {
        #expect(PlayerCanvasAction(rawValue: action.rawValue) == action)
        #expect(action.symbol.isEmpty == false)
        #expect(action.labelKey.isEmpty == false)
    }
}

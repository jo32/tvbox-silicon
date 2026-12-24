import Foundation
import Testing
@testable import TVCore

@Test func pluginDialogFieldsKeepOrderAndTypedDefaults() throws {
    let json = ##"""
    {"msg":"  ","error":" failure ","notices":[" first "," ",{},"second"],"ui":{"clipboard":"","windows":[
      {"id":1,"title":"","cancelable":false,"choice":"multi","items":[{"text":"A","checked":true},{"text":"B","checked":false},{"text":"C"}],
       "buttons":[{"id":-1,"text":"Apply","role":"positive","enabled":false},{"text":"missing id"},{"id":-2,"text":"Cancel","role":"unknown"}],
       "background":"#80112233","root":{"id":9,"type":"future","axis":"unknown","background":"#FF000000","text":"Root",
          "children":[{"id":10,"type":"slider","min":2,"max":10,"progress":4,"step":0,"gravity":5,"padding":[1,2,3,4],"text":"Child"},
                      {"id":11,"type":"input","enabled":false,"padding":[1,2,3],"hint":"","image":"!"}]}
      },null,{"id":2,"choice":"unknown","root":{"background":"#FFFFFFFF"}}]}}
    """##
    let screen = PluginScreen(json: try JSONDecoder().decode([String: JSONValue].self, from: Data(json.utf8)))
    #expect(screen.message == nil && screen.clipboard == nil && screen.error == "failure")
    #expect(screen.notices == ["first", "second"])
    #expect(screen.windows.map(\.id) == [1, 2])
    let first = try #require(screen.windows.first)
    #expect(first.title == nil && !first.cancelable && first.choice == .multi)
    #expect(first.items.map(\.text) == ["A", "B", "C"])
    #expect(first.items.map(\.checked) == [true, false, nil])
    #expect(first.buttons.map(\.id) == [-1, -2])
    #expect(first.buttons.map(\.role) == [.positive, .neutral])
    #expect(first.buttons.map(\.enabled) == [false, true])
    #expect(first.surface == PluginColor(hex: "#80112233"))
    let root = try #require(first.root)
    #expect(root.kind == .view && root.axis == .v && root.enabled)
    #expect(root.spokenText == "Root, Child")
    let slider = try #require(root.children.first)
    #expect(slider.minimum == 2 && slider.maximum == 10 && slider.progress == 4 && slider.step == 1)
    #expect(slider.trailing && !slider.centered && slider.padding == [1, 2, 3, 4])
    let input = try #require(root.children.last)
    #expect(!input.enabled && input.padding == nil && input.hint == nil && input.image == nil)
    let second = try #require(screen.windows.last)
    #expect(second.cancelable && second.choice == .plain && second.surface == PluginColor(hex: "#FFFFFFFF"))
}

@Test func pluginARGBPreservesAlphaAndRejectsMalformedColors() throws {
    let color = try #require(PluginColor(hex: "#80112233"))
    #expect(color.alpha == 128.0 / 255)
    #expect(color.red == 17.0 / 255 && color.green == 34.0 / 255 && color.blue == 51.0 / 255)
    #expect(PluginColor(hex: "#FF000000")?.luminance == 0)
    for value in ["#112233", "FF112233", "#GG112233", "#0011223344"] {
        #expect(PluginColor(hex: value) == nil)
    }
}

@Test func pluginEventsEncodeNumericFieldsAndOnlyCompleteTouchCoordinates() throws {
    let event = PluginEvent(window: 1, kind: .item, index: 0, values: [2: .number(0), 3: .on(false), 4: .text("")])
    let payload = try #require(JSONSerialization.jsonObject(with: Data(event.json.utf8)) as? [String: Any])
    #expect(payload["index"] as? Int == 0 && payload["view"] == nil)
    let values = try #require(payload["values"] as? [String: Any])
    #expect(values["2"] as? Int == 0 && values["3"] as? Bool == false && values["4"] as? String == "")
    let partial = PluginEvent(window: 1, kind: .touch, x: 1)
    let touch = try #require(JSONSerialization.jsonObject(with: Data(partial.json.utf8)) as? [String: Any])
    #expect(touch["x"] == nil && touch["y"] == nil && touch["values"] == nil)
}

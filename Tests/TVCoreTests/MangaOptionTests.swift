import Foundation
import Testing
@testable import TVCore

/// A search `multi-select` option (tags picked several at a time): its default picks survive parsing
/// in the forms scripts write them, and the value handed to `load` is Venera's JSON array string.
@Test func mangaMultiSelectOptionDefaults() throws {
    func info(defaultValue: Any?) throws -> MangaSourceInfo {
        var option: [String: Any] = ["type": "multi-select", "label": "tags",
                                     "options": ["a-Alpha", "b-Beta", "c-Gamma"]]
        if let defaultValue { option["default"] = defaultValue }
        return try MangaSourceInfo(["key": "multitest", "name": "Multi Test",
                                    "search": ["optionList": [option]]])
    }
    #expect(try info(defaultValue: ["b", "a"]).searchOptions.first?.defaultOptionValue == "[\"b\",\"a\"]")
    #expect(try info(defaultValue: "[\"c\"]").searchOptions.first?.defaultOptionValue == "[\"c\"]")
    #expect(try info(defaultValue: "a").searchOptions.first?.defaultOptionValue == "[\"a\"]")
    #expect(try info(defaultValue: nil).searchOptions.first?.defaultOptionValue == "[]")
    // A default naming no choice is dropped rather than sent to the script.
    #expect(try info(defaultValue: ["zzz"]).searchOptions.first?.defaultOptionValue == "[]")
    #expect(MangaSourceInfo.Option.decodeMulti("[\"a\",\"b\"]") == ["a", "b"])
    #expect(MangaSourceInfo.Option.decodeMulti("not json") == [])
}

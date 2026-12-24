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

/// A category option may name the categories it belongs to (`showWhen`) or stays away
/// from (`notShowWhen`): Venera drops the rest before showing rows and before handing
/// `load` its options, so the visible list keeps script order with no gaps for a
/// source reading values by position.
@Test func mangaCategoryOptionVisibility() throws {
    let info = try MangaSourceInfo(["key": "showwhentest", "name": "ShowWhen Test",
                                    "categoryComics": ["optionList": [
                                        ["label": "sort", "options": ["new-New", "hot-Hot"]],
                                        ["label": "onlyA", "options": ["x-X"], "showWhen": ["A", "B"]],
                                        ["label": "notA", "options": ["y-Y"], "notShowWhen": ["A"]],
                                        ["label": "never", "options": ["z-Z"], "showWhen": [String]()],
                                        ["label": "both", "options": ["w-W"], "showWhen": ["A"], "notShowWhen": ["A"]],
                                    ]]])
    #expect(info.categoryOptions.count == 5)
    #expect(info.visibleCategoryOptions(for: "A").map(\.label) == ["sort", "onlyA"])
    #expect(info.visibleCategoryOptions(for: "B").map(\.label) == ["sort", "onlyA", "notA"])
    #expect(info.visibleCategoryOptions(for: "C").map(\.label) == ["sort", "notA"])
    // The values `load` receives line up with the visible rows, position for position.
    #expect(info.visibleCategoryOptions(for: "A").map(\.defaultOptionValue) == ["new", "x"])
}

/// Many sources name their categories after themselves: beside the source's own name that read as two sources (#9071).
@Test func mangaCategoryTitleThatIsTheSourcesNameIsNotRepeated() throws {
    func title(_ value: Any?) throws -> String? {
        var item: [String: Any] = ["key": "demo", "name": "Demo Comics", "translation": ["tags": "Tags"]]
        if let value { item["category"] = ["title": value, "parts": [[String: Any]]()] }
        return try MangaSourceInfo(item).ownCategoryTitle
    }
    #expect(try title("Demo Comics") == nil)
    #expect(try title("demo comics ") == nil)
    #expect(try title("demo") == nil)
    #expect(try title("") == nil)
    #expect(try title(nil) == nil)
    #expect(try title("tags") == "Tags")
}

/// A script listing the same option value twice: the chips are keyed by value, so the repeat
/// would collide in SwiftUI and selection could not tell the rows apart. The first row wins,
/// in category/search options and in ranking options alike.
@Test func mangaDuplicateOptionValuesKeepFirst() throws {
    let info = try MangaSourceInfo(["key": "duptest", "name": "Dup Test",
                                    "categoryComics": ["optionList": [["label": "sort",
                                                                       "options": ["new-New", "hot-Hot", "new-Newest"]]],
                                                       "ranking": ["options": ["day-Day", "week-Week", "day-Today"]]],
                                    "search": ["optionList": [["label": "tags", "type": "multi-select",
                                                               "options": ["a-Alpha", "a-Alpha Again", "b-Beta"]]]]])
    #expect(info.categoryOptions.first?.choices.map(\.value) == ["new", "hot"])
    #expect(info.categoryOptions.first?.choices.map(\.text) == ["New", "Hot"])
    #expect(info.rankingOptions.map(\.value) == ["day", "week"])
    #expect(info.searchOptions.first?.choices.map(\.value) == ["a", "b"])
}

/// Labels and values are decoded together: an invalid option with only a label
/// must not leave that label on the next valid option.
@Test func mangaSettingOptionsKeepLabelsPairedWithValues() throws {
    let options: [[String: Any]] = [
        ["text": "Auto"],
        ["value": "low", "text": "Low"],
        ["value": NSNull(), "text": "Invalid"],
        ["value": NSNumber(value: 2), "text": "Medium"],
        ["value": "high"],
        ["value": NSNumber(value: 3.5)],
        ["value": "", "text": ""]
    ]
    let info = try MangaSourceInfo([
        "key": "settingtest",
        "settings": [["key": "quality", "type": "select", "options": options, "default": NSNumber(value: 2)]]
    ])
    let setting = try #require(info.settings.first)
    #expect(setting.options == ["low", "2", "high", "3.5", ""])
    #expect(setting.optionTexts == ["Low", "Medium", "high", "3.5", ""])
    #expect(setting.defaultValue == "2")
}

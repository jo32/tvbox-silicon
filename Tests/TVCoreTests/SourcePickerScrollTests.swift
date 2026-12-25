import Testing
@testable import TVCore

private let keys = (0..<20).map { "source-\($0)" }

@Test func pickerOpensOnTheCurrentSourceDownTheList() {
    #expect(SourcePickerScroll.target(picked: "source-12", visibleKeys: keys) == "source-12")
    #expect(SourcePickerScroll.target(picked: "source-5", visibleKeys: keys) == "source-5")
}

@Test func pickerDoesNotScrollForAChoiceAlreadyAtTheTop() {
    for key in keys.prefix(5) {
        #expect(SourcePickerScroll.target(picked: key, visibleKeys: keys) == nil)
    }
}

@Test func pickerDoesNotScrollToAChoiceThatIsNotOnThePage() {
    #expect(SourcePickerScroll.target(picked: "elsewhere", visibleKeys: keys) == nil)
    #expect(SourcePickerScroll.target(picked: nil, visibleKeys: keys) == nil)
    #expect(SourcePickerScroll.target(picked: "source-12", visibleKeys: []) == nil)
}

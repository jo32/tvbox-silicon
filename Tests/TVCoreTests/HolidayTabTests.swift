import Testing
@testable import TVCore

private func arranged(_ place: HolidayTab.Place?, _ bar: String, _ more: String, slots: Int = 4) -> String {
    let result = HolidayTab.arrange("H", at: place, bar: bar.map(String.init), more: more.map(String.init), slots: slots)
    return result.bar.joined() + "|" + result.more.joined()
}

@Test func theHolidaysTabIsInMoreExceptTheFirstTimeAHolidayComes() {
    #expect(HolidayTab.place(chosen: nil, usual: .more, arriving: true) == .last)
    #expect(HolidayTab.place(chosen: nil, usual: .more, arriving: false) == .more)
    // The viewer's own choice wins, also on arrival.
    #expect(HolidayTab.place(chosen: .more, usual: .more, arriving: true) == .more)
    #expect(HolidayTab.place(chosen: .first, usual: .more, arriving: false) == .first)
}

@Test func theHolidaysTabTakesNoTabsPlaceForGood() {
    #expect(arranged(.more, "ABCD", "EF") == "ABCD|HEF")
    #expect(arranged(.last, "ABCD", "EF") == "ABCH|DEF")
    #expect(arranged(.first, "ABCD", "EF") == "HABC|DEF")
    // A bar with a free place keeps every tab.
    #expect(arranged(.last, "ABC", "EF") == "ABCH|EF")
    // Saved with the tab in the bar, the order comes back once it leaves: the holiday ends, or it goes to More.
    #expect(arranged(nil, "ABCH", "DEF") == "ABCD|EF")
    #expect(arranged(nil, "HABC", "DEF") == "ABCD|EF")
    #expect(arranged(.more, "ABCH", "DEF") == "ABCD|HEF")
    #expect(arranged(nil, "ABCD", "EHF") == "ABCD|EF")
}

@Test func aDraggedHolidaysTabStaysWhereItIsWhileItFitsHolidayPage() {
    #expect(arranged(.last, "AHBC", "DEF") == "AHBC|DEF")
    #expect(arranged(.more, "ABCD", "EFH") == "ABCD|EFH")
    // Holiday Page picked later wins.
    #expect(arranged(.first, "AHBC", "DEF") == "HABC|DEF")
    #expect(arranged(.last, "ABCD", "EFH") == "ABCH|DEF")
    #expect(HolidayTab.order("H", at: .more, in: ["A", "B"]) == ["A", "B", "H"])
    #expect(HolidayTab.order("H", at: .last, in: ["A", "H", "B"]) == ["A", "H", "B"])
    #expect(HolidayTab.order("H", at: .first, in: ["A", "H", "B"]) == ["H", "A", "B"])
    #expect(HolidayTab.order("H", at: nil, in: ["A", "H", "B"]) == ["A", "B"])
}

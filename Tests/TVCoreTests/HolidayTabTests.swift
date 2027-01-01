import Foundation
import Testing
@testable import TVCore

/// Issue #11614: a website's tab dragged in the tab bar editor went back to the top of More, or to an end of the bar.
@Test func aDraggedWebTabKeepsItsSpot() {
    let bar = ["home", "discover", "live", "search"], more = ["music", "manga", "files"]
    for spot in [HolidayTab.Spot.more(0), .more(2), .more(3), .bar(0), .bar(2)] {
        let placed = HolidayTab.insert("year", at: spot, bar: bar, more: more, slots: 4)
        #expect(placed.bar.count == 4)
        #expect(HolidayTab.Spot(of: "year", bar: placed.bar, more: placed.more) == spot)
        #expect(HolidayTab.Spot(spot.saved) == spot)
    }
    // A full bar's last tab leads More meanwhile.
    #expect(HolidayTab.insert("year", at: .bar(1), bar: bar, more: more, slots: 4).more.first == "search")
    // Past the end, and from a sidebar's one list.
    #expect(HolidayTab.insert("year", at: .more(9), bar: bar, more: more, slots: 4).more.last == "year")
    #expect(HolidayTab.insert("year", at: .bar(5), bar: bar, more: more, slots: 4).more == ["music", "year", "manga", "files"])
    // A sidebar has no More, and must not lose a tab the phone keeps there.
    #expect(HolidayTab.insert("year", at: .more(1), in: bar).last == "year")
    #expect(HolidayTab.insert("year", at: .bar(1), in: bar)[1] == "year")
    // What earlier versions saved is no spot.
    #expect(["first", "last", "more", "off"].allSatisfy { HolidayTab.Spot($0) == nil })
}

@Test func crowdedSettingsNameTheirLargestKeys() {
    let settings: [String: Any] = ["big.v1": Data(count: 700 << 10), "seen https://example.com/a": "x"]
    let line = PackedLists.crowded(settings)
    #expect(line?.contains("big.v1=700") == true && line?.contains("example") == false)
    #expect(PackedLists.crowded(["small": 1]) == nil)
}

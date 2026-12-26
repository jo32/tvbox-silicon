import XCTest
import TVCore
@testable import PlaybackHistoryQA

#if os(iOS)
final class PhoneTabsTests: XCTestCase {
    func testStandardFillsSixSlotsInOrderAndCanBeSaved() {
        let tabs = PhoneTabs.standard.arranged(slots: PhoneTabs.barSlots)

        XCTAssertEqual(tabs.bar, [.home, .discover, .live, .search, .music, .manga])
        XCTAssertEqual(tabs.more.first, .novels)
        XCTAssertEqual(PhoneTabs(stored: tabs.stored).arranged(slots: PhoneTabs.barSlots), tabs)
    }

    func testLegacyFourTabOrderFillsNewSlotsWithoutReordering() {
        let tabs = PhoneTabs(stored: "live,home,discover,search|manga,music,novels")
            .arranged(slots: PhoneTabs.barSlots)

        XCTAssertEqual(tabs.bar, [.live, .home, .discover, .search, .manga, .music])
        XCTAssertEqual(tabs.more.first, .novels)
    }

    func testExplicitlyTrimmedBarStaysShort() {
        let stored = PhoneTabs(stored: "home,discover,more|live,search,music")

        XCTAssertTrue(stored.trimmed)
        XCTAssertEqual(stored.arranged(slots: PhoneTabs.barSlots).bar, [.home, .discover])
    }
}
#endif

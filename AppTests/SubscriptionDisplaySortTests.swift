import TVCore
import XCTest
@testable import PlaybackHistoryQA

@MainActor final class SubscriptionDisplaySortTests: XCTestCase {
    private func entry(_ address: String, name: String, enabled: Bool = true,
                       addedAt: Date? = nil) -> SubscriptionEntry {
        SubscriptionEntry(address: address, name: name, enabled: enabled, addedAt: addedAt)
    }

    func testImportTimeSortsNewestFirst() {
        let earlier = entry("https://example.com/earlier", name: "Earlier",
                            addedAt: Date(timeIntervalSince1970: 10))
        let later = entry("https://example.com/later", name: "Later",
                          addedAt: Date(timeIntervalSince1970: 20))

        let sorted = SubscriptionDisplaySort.importTime.sorted([earlier, later], hasError: { _ in false },
                                                               lastFetchedAt: { _ in nil })
        XCTAssertEqual(sorted.map(\.address), [later.address, earlier.address])
    }

    func testImportTimeFallsBackToFetchDateThenStableNameAndAddress() {
        let sameB = entry("https://example.com/b", name: "Same", addedAt: Date(timeIntervalSince1970: 40))
        let sameA = entry("https://example.com/a", name: "Same", addedAt: Date(timeIntervalSince1970: 40))
        let legacyOlder = entry("https://example.com/legacy-older", name: "Legacy",
                                addedAt: nil)
        let legacyNewer = entry("https://example.com/legacy-newer", name: "Legacy",
                                addedAt: nil)
        let noDateZ = entry("https://example.com/z", name: "Zulu")
        let noDateA = entry("https://example.com/a-no-date", name: "Alpha")
        let fetchedAt = [
            legacyOlder.address: Date(timeIntervalSince1970: 10),
            legacyNewer.address: Date(timeIntervalSince1970: 20),
        ]

        let sorted = SubscriptionDisplaySort.importTime.sorted(
            [legacyOlder, noDateZ, sameB, noDateA, legacyNewer, sameA],
            hasError: { _ in false }, lastFetchedAt: { fetchedAt[$0.address] })
        XCTAssertEqual(sorted.map(\.address),
                       [sameA.address, sameB.address, legacyNewer.address, legacyOlder.address,
                        noDateA.address, noDateZ.address])
    }

    func testImportTimeSortRunsAfterStatusFilter() {
        let onOlder = entry("https://example.com/on-older", name: "On older", enabled: true,
                            addedAt: Date(timeIntervalSince1970: 10))
        let offNewest = entry("https://example.com/off-newest", name: "Off newest", enabled: false,
                              addedAt: Date(timeIntervalSince1970: 30))
        let onNewest = entry("https://example.com/on-newest", name: "On newest", enabled: true,
                             addedAt: Date(timeIntervalSince1970: 20))
        let visible = [onOlder, offNewest, onNewest].filter {
            SubscriptionStatusFilter.on.keeps($0, hasError: false)
        }

        let sorted = SubscriptionDisplaySort.importTime.sorted(visible, hasError: { _ in false },
                                                               lastFetchedAt: { _ in nil })
        XCTAssertEqual(sorted.map(\.address), [onNewest.address, onOlder.address])
    }
}

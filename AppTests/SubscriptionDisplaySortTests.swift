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

        let sorted = SubscriptionDisplaySort.importTime.sorted([earlier, later], hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [later.address, earlier.address])
    }

    func testImportTimeKeepsUndatedEntriesLastInTheirStoredOrder() {
        let dated = entry("https://example.com/dated", name: "Dated", addedAt: Date(timeIntervalSince1970: 40))
        let undatedB = entry("https://example.com/b", name: "B"), undatedA = entry("https://example.com/a", name: "A")
        let sorted = SubscriptionDisplaySort.importTime.sorted([undatedB, undatedA, dated], hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [dated.address, undatedB.address, undatedA.address])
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

        let sorted = SubscriptionDisplaySort.importTime.sorted(visible, hasError: { _ in false })
        XCTAssertEqual(sorted.map(\.address), [onNewest.address, onOlder.address])
    }
}

@MainActor final class SourceFolderDeferredCopyTests: XCTestCase {
    /// A group counted right after launch, before a switched-off subscription's saved copy has been
    /// read in the background, counts that subscription's sources once the copy lands.
    func testGroupCountIncludesDisabledSubscriptionAfterItsCopyLands() throws {
        let suite = "folder-deferred." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Store(defaults: defaults)
        let origin = try XCTUnwrap(URL(string: "https://off.example/a.json"))
        let copy = try Subscription.parse(
            Data(#"{"sites":[{"key":"a","name":"a","type":1,"api":"https://api.example/a"}]}"#.utf8),
            origin: origin)
        store.subscriptions = [SubscriptionEntry(address: origin.absoluteString, enabled: false)]
        let folder = try XCTUnwrap(store.sourceFolders.create(named: "Mine", with: copy.sites, origin: origin))
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 0)
        store.landDeferredCopies([origin.absoluteString: copy])
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 1)
        // Landing the same copy again changes nothing.
        store.landDeferredCopies([origin.absoluteString: copy])
        XCTAssertEqual(store.sourceFolderKeys(folder).count, 1)
    }
}

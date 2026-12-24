import Foundation
import Testing
@testable import TVCore

/// Ledger-only tests: no iCloud store or account, and fixed dates throughout.
@Suite struct CloudSyncLedgerBoundaryTests {
    @Test func aNewerIdenticalValueStillProtectsAgainstAnOlderChange() {
        let early = Date(timeIntervalSince1970: 1000)
        let late = early.addingTimeInterval(20)
        var ledger = CloudSyncLedger<String>()
        ledger.records["item"] = CloudSyncRecord(value: "same", stamp: early)
        var remote = CloudSyncLedger<String>()
        remote.records["item"] = CloudSyncRecord(value: "same", stamp: late)

        // There was no displayed value change, but its newer stamp must be retained.
        #expect(!ledger.merge(remote))
        #expect(ledger.records["item"]?.stamp == late)
        var delayed = CloudSyncLedger<String>()
        delayed.records["item"] = CloudSyncRecord(value: nil, stamp: early.addingTimeInterval(10))
        #expect(!ledger.merge(delayed))
        #expect(ledger.values == ["item": "same"])
    }

    @Test func rejoiningForgetsMissingLiveRecordsButRetainsKnownRemovals() {
        let time = Date(timeIntervalSince1970: 1000)
        var ledger = CloudSyncLedger<String>()
        ledger.records["offlineMissing"] = CloudSyncRecord(value: "one", stamp: time)
        ledger.records["stays"] = CloudSyncRecord(value: "two", stamp: time)
        ledger.records["removed"] = CloudSyncRecord(value: nil, stamp: time)
        #expect(ledger.forgetMissing(["stays": "two"]))
        #expect(ledger.records["offlineMissing"] == nil)
        #expect(ledger.removed == ["removed"])
        #expect(!ledger.forgetMissing(["stays": "two"]))

        var remote = CloudSyncLedger<String>()
        remote.records["offlineMissing"] = CloudSyncRecord(value: "one", stamp: time.addingTimeInterval(-1))
        remote.records["removed"] = CloudSyncRecord(value: "old copy", stamp: time.addingTimeInterval(-1))
        #expect(ledger.merge(remote))
        #expect(ledger.values == ["offlineMissing": "one", "stays": "two"])
        #expect(ledger.removed == ["removed"])
    }

    @Test func pruningAndRestampingDoNotRewriteRecentTombstones() {
        let boundary = Date(timeIntervalSince1970: 1000)
        var ledger = CloudSyncLedger<Date>()
        ledger.records["live"] = CloudSyncRecord(value: boundary.addingTimeInterval(-100), stamp: boundary)
        ledger.records["edge"] = CloudSyncRecord(value: nil, stamp: boundary)
        ledger.records["older"] = CloudSyncRecord(value: nil, stamp: boundary.addingTimeInterval(-1))
        #expect(ledger.useModificationDates { $0 })
        #expect(ledger.records["live"]?.stamp == boundary.addingTimeInterval(-100))
        #expect(ledger.records["edge"]?.stamp == boundary)
        #expect(!ledger.useModificationDates { $0 })
        ledger.prune(before: boundary)
        #expect(Set(ledger.records.keys) == ["live", "edge"])
        #expect(ledger.removed == ["edge"])
    }
}

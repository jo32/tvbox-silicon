import Foundation
import Testing
@testable import TVCore

private func changeSubscription(_ text: String) throws -> Subscription {
    try Subscription.parse(Data(text.utf8), origin: WebAddress.resolve("https://example.com/tv.json"))
}

@Test func subscriptionChangesCompareSourcesByKeyAndIgnoreOrder() throws {
    let old = try changeSubscription(#"{"sites":[{"key":"same","name":"Old name","type":3,"api":"csp_Old","ext":{"token":"secret"}},{"key":"gone","name":"Removed source","type":3,"api":"csp_Gone"}]}"#)
    let new = try changeSubscription(#"{"sites":[{"key":"same","name":"New name","type":3,"api":"csp_New","ext":{"token":"changed-secret"}},{"key":"added","name":"Added source","type":3,"api":"csp_Added"}]}"#)

    let change = try #require(SubscriptionChangeRecord.compare(old, with: new))
    #expect(change.beforeCount == 2)
    #expect(change.afterCount == 2)
    #expect(change.added.map(\.key) == ["added"])
    #expect(change.removed.map(\.name) == ["Removed source"])
    #expect(change.modified.map(\.key) == ["same"])
    #expect(change.modified[0].fields == ["api", "ext", "name"])
    #expect(!change.publicConfigurationChanged)
}

@Test func subscriptionChangesIgnoreSourceOrderAndJSONObjectKeyOrder() throws {
    let first = try changeSubscription(#"{"sites":[{"key":"a","name":"A","type":3,"api":"csp_A","ext":{"one":1,"two":2}},{"key":"b","name":"B","type":3,"api":"csp_B"}]}"#)
    let reordered = try changeSubscription(#"{"sites":[{"key":"b","name":"B","type":3,"api":"csp_B"},{"key":"a","name":"A","type":3,"api":"csp_A","ext":{"two":2,"one":1}}]}"#)
    #expect(SubscriptionChangeRecord.compare(first, with: reordered) == nil)
}

@Test func subscriptionChangesReportPublicConfigurationSeparately() throws {
    let first = try changeSubscription(#"{"spider":"https://example.com/one.jar","sites":[{"key":"a","name":"A","type":3,"api":"csp_A"}]}"#)
    let second = try changeSubscription(#"{"spider":"https://example.com/two.jar","sites":[{"key":"a","name":"A","type":3,"api":"csp_A"}]}"#)
    let change = try #require(SubscriptionChangeRecord.compare(first, with: second))
    #expect(change.publicConfigurationChanged)
    #expect(!change.hasSourceChanges)
}

@Test func subscriptionChangeHistoryKeepsOnlyRecentTwentyRecords() {
    let now = Date()
    let records = (0..<25).map { offset in
        SubscriptionChangeRecord(date: now.addingTimeInterval(Double(-offset) * 60), beforeCount: 1, afterCount: 2,
                                 added: [.init(key: "\(offset)", name: "Source")], modified: [], removed: [],
                                 publicConfigurationChanged: false)
    } + [SubscriptionChangeRecord(date: now.addingTimeInterval(-31 * 24 * 60 * 60), beforeCount: 1, afterCount: 2,
                                  added: [.init(key: "old", name: "Old")], modified: [], removed: [],
                                  publicConfigurationChanged: false)]
    let retained = SubscriptionChangeRecord.retained(records, now: now)
    #expect(retained.count == 20)
    #expect(retained.first?.date == now)
    #expect(retained.allSatisfy { now.timeIntervalSince($0.date) < 30 * 24 * 60 * 60 })
}

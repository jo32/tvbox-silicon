import Foundation
import Testing
@testable import TVCore

/// Reading history narrowed by source and by when it was last read, for the comic history page
/// and the novel shelf's select page.
@Suite struct ReadingHistoryFilterTests {
    private struct Entry {
        let source: String
        let updated: Date
    }

    private var now: Date { Date(timeIntervalSince1970: 1_800_000_000) }
    private var entries: [Entry] {
        [
            Entry(source: "a", updated: now.addingTimeInterval(-60)),
            Entry(source: "b", updated: now.addingTimeInterval(-3 * 24 * 60 * 60)),
            Entry(source: "a", updated: now.addingTimeInterval(-20 * 24 * 60 * 60)),
            Entry(source: "c", updated: now.addingTimeInterval(-90 * 24 * 60 * 60)),
        ]
    }

    private func filtered(source: String?, time: ReadingHistoryTime) -> [String] {
        ReadingHistoryFilter.filter(entries, source: source, time: time, now: now, key: \.source, updated: \.updated)
            .map(\.source)
    }

    @Test func sourceKeysAreDistinctInFirstSeenOrder() {
        #expect(ReadingHistoryFilter.sourceKeys(entries, key: \.source) == ["a", "b", "c"])
    }

    @Test func filteringBySourceKeepsOnlyThatSource() {
        #expect(filtered(source: "a", time: .all) == ["a", "a"])
        #expect(filtered(source: nil, time: .all).count == 4)
    }

    @Test func filteringByTimeSpan() {
        #expect(filtered(source: nil, time: .today) == ["a"])
        #expect(filtered(source: nil, time: .week) == ["a", "b"])
        #expect(filtered(source: nil, time: .month) == ["a", "b", "a"])
        #expect(filtered(source: nil, time: .earlier) == ["c"])
    }

    @Test func sourceAndTimeCombine() {
        #expect(filtered(source: "a", time: .week) == ["a"])
        #expect(filtered(source: "b", time: .today).isEmpty)
    }
}

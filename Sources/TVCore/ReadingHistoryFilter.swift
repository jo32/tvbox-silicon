import Foundation

/// The time span a reading-history list is narrowed to, by when each entry was last read.
public enum ReadingHistoryTime: String, CaseIterable, Sendable {
    case all, today, week, month, earlier

    public func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .all:
            return true
        case .today:
            return date >= calendar.startOfDay(for: now)
        case .week:
            return date >= now.addingTimeInterval(-7 * 24 * 60 * 60)
        case .month:
            return date >= now.addingTimeInterval(-30 * 24 * 60 * 60)
        case .earlier:
            return date < now.addingTimeInterval(-30 * 24 * 60 * 60)
        }
    }
}

/// Narrowing a reading-history list by the source an entry came from and when it was last read.
/// Filtering only chooses what shows (and what Select All reaches); it never deletes anything.
public enum ReadingHistoryFilter {
    /// The distinct source keys present, in first-seen order, so a filter menu lists only
    /// sources the history actually holds.
    public static func sourceKeys<Item>(_ items: [Item], key: (Item) -> String) -> [String] {
        var seen: Set<String> = []
        return items.compactMap { item in
            let key = key(item)
            return seen.insert(key).inserted ? key : nil
        }
    }

    public static func filter<Item>(
        _ items: [Item],
        source: String?,
        time: ReadingHistoryTime,
        now: Date = Date(),
        calendar: Calendar = .current,
        key: (Item) -> String,
        updated: (Item) -> Date
    ) -> [Item] {
        items.filter { item in
            (source == nil || key(item) == source) && time.contains(updated(item), now: now, calendar: calendar)
        }
    }
}

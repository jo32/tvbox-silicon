import Foundation

/// Playback history grouped by the day each title was last watched, newest day first,
/// so a title from a few days ago can be found by its date (#11800).
public enum HistoryDayGroups {
    public struct Group<Item> {
        public let day: Date
        public let items: [Item]
    }

    public static func groups<Item>(_ items: [Item], calendar: Calendar = .current,
                                   updated: (Item) -> Date) -> [Group<Item>] {
        var order: [Date] = []
        var byDay: [Date: [Item]] = [:]
        for item in items {
            let day = calendar.startOfDay(for: updated(item))
            if byDay[day] == nil { order.append(day) }
            byDay[day, default: []].append(item)
        }
        return order.sorted(by: >).map { Group(day: $0, items: byDay[$0] ?? []) }
    }
}

import Foundation
import Testing
@testable import TVCore

/// Auto Update Subscriptions (#5736): which subscriptions are due, and the Update on Launch switch moving over.
@Suite struct SubscriptionAutoUpdateTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func everyDayGoesByCalendarDays() {
        let now = date(10, 9)
        // Fetched yesterday evening, less than 24 hours ago: the first open of a new day refreshes.
        #expect(SubscriptionAutoUpdate.daily.isDue(fetched: date(9, 21), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.daily.isDue(fetched: date(9, 9, 5), now: now, calendar: calendar))
        // Fetched earlier today: not again.
        #expect(!SubscriptionAutoUpdate.daily.isDue(fetched: date(10, 0, 30), now: now, calendar: calendar))
    }

    @Test func everyThreeAndSevenDays() {
        let now = date(10, 9)
        #expect(!SubscriptionAutoUpdate.everyThreeDays.isDue(fetched: date(8, 9), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.everyThreeDays.isDue(fetched: date(7, 23), now: now, calendar: calendar))
        #expect(!SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(4, 9), now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(3, 9), now: now, calendar: calendar))
        // A clock set back never makes a copy due early.
        #expect(!SubscriptionAutoUpdate.everySevenDays.isDue(fetched: date(12, 9), now: now, calendar: calendar))
    }

    @Test func offOnLaunchAndMissingCopies() {
        let now = date(10, 9)
        #expect(!SubscriptionAutoUpdate.off.isDue(fetched: nil, now: now, calendar: calendar))
        #expect(SubscriptionAutoUpdate.onLaunch.isDue(fetched: now, now: now, calendar: calendar))
        for mode in [SubscriptionAutoUpdate.daily, .everyThreeDays, .everySevenDays] {
            #expect(mode.isDue(fetched: nil, now: now, calendar: calendar))
        }
    }

    @Test func updateOnLaunchMovesOver() throws {
        let name = "SubscriptionAutoUpdateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SubscriptionAutoUpdate.current(defaults) == .off)
        defaults.set(true, forKey: SubscriptionAutoUpdate.legacyKey)
        #expect(SubscriptionAutoUpdate.current(defaults) == .onLaunch)
        SubscriptionAutoUpdate.migrate(defaults)
        #expect(defaults.object(forKey: SubscriptionAutoUpdate.legacyKey) == nil)
        #expect(defaults.integer(forKey: SubscriptionAutoUpdate.key) == SubscriptionAutoUpdate.onLaunch.rawValue)
        // A choice made since stays; the old switch never overrides it.
        defaults.set(SubscriptionAutoUpdate.daily.rawValue, forKey: SubscriptionAutoUpdate.key)
        defaults.set(false, forKey: SubscriptionAutoUpdate.legacyKey)
        SubscriptionAutoUpdate.migrate(defaults)
        #expect(SubscriptionAutoUpdate.current(defaults) == .daily)
    }

    @Test func appleTVStepsThroughEveryChoice() {
        #expect(SubscriptionAutoUpdate.allCases.map(\.rawValue) == [0, -1, 1, 3, 7])
        var mode = SubscriptionAutoUpdate.off
        var seen: [SubscriptionAutoUpdate] = []
        for _ in SubscriptionAutoUpdate.allCases { seen.append(mode); mode = mode.next }
        #expect(seen == SubscriptionAutoUpdate.allCases && mode == .off)
    }
}

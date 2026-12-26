import Foundation
import Testing
@testable import TVCore

@Test func hourlyClockShowsForAMomentAtEachHour() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    func at(_ hour: Int, _ minute: Int, _ second: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: hour, minute: minute, second: second))!
    }
    #expect(HourlyClock.remaining(at: at(13, 0, 0), calendar: calendar) == HourlyClock.shownFor)
    #expect(HourlyClock.remaining(at: at(13, 0, 4), calendar: calendar) == HourlyClock.shownFor - 4)
    #expect(HourlyClock.remaining(at: at(13, 0, 10), calendar: calendar) == nil)
    // Woken late: nothing for an hour that began a while ago.
    #expect(HourlyClock.remaining(at: at(13, 20, 0), calendar: calendar) == nil)
    #expect(HourlyClock.untilNextHour(from: at(12, 59, 30), calendar: calendar) == 30)
    #expect(HourlyClock.untilNextHour(from: at(13, 0, 0), calendar: calendar) == 3600)
    #expect(HourlyClock.untilNextHour(from: at(23, 59, 0), calendar: calendar) == 60)
    // A zone whose hours start on the half hour of UTC.
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    #expect(HourlyClock.remaining(at: at(9, 0, 1), calendar: calendar) == HourlyClock.shownFor - 1)
}

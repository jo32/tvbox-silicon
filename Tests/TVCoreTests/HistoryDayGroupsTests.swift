import Foundation
import Testing
@testable import TVCore

@Test func historyGroupsByWatchDayNewestFirst() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let day = { (d: Int, h: Int) in calendar.date(from: DateComponents(year: 2027, month: 1, day: d, hour: h))! }
    let items = [(name: "a", at: day(2, 9)), (name: "b", at: day(2, 23)), (name: "c", at: day(1, 12))]
    let groups = HistoryDayGroups.groups(items, calendar: calendar) { $0.at }
    #expect(groups.count == 2)
    #expect(groups[0].items.map(\.name) == ["a", "b"])
    #expect(groups[1].items.map(\.name) == ["c"])
    #expect(HistoryDayGroups.groups([(name: String, at: Date)](), calendar: calendar) { $0.at }.isEmpty)
}

import Foundation
import Testing
@testable import TVCore

@Test func supportersDecodeTheWorkersList() throws {
    // As the private yingxia-accounts repo answers /v1/supporters: newest payment first; someone without a Telegram picture has null.
    let json = #"{"supporters":[{"name":"小明","avatar":"https://yingxia-accounts.getmegaportal.com/v1/supporters/avatar/1b80e9b3c623685f8b169868","paid":"2026-11-29"},{"name":"Fan","avatar":null,"paid":"2026-11-28"}]}"#
    let list = try JSONDecoder().decode(Supporters.self, from: Data(json.utf8))
    #expect(list.supporters.map(\.name) == ["小明", "Fan"])
    #expect(list.supporters[1].avatar == nil)
    let day = try #require(list.supporters[0].paidDate)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    #expect(calendar.dateComponents([.year, .month, .day], from: day) == DateComponents(year: 2026, month: 11, day: 29))
    #expect(Supporter(name: "x", paid: "soon").paidDate == nil)
}

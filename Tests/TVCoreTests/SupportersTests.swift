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

@Test func supporterPaidDateRejectsInvalidCivilDates() {
    for paid in ["2024-02-30", "2024-13-05", "2023-02-29", "1900-02-29", "2024-04-31",
                 "2024-00-05", "2024-01-00", "2024-01-32", "0000-01-01", "2024-2-09",
                 "2024--02-29", "2024-02-29-", "2024-02-29-extra", " 2024-02-29", "2024-02-29 ",
                 "２０２４-02-29", ""] {
        #expect(Supporter(name: "Sample", paid: paid).paidDate == nil, Comment(rawValue: paid))
    }
}

@Test func supporterPaidDateKeepsValidDateAtNoonUTCPlusEight() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let day = try #require(Supporter(name: "Sample", paid: "2024-02-29").paidDate)
    #expect(calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: day) ==
            DateComponents(year: 2024, month: 2, day: 29, hour: 12, minute: 0, second: 0))
    // Midnight or the device's local noon would be a different instant.
    #expect(day == Date(timeIntervalSince1970: 1_709_179_200))
    #expect(Supporter(name: "Sample", paid: "2000-02-29").paidDate != nil)
    #expect(Supporter(name: "Sample", paid: "2024-12-31").paidDate != nil)
}

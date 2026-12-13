import XCTest
@testable import TVCore

final class NeteaseAccountTests: XCTestCase {
    func testFilteredCookieKeepsOnlySessionCookies() {
        XCTAssertEqual(NeteaseQRLogin.filteredCookie("MUSIC_U=abc; __csrf=def; OTHER=ghi"), "MUSIC_U=abc; __csrf=def")
        XCTAssertNil(NeteaseQRLogin.filteredCookie("__csrf=def"))
        XCTAssertNil(NeteaseQRLogin.filteredCookie(nil))
    }

    func testPollStatusMapping() {
        XCTAssertEqual(NeteaseQRLogin.status(code: 800, cookie: nil), .expired)
        XCTAssertEqual(NeteaseQRLogin.status(code: 801, cookie: nil), .waiting)
        XCTAssertEqual(NeteaseQRLogin.status(code: 802, cookie: nil), .scanned)
        XCTAssertEqual(NeteaseQRLogin.status(code: 803, cookie: "MUSIC_U=abc"), .authorized(cookie: "MUSIC_U=abc"))
    }

    func testDailyCollectionIDRoundTrip() {
        let id = NeteaseDaily.collectionID(userId: 42, day: "2026-12-13")
        XCTAssertEqual(id, "daily:42:2026-12-13")
        XCTAssertEqual(NeteaseDaily.parseCollectionID(id)?.userId, 42)
        XCTAssertEqual(NeteaseDaily.parseCollectionID(id)?.day, "2026-12-13")
        XCTAssertNil(NeteaseDaily.parseCollectionID("daily:42"))
        XCTAssertNil(NeteaseDaily.parseCollectionID("playlist:42:2026-12-13"))
    }

    func testStripDailyKeepsOtherShelves() {
        let daily = MusicBrowseSection(id: NeteaseDaily.shelfID, title: "Daily", collections: [])
        let charts = MusicBrowseSection(id: "charts", title: "Charts", collections: [])
        let stripped = NeteaseDaily.stripDaily([0: [daily, charts], 1: [charts]])
        XCTAssertEqual(stripped[0]?.map(\.id), ["charts"])
        XCTAssertEqual(stripped[1]?.map(\.id), ["charts"])
    }

    func testDayStringFormat() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!
        XCTAssertEqual(NeteaseDaily.dayString(date).count, 10)
    }
}

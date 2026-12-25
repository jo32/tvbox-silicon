import Foundation
import Testing
@testable import TVCore

@Test func calendarWeekReadsAsCurrentOnlyWhileItCoversToday() throws {
    let json = """
    {"kind":"anime","source":"bangumi","fallback":false,"stale":false,"timeZone":"Asia/Shanghai",
     "days":[{"date":"2026-11-23","weekday":1,"items":[{"title":"A","originalTitle":"A","links":[]}]},
             {"date":"2026-11-29","weekday":7,"items":[]}],
     "attribution":[]}
    """
    let week = try JSONDecoder().decode(TMDBCalendar.Week.self, from: Data(json.utf8))
    func at(_ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: 12))!
    }
    // The days run Monday 23 to Sunday 29; the 30th already belongs to the next week.
    #expect(week.current(at(23)))
    #expect(week.current(at(29)))
    #expect(!week.current(at(30)))
    #expect(week.today(at(29))?.weekday == 7)
    #expect(week.today(at(30)) == nil)
}

@Test func discoverSeriesRegionDefaultsAndSeparateCacheKeys() throws {
    let a = "DiscoverSeriesRegionTests." + UUID().uuidString
    let b = "DiscoverSeriesRegionTests." + UUID().uuidString
    let first = try #require(UserDefaults(suiteName: a))
    let second = try #require(UserDefaults(suiteName: b))
    defer { first.removePersistentDomain(forName: a); second.removePersistentDomain(forName: b) }
    typealias Region = TMDBCalendar.Region
    #expect(Region.saved(in: first) == .all)
    first.set(Region.us.rawValue, forKey: Region.preferenceKey)
    #expect(Region.saved(in: first) == .us)
    #expect(Region.saved(in: second) == .all)
    second.set(Region.hktw.rawValue, forKey: Region.preferenceKey)
    #expect(Region.saved(in: second) == .hktw)
    #expect(Region.saved(in: first) == .us)
    first.set("unknown", forKey: Region.preferenceKey)
    #expect(Region.saved(in: first) == .all)
    #expect(first.string(forKey: Region.preferenceKey) == "unknown")
    #expect(Region.all.discoverCacheList == "calendar.tv.all")
    #expect(Set(Region.allCases.map(\.discoverCacheList)).count == Region.allCases.count)
    #expect(AnswerCache.discoverKey(Region.us.discoverCacheList, language: "en")
            != AnswerCache.discoverKey(Region.us.discoverCacheList, language: "zh-Hant"))
    #expect(AnswerCache.discoverKey(Region.us.discoverCacheList, language: "en")
            != AnswerCache.discoverKey(Region.hktw.discoverCacheList, language: "en"))
}

@Test func calendarDayFiltersByItsOwnPlatforms() throws {
    let json = """
    {"date":"2026-12-26","weekday":6,"items":[
      {"title":"A","originalTitle":"A","network":"Youku","links":[]},
      {"title":"B","originalTitle":"B","network":"Tencent Video","links":[]},
      {"title":"C","originalTitle":"C","network":" ","links":[{"site":"bilibili","name":"Bilibili","url":"https://www.bilibili.com"}]},
      {"title":"D","originalTitle":"D","network":"Tencent Video","links":[]},
      {"title":"E","originalTitle":"E","links":[]}]}
    """
    let day = try JSONDecoder().decode(TMDBCalendar.Day.self, from: Data(json.utf8))
    // The most titles first, then by name; a title that names no platform adds none.
    #expect(day.platforms == ["Tencent Video", "Bilibili", "Youku"])
    #expect(day.items(on: "Tencent Video").map(\.title) == ["B", "D"])
    #expect(day.items(on: "Bilibili").map(\.title) == ["C"])
    #expect(day.items(on: nil).count == 5)
    // A platform picked on another day doesn't empty this one.
    #expect(day.items(on: "Netflix").count == 5)
}

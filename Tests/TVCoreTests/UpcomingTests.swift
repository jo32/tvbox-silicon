import Foundation
import Testing
@testable import TVCore

/// Coming Soon and the favorited films' reminders (#9110).
@Suite struct UpcomingTests {
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    private func item(_ id: Int, _ date: String?, _ type: TMDBMatch.MediaType = .movie) -> TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: type, name: "T\(id)", originalName: "", year: nil, overview: "", poster: nil, backdrop: nil,
                         rating: nil, genreIDs: [], date: date)
    }
    private func time(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test func onlyTodayAndLaterIsComing() {
        #expect(TMDBUpcoming.isComing(item(1, "2026-12-26"), today: "2026-12-26"))
        #expect(TMDBUpcoming.isComing(item(1, "2027-01-01"), today: "2026-12-26"))
        #expect(!TMDBUpcoming.isComing(item(1, "2026-12-25"), today: "2026-12-26"))
        #expect(!TMDBUpcoming.isComing(item(1, nil), today: "2026-12-26"))
        #expect(!TMDBUpcoming.isComing(item(1, ""), today: "2026-12-26"))
        #expect(!TMDBUpcoming.isComing(item(1, "2027-02-30"), today: "2026-12-26"))
        #expect(!TMDBUpcoming.isComing(item(1, "2027"), today: "2026-12-26"))
    }

    @Test func theListNarrowsToOneKind() {
        func work(_ id: Int, _ type: TMDBMatch.MediaType, _ genres: [Int]) -> TMDBCatalog.Item {
            TMDBCatalog.Item(id: id, mediaType: type, name: "T\(id)", originalName: "", year: nil, overview: "", poster: nil, backdrop: nil,
                             rating: nil, genreIDs: genres, date: "2027-01-13")
        }
        let list = [work(1, .tv, [16]), work(2, .movie, [16]), work(3, .tv, [10764]), work(4, .tv, [18]), work(5, .movie, [])]
        #expect(list.map { TMDBUpcoming.kind(of: $0) } == [.anime, .movie, .variety, .series, .movie])
        #expect(TMDBUpcoming.kinds(list) == [.movie, .series, .variety, .anime])
        #expect(TMDBUpcoming.kinds([work(1, .movie, [])]).isEmpty)
        #expect(TMDBUpcoming.items(list, of: .movie).map(\.id) == [2, 5])
        #expect(TMDBUpcoming.items(list, of: nil).count == 5)
    }

    @Test func batchReserveTakesOnlyTheUnreservedOnce() {
        // Film 1 and series 2 are already reserved; series 1 is a different work from film 1, and a work listed
        // twice is taken once.
        let list = [item(1, "2027-01-13"), item(2, "2027-01-14", .tv), item(3, "2027-01-15"),
                    item(2, "2027-01-14", .tv), item(1, "2027-01-16", .tv), item(3, "2027-01-15")]
        #expect(TMDBUpcoming.unreserved(list, followedShows: [2], followedTitles: [1]).map(\.id) == [3, 1])
        // Once those are reserved too, the same batch takes nothing: it never toggles one back off.
        #expect(TMDBUpcoming.unreserved(list, followedShows: [1, 2], followedTitles: [1, 3]).isEmpty)
        #expect(TMDBUpcoming.unreserved([], followedShows: [], followedTitles: []).isEmpty)
    }

    @Test func datesFollowTheFavorites() {
        let list = [item(1, "2027-01-13"), item(2, "2027-02-01"), item(3, "2027-03-01", .tv)]
        // A moved day replaces the old one, an unfavorited film goes, one not in the list keeps its day.
        #expect(FilmReleases.updated([1: "2027-01-15", 4: "2027-05-01", 9: "2027-01-01"], from: list, favorites: [1, 3, 4])
                == [1: "2027-01-13", 4: "2027-05-01"])
        // A title page's day doesn't replace the country's own.
        #expect(FilmReleases.updated([1: "2027-01-13"], from: [item(1, "2027-01-01")], favorites: [1], replacing: false) == [1: "2027-01-13"])
    }

    @Test func oneReminderAtTenOnTheDayWhereTheViewerIs() {
        let titles = [2, 1, 3].map { FollowedTitle(id: $0, name: "F\($0)") }
        let dates = [1: "2027-01-13", 2: "2026-12-26"]
        let morning = FilmReleases.reminders(titles, dates: dates, now: time("2026-12-26T01:00:00Z"), timeZone: zone)
        #expect(morning.map(\.id) == [2, 1])
        #expect(morning.map(\.date) == [time("2026-12-26T02:00:00Z"), time("2027-01-13T02:00:00Z")])
        // Once it came, or favorited later that day, it isn't planned again.
        #expect(FilmReleases.reminders(titles, dates: dates, now: time("2026-12-26T02:00:01Z"), timeZone: zone).map(\.id) == [1])
        #expect(FilmReleases.reminders(titles, dates: dates, now: time("2026-12-26T01:00:00Z"), timeZone: zone, limit: 1).map(\.id) == [2])
    }
}

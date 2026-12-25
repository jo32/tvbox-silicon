import Foundation
import Testing
@testable import TVCore

/// What a followed work keeps, and what changes when a film can be followed too (#9110).
@Suite(.serialized) struct FollowedShowsTests {
    private func defaults() throws -> UserDefaults {
        let suite = "FollowedShowsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func series(_ id: Int, _ name: String = "Series") -> TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: .tv, name: name, originalName: name, year: 2026, overview: "",
                         poster: nil, backdrop: nil, rating: nil, genreIDs: [])
    }

    private func film(_ id: Int, _ name: String = "Film", date: String? = nil) -> TMDBCatalog.Item {
        TMDBCatalog.Item(id: id, mediaType: .movie, name: name, originalName: name, year: 2026, overview: "",
                         poster: nil, backdrop: nil, rating: nil, genreIDs: [], date: date)
    }

    @Test func aListWrittenBeforeFilmsWereFollowedStillReadsAsSeries() throws {
        // The shape older builds wrote, with no `mediaType` at all.
        let saved = """
        [{"id":1399,"name":"Series","originalName":"Series","year":2011,"overview":"","poster":null,"backdrop":null}]
        """
        let defaults = try defaults()
        defaults.set(Data(saved.utf8), forKey: FollowedShows.storageKey)
        let shows = FollowedShows(defaults: defaults)
        #expect(shows.shows.count == 1)
        #expect(shows.shows[0].mediaType == .tv)
        #expect(shows.shows[0].key == "tv:1399")
        #expect(shows.contains(1399))
    }

    @Test func aFilmAndASeriesCanShareAnIdAndBeFollowedApart() throws {
        let shows = FollowedShows(defaults: try defaults())
        shows.follow(film(7, "Film", date: "2026-12-31"))
        shows.follow(series(7, "Series"))
        #expect(shows.shows.count == 2)
        #expect(shows.contains(7, as: .movie))
        #expect(shows.contains(7, as: .tv))
        #expect(shows.series.map(\.id) == [7])
        // Unfollowing one leaves the other.
        shows.unfollow(7, as: .movie)
        #expect(shows.shows.count == 1)
        #expect(shows.contains(7, as: .tv))
        #expect(shows.contains(7, as: .movie) == false)
    }

    @Test func followingAFilmKeepsItsOpeningDayAndFollowingItAgainDoesNotDuplicateIt() throws {
        let shows = FollowedShows(defaults: try defaults())
        shows.follow(film(8, "Film", date: "2027-01-08"))
        #expect(shows.show("movie:8")?.date == "2027-01-08")
        shows.follow(film(8, "Film", date: "2027-01-08"))
        #expect(shows.shows.count == 1)
        // A moved date is refreshed in place, keeping the list's order.
        shows.follow(film(8, "Film", date: "2027-01-15"))
        #expect(shows.shows.count == 1)
        #expect(shows.shows[0].date == "2027-01-15")
    }

    @Test func aSeriesKeepsNoOpeningDay() throws {
        let shows = FollowedShows(defaults: try defaults())
        // A series item that somehow carries a date must not become a film's reminder.
        let dated = TMDBCatalog.Item(id: 9, mediaType: .tv, name: "Series", originalName: "Series", year: 2026, overview: "",
                                     poster: nil, backdrop: nil, rating: nil, genreIDs: [], date: "2026-12-30")
        shows.follow(dated)
        #expect(shows.shows[0].date == nil)
    }

    @Test func aBackupFromBeforeFilmsRestoresAsSeries() throws {
        let shows = FollowedShows(defaults: try defaults())
        shows.restore([FollowedShow(id: 11, name: "Old", originalName: "Old", year: 2020, overview: "")])
        #expect(shows.shows[0].mediaType == .tv)
        #expect(shows.shows[0].key == "tv:11")
    }

    @Test func aPageOpenedFromAFilmsReminderStillKnowsItsOpeningDay() throws {
        let shows = FollowedShows(defaults: try defaults())
        shows.follow(film(12, "Film", date: "2027-02-05"))
        // The alert carries the key and the page is built from the followed work: without its date the bell would be gone.
        let show = try #require(shows.show("movie:12"))
        #expect(show.catalogItem.date == "2027-02-05")
        #expect(show.catalogItem.mediaType == .movie)
        // A series keeps none, so its page never draws a film's reminder.
        shows.follow(series(13))
        #expect(shows.show("tv:13")?.catalogItem.date == nil)
    }
}

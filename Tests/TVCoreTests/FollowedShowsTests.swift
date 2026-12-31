import Foundation
import Testing
@testable import TVCore

private func show(_ id: Int, _ name: String = "Show") -> TMDBCatalog.Item {
    TMDBCatalog.Item(id: id, mediaType: .tv, name: name, originalName: name, year: 2026, overview: "", poster: nil, backdrop: nil, rating: nil, genreIDs: [])
}

/// Details as the Worker sends them for `/details?season=`: only what the schedule reads is filled in.
private func details(_ id: Int, seasons: [(Int, Int)], season: Int?, dates: [String?], status: String = "Returning Series") throws -> TMDBMatch.Details {
    let episodes = dates.enumerated().map { index, date -> [String: Any] in
        ["number": index + 1, "name": "E\(index + 1)", "overview": "", "airDate": date as Any]
    }
    var json: [String: Any] = [
        "mediaType": "tv", "id": id, "name": "Show \(id)", "originalName": "", "tagline": "", "overview": "", "genres": [String](),
        "voteCount": 0, "countries": [String](), "status": status, "cast": [Any](), "crew": [Any](), "networks": ["Youku"],
        "seasons": seasons.map { ["number": $0.0, "name": "Season \($0.0)", "episodeCount": $0.1] }, "link": "https://www.themoviedb.org/tv/\(id)",
    ]
    if let season { json["season"] = ["number": season, "name": "Season \(season)", "overview": "", "episodes": episodes] }
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(TMDBMatch.Details.self, from: data)
}

@Test func airScheduleGroupsEpisodesByDay() throws {
    // A Chinese drama: two a day after a four-episode premiere, the last ones not dated yet.
    let value = try #require(AirSchedule(details: try details(1, seasons: [(0, 2), (1, 30)], season: 1,
        dates: ["2026-11-14", "2026-11-14", "2026-11-14", "2026-11-14", "2026-11-15", "2026-11-15", "2026-11-16", "2026-11-16", "2026-11-17", nil, ""])))
    #expect(value.total == 30 && value.networks == ["Youku"])
    #expect(value.days.map(\.date) == ["2026-11-14", "2026-11-15", "2026-11-16", "2026-11-17"])
    #expect(value.days.map(\.range) == ["1-4", "5-6", "7-8", "9"])
    #expect(value.aired(today: "2026-11-16") == 8)
    #expect(value.next(today: "2026-11-16")?.range == "7-8")
    #expect(value.next(today: "2026-11-18") == nil)
    #expect(value.isAiring(today: "2026-11-20") && !value.isAiring(today: "2026-12-20"))
    #expect(AirSchedule.range([9, 7, 12, 8, 13]) == "7-9, 12-13" && AirSchedule.range([3]) == "3" && AirSchedule.range([]) == "")
    #expect(AirSchedule.latestSeason(try details(1, seasons: [(0, 2), (1, 10), (2, 8)], season: nil, dates: []).seasons) == 2)
}

/// Air dates are checked without a formatter (#3504): real "yyyy-MM-dd" days only, as the formatter read them.
@Test func airScheduleReadsOnlyRealDays() {
    for day in ["2026-11-16", "2024-02-29", "2000-02-29", "2026-12-31", "2026-01-01"] { #expect(AirSchedule.isDate(day), "\(day)") }
    for day in ["", "2026-11-1", "2026/11/16", "2026-13-01", "2026-00-10", "2026-11-00", "2026-11-31", "2026-02-29",
                "1900-02-29", "0000-01-01", "２026-11-16", "2026-11-16 ", "20261116xx"] { #expect(!AirSchedule.isDate(day), "\(day)") }
}

@MainActor @Test func followedShowsAreKeptOnceAndSynced() throws {
    let defaults = try #require(UserDefaults(suiteName: "followed-" + UUID().uuidString))
    let list = FollowedShows(defaults: defaults)
    var changes = 0
    list.onChange = { changes += 1 }
    list.follow(show(1, "A"))
    list.follow(show(2, "B"))
    list.follow(show(1, "A"))
    list.follow(TMDBCatalog.Item(id: 9, mediaType: .movie, name: "Film", originalName: "", year: nil, overview: "", poster: nil, backdrop: nil, rating: nil, genreIDs: []))
    #expect(list.shows.map(\.id) == [2, 1] && changes == 2)
    // Following again with a new name keeps its place.
    list.follow(show(1, "A2"))
    #expect(list.shows.map(\.name) == ["B", "A2"] && changes == 3)
    #expect(FollowedShows(defaults: defaults).shows.map(\.id) == [2, 1])
    list.toggle(show(2))
    #expect(list.shows.map(\.id) == [1] && !list.contains(2))
    #expect(Array(list.syncValues.keys) == ["tv:1"])
    let now = Date()
    list.adopt([CloudSyncItem(id: "tv:1", value: FollowedShow(item: show(1, "A2")), stamp: now),
                CloudSyncItem(id: "tv:5", value: FollowedShow(item: show(5, "E")), stamp: now.addingTimeInterval(5))])
    #expect(list.shows.map(\.id) == [5, 1] && changes == 4)
}

@MainActor @Test func unfollowingKeepsTheFavoriteSeriesAndMovieWithTheSameID() throws {
    let defaults = try #require(UserDefaults(suiteName: "followed-" + UUID().uuidString))
    let following = FollowedShows(defaults: defaults), favorites = FollowedTitles(defaults: defaults)
    let film = item(42, nil), series = show(42)
    following.follow(series)
    favorites.toggle(film)
    favorites.toggle(series)
    following.unfollow(series.id)
    let reopened = FollowedTitles(defaults: defaults)
    #expect(reopened.contains(film) && reopened.contains(series))
    #expect(FollowedShows(defaults: defaults).shows.isEmpty)
    #expect(Array(reopened.syncValues.keys) == ["movie:42"] && Array(reopened.series.syncValues.keys) == ["tv:42"])
    // An older device emptied its movie list.
    reopened.adopt([])
    #expect(!reopened.contains(film) && reopened.contains(series))
    reopened.favorite(film)
    reopened.toggle(series)
    #expect(reopened.contains(film) && !reopened.contains(series))
}

private func item(_ id: Int, _ date: String?, _ type: TMDBMatch.MediaType = .movie) -> TMDBCatalog.Item { TMDBCatalog.Item(id: id, mediaType: type, name: "T\(id)", originalName: "", year: nil, overview: "", poster: nil, backdrop: nil, rating: nil, genreIDs: [], date: date) }
    @Test func batchReserveTakesOnlyTheUnreservedOnce() {
        // Film 1 and series 2 are already reserved; series 1 is a different work from film 1, and a work listed
        let list = [item(1, "2027-01-13"), item(2, "2027-01-14", .tv), item(3, "2027-01-15"),
                    item(2, "2027-01-14", .tv), item(1, "2027-01-16", .tv), item(3, "2027-01-15")]
        #expect(TMDBUpcoming.unreserved(list, followedShows: [2], followedTitles: [1]).map(\.id) == [3, 1])
        // Once those are reserved too, the same batch takes nothing: it never toggles one back off.
        #expect(TMDBUpcoming.unreserved(list, followedShows: [1, 2], followedTitles: [1, 3]).isEmpty)
        #expect(TMDBUpcoming.unreserved([], followedShows: [], followedTitles: []).isEmpty)
    }

/// Followed shows that can't be decoded are set aside, not read as none and then saved (or synced) over: an
/// empty save writes nothing until the viewer follows a series again. Unfollowing the last show on a
/// readable list still saves the empty list.
@MainActor @Test func damagedFollowedShowsAreSetAsideAndNotOverwrittenByAnEmptyList() throws {
    let defaults = try #require(UserDefaults(suiteName: "followed-" + UUID().uuidString))
    let aside = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: aside); _ = DamagedFile.takeDamaged("followedShows") }
    let damaged = Data("[{\"id\":1,\"name\":\"A\"}".utf8)
    defaults.set(damaged, forKey: "followedShows")
    let list = FollowedShows(defaults: defaults, damagedFolder: aside)
    var changes = 0
    list.onChange = { changes += 1 }
    #expect(list.shows.isEmpty)
    list.restore([])
    list.adopt([])
    #expect(changes == 0 && defaults.data(forKey: "followedShows") == damaged)
    list.follow(show(1, "A"))
    #expect(changes == 1 && FollowedShows(defaults: defaults, damagedFolder: aside).shows.map(\.id) == [1])
    list.unfollow(1)
    #expect(changes == 2)
    #expect(try JSONDecoder().decode([FollowedShow].self, from: #require(defaults.data(forKey: "followedShows"))).isEmpty)
}

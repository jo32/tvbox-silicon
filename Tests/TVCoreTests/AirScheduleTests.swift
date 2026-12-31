import Foundation
import Testing
@testable import TVCore

/// A schedule built straight from air dates, one per episode.
private func airSchedule(_ id: Int, dates: [String?]) -> AirSchedule {
    AirSchedule(showID: id, season: 1, seasonName: "Season 1", total: dates.count,
                episodes: dates.enumerated().map { AirSchedule.Episode(number: $0.offset + 1, airDate: $0.element) },
                networks: [], status: "Returning Series", fetched: Date())
}

@Test func laterAndQuietSplitsShowsPastTheAgendaWindowFromShowsWithNothingComing() {
    let shows = [FollowedShow(id: 1, name: "Far"), FollowedShow(id: 2, name: "Done"),
                 FollowedShow(id: 3, name: "Listed"), FollowedShow(id: 4, name: "Unknown")]
    let schedules = [
        1: airSchedule(1, dates: ["2026-11-10", "2027-02-01"]),
        2: airSchedule(2, dates: ["2026-11-10"]),
        3: airSchedule(3, dates: ["2026-11-20"]),
    ]
    let split = AirSchedule.laterAndQuiet(shows, schedules: schedules, today: "2026-11-16", listed: [3])
    // The far show keeps its dated next episode instead of joining "No upcoming episodes".
    #expect(split.later.map(\.show.id) == [1])
    #expect(split.later.first?.day?.date == "2027-02-01")
    #expect(split.quiet.map(\.show.id) == [2, 4])
}

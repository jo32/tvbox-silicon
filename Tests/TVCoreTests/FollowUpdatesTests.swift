import Foundation
import Testing
@testable import TVCore

/// A schedule built straight from air dates, one per episode: what `FollowUpdates.evaluate` reads, nothing more.
private func schedule(_ id: Int, season: Int, dates: [String?]) -> AirSchedule {
    AirSchedule(showID: id, season: season, seasonName: "Season \(season)", total: dates.count,
                episodes: dates.enumerated().map { AirSchedule.Episode(number: $0.offset + 1, airDate: $0.element) },
                networks: [], status: "Returning Series", fetched: Date())
}

@Test func followUpdatesFirstCheckOnlyWritesTheBaseline() {
    let shows = [FollowedShow(id: 1, name: "A"), FollowedShow(id: 2, name: "B")]
    let schedules = [
        1: schedule(1, season: 1, dates: ["2026-11-14", "2026-11-15", nil, nil]),
        2: schedule(2, season: 1, dates: ["2026-11-14", "2026-11-16"]),
    ]
    // Everything already out is written down, none of it announced: a first check must not fire at all.
    let result = FollowUpdates.evaluate(shows: shows, schedules: schedules, baseline: [:], today: "2026-11-16")
    #expect(result.updates.isEmpty)
    #expect(result.baseline[1] == FollowUpdateEntry(season: 1, airedCount: 2, checkedDay: "2026-11-16"))
    #expect(result.baseline[2] == FollowUpdateEntry(season: 1, airedCount: 2, checkedDay: "2026-11-16"))
}

@Test func followUpdatesReportsNewEpisodesOfTheSameSeason() {
    let shows = [FollowedShow(id: 1, name: "A")]
    let value = schedule(1, season: 1, dates: ["2026-11-14", "2026-11-14", "2026-11-15", "2026-11-15", "2026-11-16"])
    let first = FollowUpdates.evaluate(shows: shows, schedules: [1: value], baseline: [:], today: "2026-11-14")
    #expect(first.baseline[1]?.airedCount == 2)
    let second = FollowUpdates.evaluate(shows: shows, schedules: [1: value], baseline: first.baseline, today: "2026-11-16")
    #expect(second.updates.count == 1)
    #expect(second.updates.first?.isNewSeason == false)
    #expect(second.updates.first?.episodes == [3, 4, 5])
    #expect(second.updates.first?.range == "3-5")
    #expect(second.updates.first?.airedCount == 5)
    // The same state checked again says nothing.
    let third = FollowUpdates.evaluate(shows: shows, schedules: [1: value], baseline: second.baseline, today: "2026-11-16")
    #expect(third.updates.isEmpty)
}

@Test func followUpdatesReportsANewSeason() {
    let shows = [FollowedShow(id: 1, name: "A")]
    let firstSeason = schedule(1, season: 1, dates: ["2026-10-01", "2026-10-02"])
    let baseline = FollowUpdates.evaluate(shows: shows, schedules: [1: firstSeason], baseline: [:], today: "2026-10-02").baseline
    let secondSeason = schedule(1, season: 2, dates: ["2026-11-15", "2026-11-16", nil])
    let result = FollowUpdates.evaluate(shows: shows, schedules: [1: secondSeason], baseline: baseline, today: "2026-11-16")
    #expect(result.updates.count == 1)
    #expect(result.updates.first?.isNewSeason == true)
    #expect(result.updates.first?.season == 2)
    #expect(result.updates.first?.episodes == [1, 2])
    #expect(result.baseline[1] == FollowUpdateEntry(season: 2, airedCount: 2, checkedDay: "2026-11-16"))
    // A new season with nothing out yet is written down, not announced.
    let unopened = schedule(1, season: 3, dates: ["2026-12-01", nil])
    let quiet = FollowUpdates.evaluate(shows: shows, schedules: [1: unopened], baseline: result.baseline, today: "2026-11-16")
    #expect(quiet.updates.isEmpty)
    #expect(quiet.baseline[1]?.season == 3 && quiet.baseline[1]?.airedCount == 0)
}

@Test func followUpdatesStayQuietWhenNothingGrew() {
    let shows = [FollowedShow(id: 1, name: "A")]
    let value = schedule(1, season: 1, dates: ["2026-11-14", "2026-11-15", "2026-11-16"])
    let baseline = FollowUpdates.evaluate(shows: shows, schedules: [1: value], baseline: [:], today: "2026-11-16").baseline
    #expect(FollowUpdates.evaluate(shows: shows, schedules: [1: value], baseline: baseline, today: "2026-11-16").updates.isEmpty)
    // TMDB moving an episode later: fewer aired than the baseline counted is not news, and the baseline follows.
    let corrected = schedule(1, season: 1, dates: ["2026-11-14", "2026-11-15", "2026-11-20"])
    let result = FollowUpdates.evaluate(shows: shows, schedules: [1: corrected], baseline: baseline, today: "2026-11-16")
    #expect(result.updates.isEmpty)
    #expect(result.baseline[1]?.airedCount == 2)
}

@Test func followUpdatesBaselineFollowsTheList() {
    let shows = [FollowedShow(id: 1, name: "A"), FollowedShow(id: 2, name: "B")]
    let schedules = [1: schedule(1, season: 1, dates: ["2026-11-14"])]
    let baseline: [Int: FollowUpdateEntry] = [
        1: FollowUpdateEntry(season: 1, airedCount: 1, checkedDay: "2026-11-14"),
        2: FollowUpdateEntry(season: 3, airedCount: 9, checkedDay: "2026-11-14"),
        3: FollowUpdateEntry(season: 1, airedCount: 4, checkedDay: "2026-11-14"),
    ]
    let result = FollowUpdates.evaluate(shows: shows, schedules: schedules, baseline: baseline, today: "2026-11-16")
    #expect(result.updates.isEmpty)
    // 3 is no longer followed and goes; 2 has no schedule this time and keeps what it had; 1 is refreshed.
    #expect(Set(result.baseline.keys) == [1, 2])
    #expect(result.baseline[2] == baseline[2])
    #expect(result.baseline[1]?.checkedDay == "2026-11-16")
}

@Test func followUpdateBaselineRoundTripsThroughDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "follow-updates-" + UUID().uuidString))
    let baseline: [Int: FollowUpdateEntry] = [7: FollowUpdateEntry(season: 2, airedCount: 5, checkedDay: "2026-11-16")]
    FollowUpdates.saveBaseline(baseline, to: defaults)
    #expect(FollowUpdates.loadBaseline(from: defaults) == baseline)
    let empty = try #require(UserDefaults(suiteName: "follow-updates-" + UUID().uuidString))
    #expect(FollowUpdates.loadBaseline(from: empty) == [:])
}

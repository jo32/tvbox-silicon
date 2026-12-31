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

@Test func followUpdateBaselineRoundTripsThroughDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "follow-updates-" + UUID().uuidString))
    let baseline: [Int: FollowUpdateEntry] = [7: FollowUpdateEntry(season: 2, airedCount: 5, checkedDay: "2026-11-16")]
    FollowUpdates.saveBaseline(baseline, to: defaults)
    #expect(FollowUpdates.loadBaseline(from: defaults) == baseline)
    let empty = try #require(UserDefaults(suiteName: "follow-updates-" + UUID().uuidString))
    #expect(FollowUpdates.loadBaseline(from: empty) == [:])
}

@Test func followPlanCapsRequestsNotAlertsBehindASummary() throws {
    // Ten series a day for a week: each day is one summary request, so all seventy alerts are planned and every
    // summary counts its whole day. Cutting the alerts at forty first left the later days unannounced.
    let days = ["2026-11-17", "2026-11-18", "2026-11-19", "2026-11-20", "2026-11-21", "2026-11-22", "2026-11-23"]
    var shows: [FollowedShow] = [], schedules: [Int: AirSchedule] = [:]
    for (offset, day) in days.enumerated() {
        for index in 0..<10 {
            let id = offset * 10 + index + 1
            shows.append(FollowedShow(id: id, name: "S\(id)"))
            schedules[id] = schedule(id, season: 1, dates: [day])
        }
    }
    let now = try #require(AirSchedule.date("2026-11-16", timeZone: TimeZone(identifier: "UTC")!))
    let plan = FollowUpdates.plan(shows: shows, schedules: schedules, baseline: [:], now: now,
                                  timeZone: TimeZone(identifier: "UTC")!)
    #expect(plan.count == 70)
    #expect(Set(plan.map(\.day)) == Set(days))
}

@Test func followPlanStillStopsAtTheRequestLimit() throws {
    // Five series a day are five requests, so eight days fill the forty and the ninth waits for the next plan.
    let days = (17...25).map { "2026-11-\($0)" }
    var shows: [FollowedShow] = [], schedules: [Int: AirSchedule] = [:]
    for (offset, day) in days.enumerated() {
        for index in 0..<5 {
            let id = offset * 5 + index + 1
            shows.append(FollowedShow(id: id, name: "S\(id)"))
            schedules[id] = schedule(id, season: 1, dates: [day])
        }
    }
    let now = try #require(AirSchedule.date("2026-11-16", timeZone: TimeZone(identifier: "UTC")!))
    let plan = FollowUpdates.plan(shows: shows, schedules: schedules, baseline: [:], now: now,
                                  timeZone: TimeZone(identifier: "UTC")!)
    #expect(plan.count == 40)
    #expect(plan.map(\.day).max() == "2026-11-24")
}

/// A muted series (#11000) announces and plans nothing, but its baseline still advances, so unmuting
/// doesn't announce everything that aired while it was muted.
@Test func followUpdatesMutedShowStaysSilentAndBaselineAdvances() throws {
    let muted = FollowedShow(id: 1, name: "A", alertsMuted: true)
    let value = schedule(1, season: 1, dates: ["2026-11-14", "2026-11-15", "2026-11-20"])
    let baseline: [Int: FollowUpdateEntry] = [1: FollowUpdateEntry(season: 1, airedCount: 1, checkedDay: "2026-11-14")]
    let result = FollowUpdates.evaluate(shows: [muted], schedules: [1: value], baseline: baseline, today: "2026-11-16")
    #expect(result.updates.isEmpty)
    #expect(result.baseline[1]?.airedCount == 2)
    let now = try #require(AirSchedule.date("2026-11-16", timeZone: TimeZone(identifier: "UTC")!))
    #expect(FollowUpdates.plan(shows: [muted], schedules: [1: value], baseline: result.baseline, now: now,
                               timeZone: TimeZone(identifier: "UTC")!).isEmpty)
    // Unmuted, the same state announces and plans as before.
    let loud = FollowedShow(id: 1, name: "A")
    #expect(FollowUpdates.evaluate(shows: [loud], schedules: [1: value], baseline: baseline, today: "2026-11-16")
        .updates.first?.episodes == [2])
    #expect(FollowUpdates.plan(shows: [loud], schedules: [1: value], baseline: result.baseline, now: now,
                               timeZone: TimeZone(identifier: "UTC")!).map(\.episodes) == [[3]])
}

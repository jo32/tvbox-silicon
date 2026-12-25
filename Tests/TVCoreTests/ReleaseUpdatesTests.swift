import Foundation
import Testing
@testable import TVCore

/// When a followed film is announced (#9110): once, on the day it opens, and never for a day that has gone.
@Suite struct ReleaseUpdatesTests {
    private func film(_ id: Int, date: String?) -> FollowedShow {
        FollowedShow(id: id, name: "Film \(id)", mediaType: .movie, date: date)
    }

    @Test func aDayIsOnlyADayTheCalendarHas() {
        #expect(ReleaseUpdates.isDay("2026-12-25"))
        #expect(ReleaseUpdates.isDay("2024-02-29"))
        #expect(ReleaseUpdates.isDay("2026-02-30") == false)
        #expect(ReleaseUpdates.isDay("2026-13-01") == false)
        #expect(ReleaseUpdates.isDay("0000-00-00") == false)
        #expect(ReleaseUpdates.isDay("2026") == false)
        #expect(ReleaseUpdates.isDay(nil) == false)
    }

    @Test func aFilmIsAnnouncedOnceOnItsOpeningDay() {
        let today = "2026-12-25"
        let films = [film(1, date: today)]
        // Seen for the first time: written down, not announced. Following it is not news of its opening.
        let first = ReleaseUpdates.evaluate(films: films, baseline: [:], today: today)
        #expect(first.updates.isEmpty)
        #expect(first.baseline[1]?.date == today)

        // The day before, the film still to come and its day already written down: today it opens, once. The date in
        // the baseline is the opening day itself, which is what following the film wrote — the check's own day is what
        // tells an announcement from a first sighting.
        let before = [1: ReleaseEntry(date: today, checkedDay: "2026-12-24")]
        let opened = ReleaseUpdates.evaluate(films: films, baseline: before, today: today)
        #expect(opened.updates == [ReleaseUpdate(movieID: 1, date: today)])

        // A second check on the same day tells the same story no more.
        let again = ReleaseUpdates.evaluate(films: films, baseline: opened.baseline, today: today)
        #expect(again.updates.isEmpty)
    }

    @Test func aFilmFollowedBeforeItOpenedIsAnnouncedOnItsDay() {
        // The path the app takes: the film is followed weeks early, so its opening day is already in the baseline when
        // the day comes. That day must still be told.
        let films = [film(10, date: "2027-04-09")]
        let followed = ReleaseUpdates.evaluate(films: films, baseline: [:], today: "2026-12-25")
        #expect(followed.updates.isEmpty)
        #expect(followed.baseline[10] == ReleaseEntry(date: "2027-04-09", checkedDay: "2026-12-25"))
        let onTheDay = ReleaseUpdates.evaluate(films: films, baseline: followed.baseline, today: "2027-04-09")
        #expect(onTheDay.updates == [ReleaseUpdate(movieID: 10, date: "2027-04-09")])
    }

    @Test func aDayThatHasPassedIsNotAnnouncedAfterTheFact() {
        // A check that first runs after the opening (the app was not opened that day) says nothing stale.
        let films = [film(11, date: "2026-12-20")]
        let before = [11: ReleaseEntry(date: "2026-12-20", checkedDay: "2026-12-18")]
        let late = ReleaseUpdates.evaluate(films: films, baseline: before, today: "2026-12-25")
        #expect(late.updates.isEmpty)
        #expect(late.baseline[11] == ReleaseEntry(date: "2026-12-20", checkedDay: "2026-12-25"))
    }

    @Test func aFilmStillToComeIsWrittenDownAndNotAnnounced() {
        let result = ReleaseUpdates.evaluate(films: [film(2, date: "2027-03-01")], baseline: [:], today: "2026-12-25")
        #expect(result.updates.isEmpty)
        #expect(result.baseline[2]?.date == "2027-03-01")
    }

    @Test func aFilmFollowedAfterItOpenedIsNeverAnnouncedLate() {
        // Followed today, opened last week: the day has gone, and no one is told about it.
        let result = ReleaseUpdates.evaluate(films: [film(3, date: "2026-12-18")], baseline: [:], today: "2026-12-25")
        #expect(result.updates.isEmpty)
        #expect(result.baseline[3]?.date == "2026-12-18")
    }

    @Test func aMovedOpeningDayIsAnnouncedOnItsNewDay() {
        let moved = [film(4, date: "2027-02-14")]
        let before = [4: ReleaseEntry(date: "2027-01-20", checkedDay: "2026-12-01")]
        let news = ReleaseUpdates.evaluate(films: moved, baseline: before, today: "2027-02-14")
        #expect(news.updates == [ReleaseUpdate(movieID: 4, date: "2027-02-14")])
        #expect(news.baseline[4]?.date == "2027-02-14")
        // The old day coming and going tells nothing, as it is no longer the film's day.
        let onOldDay = ReleaseUpdates.evaluate(films: moved, baseline: before, today: "2027-01-20")
        #expect(onOldDay.updates.isEmpty)
    }

    @Test func aFilmNoLongerFollowedLeavesTheBaseline() {
        let before = [5: ReleaseEntry(date: "2027-05-01", checkedDay: "2026-12-01"),
                      6: ReleaseEntry(date: "2027-06-01", checkedDay: "2026-12-01")]
        let result = ReleaseUpdates.evaluate(films: [film(5, date: "2027-05-01")], baseline: before, today: "2026-12-25")
        #expect(result.baseline[5] != nil)
        #expect(result.baseline[6] == nil)
    }

    @Test func aSeriesIsNotAFilmAndDoesNotEnterTheReleaseBaseline() {
        let series = FollowedShow(id: 7, name: "Series", mediaType: .tv, date: "2026-12-25")
        let result = ReleaseUpdates.evaluate(films: [series], baseline: [:], today: "2026-12-25")
        #expect(result.updates.isEmpty)
        #expect(result.baseline.isEmpty)
    }

    @Test func aFilmWithoutAReadableDateIsLeftOut() {
        let result = ReleaseUpdates.evaluate(films: [film(8, date: nil), film(9, date: "0000-00-00")],
                                            baseline: [:], today: "2026-12-25")
        #expect(result.updates.isEmpty)
        #expect(result.baseline.isEmpty)
    }

    @Test func howSoonAnOpeningIsSaysSoInDays() {
        #expect(ReleaseUpdates.days("2026-12-25", from: "2026-12-25") == 0)
        #expect(ReleaseUpdates.days("2026-12-26", from: "2026-12-25") == 1)
        #expect(ReleaseUpdates.days("2027-01-01", from: "2026-12-25") == 7)
        #expect(ReleaseUpdates.days("2026-12-24", from: "2026-12-25") == -1)
        #expect(ReleaseUpdates.days(nil, from: "2026-12-25") == nil)
        #expect(ReleaseUpdates.days("2026-12-25", from: "2026-02-30") == nil)
    }
}

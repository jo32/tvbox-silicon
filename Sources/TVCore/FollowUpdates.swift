import Foundation

/// What the follow-update check last saw of a series: its season and how much of it had aired, on the day it was
/// checked. Kept apart from the followed list itself, so the list's sync and backup shapes never change.
public struct FollowUpdateEntry: Codable, Hashable, Sendable {
    public var season: Int
    public var airedCount: Int
    /// "yyyy-MM-dd", the day of the check that wrote this entry.
    public var checkedDay: String

    public init(season: Int, airedCount: Int, checkedDay: String) {
        self.season = season; self.airedCount = airedCount; self.checkedDay = checkedDay
    }
}

/// A followed series with episodes out that its baseline had not seen: the season they belong to and their numbers.
public struct FollowUpdate: Hashable, Sendable, Identifiable {
    public let showID: Int
    public let season: Int
    /// The season opened since the baseline was written: every episode of it that has aired is news.
    public let isNewSeason: Bool
    public let episodes: [Int]
    /// How much of the season has aired now: two checks that find the same state tell the same story.
    public let airedCount: Int
    public var id: Int { showID }
    /// "7", "7-8", or "7, 9", as the Following Calendar writes episode numbers.
    public var range: String { AirSchedule.range(episodes) }

    public init(showID: Int, season: Int, isNewSeason: Bool, episodes: [Int], airedCount: Int) {
        self.showID = showID; self.season = season; self.isNewSeason = isNewSeason
        self.episodes = episodes; self.airedCount = airedCount
    }
}

/// A followed series' coming episodes, handed to the system ahead of time as one notification for that day.
public struct FollowAlert: Codable, Hashable, Sendable {
    public let showID: Int
    public let season: Int
    public let isNewSeason: Bool
    public let episodes: [Int]
    /// How much of the season is out once these are: what the baseline counts after the alert came.
    public let airedCount: Int
    /// "yyyy-MM-dd", the day they air.
    public let day: String

    public var update: FollowUpdate {
        FollowUpdate(showID: showID, season: season, isNewSeason: isNewSeason, episodes: episodes, airedCount: airedCount)
    }
    /// When the alert comes. TMDB names the day alone, so it is a fixed hour of the viewer's own.
    public func date(timeZone: TimeZone = .current) -> Date? {
        AirSchedule.date(day, timeZone: timeZone)?.addingTimeInterval(TimeInterval(FollowUpdates.alertHour - 12) * 3600)
    }
}

/// The follow-update check's memory and arithmetic (#1186): which followed series aired new episodes since the
/// last check, worked out from the air schedules against a baseline kept in user defaults of its own — the
/// schedules' cache lives in Caches, where the system may clear it, so it cannot hold this. The comparison is a
/// pure function of the schedules, the baseline and the day, so it is testable on its own; the App layer adds the
/// checking rhythm and the notifications themselves.
///
/// The baseline only ever moves with a check, and a series seen for the first time is written down silently:
/// without that, a fresh install (or a newly followed series) would announce every episode already out.
public enum FollowUpdates {
    static let storageKey = "followUpdateBaseline"

    public static func loadBaseline(from defaults: UserDefaults = .standard) -> [Int: FollowUpdateEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([Int: FollowUpdateEntry].self, from: data) else { return [:] }
        return saved
    }

    public static func saveBaseline(_ baseline: [Int: FollowUpdateEntry], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(baseline), forKey: storageKey)
    }

    // MARK: Ahead of time

    /// The hour of the air date an alert planned ahead comes at.
    public static let alertHour = 10
    /// A day with at most this many series gets a notification each; more share one summary. The plan's limit counts
    /// the requests that leaves, not the alerts behind them.
    public static let ownAlertLimit = 5
    static let planKey = "followUpdatePlan"

    public static func loadPlan(from defaults: UserDefaults = .standard) -> [FollowAlert] {
        defaults.data(forKey: planKey).flatMap { try? JSONDecoder().decode([FollowAlert].self, from: $0) } ?? []
    }

    public static func savePlan(_ plan: [FollowAlert], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(plan), forKey: planKey)
    }

    /// The coming days' alerts, soonest first: a check only runs when the app is opened or iOS grants it a moment, so
    /// an alert left to one came late or never (#9801, #10111). Two weeks ahead and at most `limit` notification
    /// requests, as the system keeps 64 for an app: a day over `ownAlertLimit` series costs the one summary it is
    /// announced as, so its alerts are never cut to fit. Every check plans again. A day already counted by the
    /// baseline isn't announced again.
    public static func plan(shows: [FollowedShow], schedules: [Int: AirSchedule], baseline: [Int: FollowUpdateEntry],
                            now: Date, timeZone: TimeZone = .current, limit: Int = 40) -> [FollowAlert] {
        let last = AirSchedule.day(now.addingTimeInterval(14 * 86_400), timeZone: timeZone)
        let alerts = shows.flatMap { show -> [FollowAlert] in
            // A muted series plans nothing; its baseline still advances at each check, so unmuting
            // announces only what airs after it (#11000).
            guard !show.isAlertsMuted, let schedule = schedules[show.id] else { return [] }
            var aired = 0
            return schedule.days.compactMap { day in
                let opens = aired == 0 && schedule.season > 1
                aired += day.episodes.count
                let alert = FollowAlert(showID: show.id, season: schedule.season, isNewSeason: opens, episodes: day.episodes,
                                        airedCount: aired, day: day.date)
                guard day.date <= last, let date = alert.date(timeZone: timeZone), date > now else { return nil }
                if let seen = baseline[show.id], seen.season > schedule.season
                    || seen.season == schedule.season && seen.airedCount >= aired { return nil }
                return alert
            }
        }
        let byDay = Dictionary(grouping: alerts, by: \.day)
        var planned: [FollowAlert] = [], requests = 0
        for day in byDay.keys.sorted() {
            let dayAlerts = byDay[day]!
            let cost = dayAlerts.count > ownAlertLimit ? 1 : dayAlerts.count
            guard requests + cost <= limit else { break }
            requests += cost
            planned += dayAlerts.sorted { $0.showID < $1.showID }
        }
        return planned
    }

    /// The baseline with the planned alerts that have come counted as seen, so a check doesn't announce them again.
    public static func counting(_ plan: [FollowAlert], into baseline: [Int: FollowUpdateEntry], now: Date,
                                timeZone: TimeZone = .current) -> [Int: FollowUpdateEntry] {
        var next = baseline
        for alert in plan {
            guard let date = alert.date(timeZone: timeZone), date <= now else { continue }
            if let old = next[alert.showID], (old.season, old.airedCount) >= (alert.season, alert.airedCount) { continue }
            next[alert.showID] = FollowUpdateEntry(season: alert.season, airedCount: alert.airedCount, checkedDay: alert.day)
        }
        return next
    }

    // MARK: Checking

    /// Compares the followed series' schedules with the baseline. Returns the series with new episodes and the
    /// baseline as this check leaves it: every followed series written down as it stands now, series no longer
    /// followed dropped, and a series without a schedule keeping what it had.
    public static func evaluate(shows: [FollowedShow], schedules: [Int: AirSchedule], baseline: [Int: FollowUpdateEntry],
                                today: String) -> (updates: [FollowUpdate], baseline: [Int: FollowUpdateEntry]) {
        var updates: [FollowUpdate] = []
        var next: [Int: FollowUpdateEntry] = [:]
        for show in shows {
            guard let schedule = schedules[show.id] else {
                if let kept = baseline[show.id] { next[show.id] = kept }
                continue
            }
            let aired = schedule.aired(today: today)
            next[show.id] = FollowUpdateEntry(season: schedule.season, airedCount: aired, checkedDay: today)
            guard !show.isAlertsMuted, let old = baseline[show.id] else { continue }
            if schedule.season > old.season {
                let episodes = schedule.days.filter { $0.date <= today }.flatMap(\.episodes).sorted()
                if !episodes.isEmpty {
                    updates.append(FollowUpdate(showID: show.id, season: schedule.season, isNewSeason: true,
                                                episodes: episodes, airedCount: aired))
                }
            } else if schedule.season == old.season, aired > old.airedCount {
                // The aired episodes past the ones the baseline counted, in the order they aired. Counting from
                // the same day list `aired` reads keeps the two in step even when TMDB dates an episode on a
                // day a check has already seen.
                let airedEpisodes = schedule.days.filter { $0.date <= today }.flatMap(\.episodes)
                let fresh = Array(airedEpisodes.dropFirst(old.airedCount)).sorted()
                if !fresh.isEmpty {
                    updates.append(FollowUpdate(showID: show.id, season: schedule.season, isNewSeason: false,
                                                episodes: fresh, airedCount: aired))
                }
            }
        }
        return (updates, next)
    }
}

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
            guard let old = baseline[show.id] else { continue }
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

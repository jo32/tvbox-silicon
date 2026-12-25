import Foundation

/// What the release check last announced of a followed film (#9110): the day it opened, and the day the check looked.
/// Kept apart from the series' baseline (`FollowUpdates`), so neither check can move the other's memory, and a series
/// and a film that share a TMDB id cannot overwrite one another.
public struct ReleaseEntry: Codable, Hashable, Sendable {
    /// The opening day as the check found it, "yyyy-MM-dd".
    public var date: String
    /// "yyyy-MM-dd", the day of the check that wrote this entry. It is what tells an announcement already made from
    /// one still due: the opening day in `date` is written down as soon as the film is followed, so the date alone
    /// cannot say whether its day was told yet.
    public var checkedDay: String

    public init(date: String, checkedDay: String) {
        self.date = date; self.checkedDay = checkedDay
    }
}

/// A followed film whose opening day has come: the day itself, and whether it is the first time the check sees it.
public struct ReleaseUpdate: Hashable, Sendable, Identifiable {
    public let movieID: Int
    /// The day it opens, "yyyy-MM-dd".
    public let date: String
    public var id: Int { movieID }

    public init(movieID: Int, date: String) {
        self.movieID = movieID; self.date = date
    }
}

/// Telling the viewer when a followed film opens (#9110), as `FollowUpdates` tells them of new episodes: a pure
/// comparison of the followed films, the baseline and the day, so it is testable on its own.
///
/// A film is announced once, on the day it opens — not the evening before, and not again if a later check runs the same
/// day. A film that was followed after it opened is never announced late: its day has gone, and only the day itself is
/// told. A date TMDB moves is written down as it moves and announced on its new day.
///
/// The comparison reads the date kept with the film (`FollowedShow.date`), which following the film writes and the
/// Coming Soon shelf refreshes; a film without one is skipped until the shelf has given it one.
public enum ReleaseUpdates {
    static let storageKey = "releaseUpdateBaseline"

    public static func loadBaseline(from defaults: UserDefaults = .standard) -> [Int: ReleaseEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode([Int: ReleaseEntry].self, from: data) else { return [:] }
        return saved
    }

    public static func saveBaseline(_ baseline: [Int: ReleaseEntry], to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(baseline), forKey: storageKey)
    }

    /// Whether a date is a day this app can read and write: "yyyy-MM-dd", and no further away than a schedule can
    /// move. A TMDB date of "0000-00-00" or a year alone is not a day to tell anyone about.
    public static func isDay(_ value: String?) -> Bool {
        guard let value, value.count == 10 else { return false }
        let parts = value.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year >= 1900, year <= 2200, (1...12).contains(month), (1...31).contains(day) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return false }
        // A day the calendar doesn't have (31 April) comes back as another one.
        let parts2 = calendar.dateComponents([.year, .month, .day], from: date)
        return parts2.year == year && parts2.month == month && parts2.day == day
    }

    /// The films opening today, and the baseline as this check leaves it: every followed film written down as it
    /// stands, films no longer followed dropped.
    ///
    /// `today`: "yyyy-MM-dd", in the calendar's own zone. Only the day itself is told: a check that first runs after a
    /// film opened announces nothing stale, and one that runs the evening before says nothing yet. A film seen for the
    /// first time is written down and not announced — following it is an act of intent, and one made about a film
    /// already out is no news of its opening either.
    public static func evaluate(films: [FollowedShow], baseline: [Int: ReleaseEntry], today: String)
        -> (updates: [ReleaseUpdate], baseline: [Int: ReleaseEntry]) {
        var updates: [ReleaseUpdate] = []
        var next: [Int: ReleaseEntry] = [:]
        for film in films where film.mediaType == .movie {
            guard isDay(film.date), let date = film.date else { continue }
            let old = baseline[film.id]
            next[film.id] = ReleaseEntry(date: date, checkedDay: today)
            // The day it opens, and no other: a date that moved is told on its new day rather than the old one.
            guard date == today else { continue }
            // Seen for the first time: written down, not announced.
            guard let old else { continue }
            // Told about this day already, by an earlier check the same day: one opening is one story. Every other
            // case is news — a date that moved onto today included, which keeps the day it moved away from.
            guard old.date != date || old.checkedDay != today else { continue }
            updates.append(ReleaseUpdate(movieID: film.id, date: date))
        }
        return (updates, next)
    }

    /// "Opens today", "Opens tomorrow", "Opens 12月26日" — how soon, as the shelf says it under a cover. `date` and
    /// `today` are "yyyy-MM-dd"; nil when the day is unknown or already gone.
    public static func days(_ date: String?, from today: String) -> Int? {
        guard isDay(date), let date, let start = day(today), let value = day(date) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.dateComponents([.day], from: start, to: value).day
    }

    private static func day(_ value: String) -> Date? {
        guard isDay(value) else { return nil }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

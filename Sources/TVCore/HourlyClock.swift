import Foundation

/// The player's time and battery shown by themselves for a moment at each full hour (#7925); off unless chosen.
public enum HourlyClock {
    public static let key = "player.timeOnTheHour"
    /// How long they stay.
    public static let shownFor: TimeInterval = 10

    /// How much longer they show if `date` is just past a full hour, else nil: a timer that comes late (the app was
    /// in the background, the device slept) shows nothing for an hour that began a while ago.
    public static func remaining(at date: Date, calendar: Calendar = .current) -> TimeInterval? {
        guard let hour = calendar.dateInterval(of: .hour, for: date)?.start else { return nil }
        let left = shownFor - date.timeIntervalSince(hour)
        return left > 0 ? left : nil
    }

    /// Seconds until the next full hour.
    public static func untilNextHour(from date: Date, calendar: Calendar = .current) -> TimeInterval {
        calendar.dateInterval(of: .hour, for: date).map { max(0, $0.end.timeIntervalSince(date)) } ?? 3600
    }
}

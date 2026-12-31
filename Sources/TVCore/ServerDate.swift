import Foundation

/// Dates as servers and feeds write them, parsed with formatters made once: a feed's items, an
/// AList folder's files and an Emby library's entries each asked for a date per row, and every
/// ask built its own `ISO8601DateFormatter` or `DateFormatter` first.
///
/// A formatter is not safe to share while its settings change, so none of these ever change
/// after they are made — one per shape, instead of one whose `formatOptions` or `dateFormat`
/// is rewritten between tries — and every use is under one lock, so two rows parsed at the
/// same time on different threads never share a formatter mid-parse. Parsing is short; the
/// lock is held for one date at a time.
enum ServerDate {
    /// An ISO 8601 internet date-time, with fractional seconds when the text carries them
    /// (`2026-12-22T08:00:00.123Z`), without when it does not. `fractionalSeconds: false`
    /// tries only the plain shape, for a caller that has already cut the fraction off.
    static func iso8601(_ text: String, fractionalSeconds: Bool = true) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if fractionalSeconds, let date = fractional.date(from: text) { return date }
        return plain.date(from: text)
    }

    /// The first of `formats` that reads `text`, in `en_US_POSIX` at GMT: the fixed shapes
    /// RFC 822 feeds write, whose month and weekday names do not follow the viewer's locale.
    /// A formatter is kept per format, made the first time that format is asked for.
    static func date(_ text: String, formats: [String]) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        for format in formats {
            let formatter: DateFormatter
            if let known = byFormat[format] {
                formatter = known
            } else {
                formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = format
                byFormat[format] = formatter
            }
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    private static let lock = NSLock()
    // Only ever touched under `lock`, and never reconfigured once made.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
    nonisolated(unsafe) private static var byFormat: [String: DateFormatter] = [:]
}

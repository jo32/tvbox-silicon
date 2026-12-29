import Foundation

/// The rate for listening sources (not songs or the novel reader's speech engine).
/// Keep the old presets and add 0.05× steps across the same supported range.
public enum MusicListeningSpeed {
    public static let key = "musicAudiobookSpeed"
    public static let presets: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]
    public static let range = 0.25...4.0
    public static let step = 0.05
    public static let standard = 1.0

    /// A short label for the rate, with the fine 0.05× steps (#4864).
    public static func label(_ rate: Double) -> String { rate.formatted(.number.precision(.fractionLength(0...2))) + "×" }
    /// The rate one fine step slower or faster; nil at the end of the range.
    public static func stepped(_ rate: Double, faster: Bool) -> Double? {
        let next = normalized(normalized(rate) + (faster ? step : -step))
        return next == normalized(rate) ? nil : next
    }

    /// Round through integer twentieths so dragging and stepping pick the same exact values.
    public static func normalized(_ rate: Double) -> Double {
        guard rate.isFinite, rate > 0 else { return standard }
        let bounded = min(range.upperBound, max(range.lowerBound, rate))
        return (bounded * 20).rounded() / 20
    }

    public static func load(defaults: UserDefaults = .standard) -> Double {
        normalized(defaults.double(forKey: key))
    }

    public static func save(_ rate: Double, defaults: UserDefaults = .standard) {
        defaults.set(normalized(rate), forKey: key)
    }

    // MARK: Each book's own speed (#10682)

    /// Where each book's speed is kept, by the book's playback-history identity
    /// (`PlaybackHistoryContext.id`), as the novel reader keeps each book's read-aloud speed
    /// (`NovelReadAloudMemory`). The single key above holds the speed chosen last, for a book with
    /// none of its own, so a speed set before this existed is the one every book starts from.
    public static let booksKey = "musicAudiobookSpeed.books"
    static let bookLimit = 200

    private struct BookSpeed: Codable {
        var rate: Double
        /// When the book was last set to it: the oldest go once there are more than `bookLimit` books.
        var used: Date
    }

    /// `book`'s own speed, or nil when it has none and the last chosen one applies.
    public static func load(book: String, defaults: UserDefaults = .standard) -> Double? {
        guard !book.isEmpty, let kept = books(defaults: defaults)[book] else { return nil }
        return normalized(kept.rate)
    }

    /// Keeps `rate` as `book`'s own speed, and as the last chosen one for books without their own.
    public static func save(_ rate: Double, book: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        save(rate, defaults: defaults)
        guard !book.isEmpty else { return }
        var kept = books(defaults: defaults)
        kept[book] = BookSpeed(rate: normalized(rate), used: now)
        if kept.count > bookLimit {
            for (old, _) in kept.sorted(by: { $0.value.used < $1.value.used }).prefix(kept.count - bookLimit) { kept[old] = nil }
        }
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: booksKey) }
    }

    private static func books(defaults: UserDefaults) -> [String: BookSpeed] {
        guard let data = defaults.data(forKey: booksKey) else { return [:] }
        return (try? JSONDecoder().decode([String: BookSpeed].self, from: data)) ?? [:]
    }
}

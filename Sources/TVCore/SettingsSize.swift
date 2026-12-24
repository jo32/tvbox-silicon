import Foundation

/// How much the app's settings hold. tvOS ends an app that saves a setting once all of them come to about 1 MB: the crash
/// is then in whatever is saved next, and says nothing about what is large. So a launch that finds them close to
/// that names the largest kinds of keys in its report.
enum SettingsSize {
    /// Bytes from which the launch reports them, well before the limit.
    static let large = 600_000

    /// Nil while the settings are small.
    static func report(_ settings: [String: Any], from limit: Int = large) -> String? {
        var sizes: [String: Int] = [:]
        for (key, value) in settings { sizes[kind(of: key), default: 0] += size(value) }
        let total = sizes.values.reduce(0, +)
        guard total >= limit else { return nil }
        let largest = sizes.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(5)
        return "settings are large\n" + largest.map { "\($0.key)=\($0.value / 1024)KB" }.joined(separator: " ") + " total=\(total / 1024)KB"
    }

    /// A key without what it is about ("playback.quality.<source>"): its first two words, so no source or title is named.
    static func kind(of key: String) -> String {
        key.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).prefix(2).map { String($0.prefix(32)) }.joined(separator: ".")
    }

    private static func size(_ value: Any) -> Int {
        if let data = value as? Data { return data.count }
        if let text = value as? String { return text.utf8.count }
        return (try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0).count) ?? 8
    }
}

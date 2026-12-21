import Foundation

/// Which lines an episode picker offers (#4447). Some sources list both an original-quality line and a fast (lighter,
/// transcoded) line for every drive ("夸克原画#01 / 夸克极速#01 / UC原画 / UC极速"), so the line strip fills up with
/// duplicates. With Hide Fast Lines on, the fast ones are left out of the picker and only the original-quality lines
/// remain. The lines themselves are untouched; when hiding them would leave nothing to pick (a source that offers
/// only fast lines), every line stays shown.
public enum PlaybackLineFilter {
    /// UserDefaults key of the switch: off unless the viewer turns it on.
    public static let hideFastKey = "player.hideFastLines"

    /// Words that mark the lighter, faster encode. Kept conservative: a line is only hidden when its name carries
    /// one of these (after trimming, case and width folding, and dropping spaces and separators).
    public static let fastWords: [String] = ["极速", "極速", "急速", "快速", "流畅", "流暢", "省流", "高速"]

    /// Words that mark an original-quality line. A line whose name carries one of these is never hidden, even if it
    /// also carries a fast word ("原画极速" stays shown).
    public static let originalWords: [String] = ["原画", "原畫", "蓝光", "藍光", "超清", "高清", "原盘", "原盤", "原片",
                                                 "无损", "無損", "4k", "杜比", "hdr", "蓝光原盘"]

    /// Trims, folds case and full-width forms, and drops spaces, underscores and dashes, so "#01", "(无限)" and
    /// "5G" suffixes don't matter and "4K"/"４ｋ"/"4k" compare alike.
    static func normalized(_ flag: String) -> String {
        flag.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    /// Whether a line's name marks it as a fast / lighter encode rather than the original.
    public static func isFast(_ flag: String) -> Bool {
        let text = normalized(flag)
        guard !text.isEmpty, !originalWords.contains(where: { text.contains($0) }) else { return false }
        return fastWords.contains { text.contains($0) }
    }

    /// Whether a line's name marks it as an original-quality line.
    public static func isOriginal(_ flag: String) -> Bool {
        let text = normalized(flag)
        guard !text.isEmpty else { return false }
        return originalWords.contains { text.contains($0) }
    }

    /// The lines to offer, in their original order and without duplicates. With `hideFast` on the fast ones are
    /// taken out; if that would leave nothing, the whole list comes back unchanged, so a picker always has a line.
    public static func visible(_ flags: [String], hideFast: Bool) -> [String] {
        var seen = Set<String>()
        let unique = flags.filter { seen.insert($0).inserted }
        guard hideFast else { return unique }
        let kept = unique.filter { !isFast($0) }
        return kept.isEmpty ? unique : kept
    }

    /// Which line a picker should select: `current` when it is shown, else the first shown line (nil when the list
    /// is empty).
    public static func preferredFlag(_ flags: [String], current: String?, hideFast: Bool) -> String? {
        let shown = visible(flags, hideFast: hideFast)
        if let current, shown.contains(current) { return current }
        return shown.first
    }

    /// Whether the switch is on in `defaults` (off when nothing is stored).
    public static func isHideFast(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: hideFastKey)
    }

    /// Turns the switch on or off in `defaults`.
    public static func setHideFast(_ on: Bool, defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: hideFastKey)
    }
}

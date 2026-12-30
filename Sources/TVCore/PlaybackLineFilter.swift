import Foundation

/// Which lines an episode picker offers (#4447). Some sources list both an original-quality line and a fast (lighter,
/// transcoded) line for every drive ("夸克原画#01 / 夸克极速#01 / UC原画 / UC极速"), so the line strip fills up with
/// duplicates. With Hide Fast Lines on, the fast ones are left out of the picker and all other lines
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

    /// Which line a picker should select: `current` when it is shown, else the first shown line matching the
    /// viewer's cloud priority order, else the first shown line (nil when the list is empty).
    public static func preferredFlag(_ flags: [String], current: String?, hideFast: Bool,
                                     cloud: PreferredCloudLine = .automatic) -> String? {
        preferredFlag(flags, current: current, hideFast: hideFast, cloudOrder: cloud == .automatic ? [] : [cloud])
    }

    public static func preferredFlag(_ flags: [String], current: String?, hideFast: Bool,
                                     cloudOrder: [PreferredCloudLine]) -> String? {
        let shown = visible(flags, hideFast: hideFast)
        if let current, shown.contains(current) { return current }
        guard !cloudOrder.isEmpty else { return shown.first }
        return PreferredCloudLine.match(shown, hideFast: false, order: cloudOrder)?.flag ?? shown.first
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

/// A viewer's optional first choice for a new video's cloud line (#1707). This recognizes only labels; it neither
/// changes the source's addresses nor promises that a particular provider can play without signing in.
public enum PreferredCloudLine: String, CaseIterable, Sendable {
    case automatic, quark, baidu, aliyun, uc, xunlei, pan115, pan123, tianyi, mobile, guangya

    public static let key = "player.preferredCloudLine"
    /// Comma-separated drive priority order (#11039); empty falls back to the single `key` choice.
    public static let orderKey = "player.preferredCloudOrder"
    public static let standard = PreferredCloudLine.automatic
    /// Concrete cloud drives that can be ordered, excluding `.automatic`.
    public static let drives: [Self] = [.quark, .baidu, .aliyun, .uc, .xunlei, .pan115, .pan123, .tianyi, .mobile, .guangya]

    public static func current(defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? standard
    }

    public static func parseOrder(_ raw: String) -> [Self] {
        var seen = Set<Self>()
        return raw.split(separator: ",").compactMap { Self(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 != .automatic && seen.insert($0).inserted }
    }

    public static func encodeOrder(_ drives: [Self]) -> String {
        var seen = Set<Self>()
        return drives.filter { $0 != .automatic && seen.insert($0).inserted }.map(\.rawValue).joined(separator: ",")
    }

    /// Effective priority list: the saved multi-drive order when non-empty, else the legacy single-drive choice.
    public static func effectiveOrder(primary: Self, rawOrder: String) -> [Self] {
        let parsed = parseOrder(rawOrder)
        // The Apple TV row and the assistant write only the single choice: an order that no longer starts with it is old.
        if !parsed.isEmpty, parsed.first == primary { return parsed }
        return primary == .automatic ? [] : [primary]
    }

    public static func currentOrder(defaults: UserDefaults = .standard) -> [Self] {
        effectiveOrder(primary: current(defaults: defaults), rawOrder: defaults.string(forKey: orderKey) ?? "")
    }

    /// Short summary for Settings, e.g. "Automatic" or "Baidu Netdisk › UC".
    public static func summary(for order: [Self]) -> String {
        guard !order.isEmpty else { return Self.automatic.title }
        return order.map(\.title).joined(separator: " › ")
    }

    public var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .quark: L10n.text("Quark")
        case .baidu: L10n.text("Baidu Netdisk")
        case .aliyun: L10n.text("Aliyun Drive")
        case .uc: "UC"
        case .xunlei: L10n.text("Xunlei")
        case .pan115: L10n.text("115 Cloud")
        case .pan123: L10n.text("123pan")
        case .tianyi: L10n.text("Tianyi Cloud")
        case .mobile: L10n.text("China Mobile Cloud")
        case .guangya: L10n.text("Guangya Cloud")
        }
    }

    public static var note: String {
        L10n.text("On a new video, prefer a visible line labeled with this drive. Keep the last watched line and season choices. A line that may need signing in waits for Play.")
    }

    /// Explicit drive names and established aliases; a label mentioning several drives is ambiguous. ASCII aliases
    /// need a word boundary (so “music” or “ucinema” cannot match UC). Unknown names leave the normal choice alone.
    static func provider(of flag: String) -> Self? {
        guard flag.utf8.count <= 512 else { return nil }
        let name = flag.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        func word(_ value: String) -> Bool {
            // A number after the name counts lines (UC1, UC2) or gives a quality (quark4k).
            name.range(of: "(?<![a-z0-9])" + value + "(?![a-z])", options: .regularExpression) != nil
        }
        func contains(_ values: [String]) -> Bool { values.contains { name.contains($0) } }
        var matches: [Self] = []
        if contains(["夸克", "夸父"]) || word("quark") { matches.append(.quark) }
        if contains(["百度", "度盘", "度盤", "嘟嘟"]) || word("baidu") { matches.append(.baidu) }
        if contains(["阿里云", "阿里雲", "阿里盘", "阿里盤", "阿狸"]) || word("aliyun") { matches.append(.aliyun) }
        if contains(["优汐", "優汐"]) || word("uc") { matches.append(.uc) }
        if contains(["迅雷"]) || word("xunlei") { matches.append(.xunlei) }
        if name.trimmingCharacters(in: .whitespacesAndNewlines) == "115" || contains(["115网盘", "115網盤", "115云盘", "115雲盤", "115原画", "115原畫"]) || word("pan115") {
            matches.append(.pan115)
        }
        // The number alone may count lines or episodes: it needs a word of a drive behind it.
        if name.range(of: "(?<![0-9])123(云|雲|网|網|盘|盤|原|极|極)", options: .regularExpression) != nil || word("pan123") { matches.append(.pan123) }
        if contains(["天翼"]) || word("pan189") { matches.append(.tianyi) }
        if contains(["移动云", "移動雲", "移动网盘", "移动原画", "移动极速", "139云", "和彩云"]) { matches.append(.mobile) }
        if contains(["光鸭", "光鴨"]) || word("guangya") { matches.append(.guangya) }
        return matches.count == 1 ? matches.first : nil
    }

    /// Keep the current selection whenever it exists; otherwise choose the first matching visible line, or nil to
    /// let the caller keep its existing selection policy. Do not make a hidden line visible to satisfy a preference.
    public func initialFlag(_ flags: [String], current: String? = nil, hideFast: Bool) -> String? {
        let visible = PlaybackLineFilter.visible(flags, hideFast: hideFast)
        if let current, visible.contains(current) { return current }
        guard self != .automatic else { return nil }
        return Self.match(visible, hideFast: false, order: [self])?.flag
    }

    /// First visible line matching the viewer's ordered cloud drive priority, with the drive that matched (#11039).
    public static func match(_ flags: [String], hideFast: Bool, order: [Self]) -> (flag: String, provider: Self)? {
        let visible = PlaybackLineFilter.visible(flags, hideFast: hideFast)
        for drive in order where drive != .automatic {
            if let found = visible.first(where: { provider(of: $0) == drive }) {
                return (found, drive)
            }
        }
        return nil
    }

    /// Stable-sorts `flags` so lines matching earlier drives in `order` appear first, keeping unmatched lines
    /// in their original relative order (#11039).
    public static func ordered(_ flags: [String], by order: [Self]) -> [String] {
        let drives = order.filter { $0 != .automatic }
        guard !drives.isEmpty, flags.count > 1 else { return flags }
        let rank: (String) -> Int = { flag in
            guard let drive = provider(of: flag), let index = drives.firstIndex(of: drive) else { return drives.count }
            return index
        }
        return flags.enumerated().sorted { lhs, rhs in
            let l = rank(lhs.element), r = rank(rhs.element)
            return l == r ? lhs.offset < rhs.offset : l < r
        }.map(\.element)
    }
}

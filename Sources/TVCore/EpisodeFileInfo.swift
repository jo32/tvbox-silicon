import Foundation

/// The small line under an episode whose name is a file name (#620): its resolution and size, "4K · 5.2G" for
/// "[5.2GB]The.Silent.Storm.2026.S01E01.2160p.HQ.WEB-DL.mp4". The pickers show such episodes as 第1集 (`EpisodeLabels`),
/// so this is what is left of the file name. Display only, read from the name; nil when it gives neither.
public enum EpisodeFileInfo {
    private static let videoExtensions: Set<String> = ["mkv", "mp4", "ts", "m2ts", "mov", "avi", "flv", "wmv", "iso", "rmvb", "webm"]

    /// The name to show for the video playing (#9596): its episode's, else the address's when that is a video file's.
    public static func playingName(episode: String?, url: URL) -> String? {
        if let name = episode?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        let file = url.lastPathComponent
        return videoExtensions.contains((file as NSString).pathExtension.lowercased()) ? file : nil
    }

    /// The source-supplied name of a line's only episode. Unlike the compact episode label, keep the full original
    /// name, including any tags or size it gives. A source may supply only a display name: do not infer a filename
    /// from the playback URL, and never use an episode from another line.
    public static func singleEpisodeName(_ episodes: [Episode]) -> String? {
        guard episodes.count == 1, let name = episodes.first?.name,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Only a file name says something: an ordinary film's "正片" or "HD" would be a stray line.
        guard summary(name) != nil || videoExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        return name
    }

    /// `title` is what the picker shows for the episode: a resolution it already says ("第1集 · 4K", "4K国语") isn't repeated.
    public static func summary(_ name: String, besides title: String? = nil) -> String? {
        // Most names (第1集, 正片) have no digit at all: no need to look further.
        guard name.utf8.contains(where: { $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        var parts: [String] = []
        if let resolution = resolution(name), title?.range(of: resolution, options: .caseInsensitive) == nil { parts.append(resolution) }
        if let size = size(name) { parts.append(size) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The line as the pickers draw it: the name's media badges (4K, Dolby Vision, Atmos) and its size with badges on
    /// (#2542), else the text line.
    public struct Detail: Hashable, Sendable {
        /// "4K · 5.2G", or nil when the name gives neither (it may still have badges).
        public let text: String?
        public let size: String?
        /// Empty with badges off.
        public let badges: [MediaBadge]
        public init(text: String?, size: String? = nil, badges: [MediaBadge] = []) {
            self.text = text; self.size = size; self.badges = badges
        }
        /// The line as text, for measuring a tile by it and reading it out: "4K · HDR10 · 5.2G".
        public var plain: String {
            badges.isEmpty ? text ?? "" : (badges.map(\.text) + [size].compactMap { $0 }).joined(separator: " · ")
        }
        /// What a small tile (第1集) makes room for: two badges in their short words and the size, "4K · DV · 5.2G". A
        /// tile sized for every badge would leave a grid of a few wide tiles; the rest give way in the tile.
        public var compact: String {
            badges.isEmpty ? text ?? "" : (badges.prefix(2).map(\.short) + [size].compactMap { $0 }).joined(separator: " · ")
        }
    }

    /// An episode's line, or nil when its name says nothing. A badge the picker's label already shows, in any spelling
    /// (第1集 · 4K, 第1集 · 2160p), isn't repeated. A whole file name shown as it is keeps every badge: a card cuts the name
    /// in the middle, where its tags are, and the badges read quicker than the name.
    public static func detail(_ name: String, besides title: String? = nil, badges: Bool) -> Detail? {
        let text = summary(name, besides: title)
        var shown: [MediaBadge] = []
        if badges {
            let label = title.flatMap { $0 == name ? nil : $0 }
            let labelSays = Set(label.map { MediaTags($0).badges.map(\.text) } ?? [])
            shown = MediaTags(name).badges.filter { badge in
                guard let label, !labelSays.contains(badge.text) else { return label == nil }
                return label.range(of: badge.text, options: .caseInsensitive) == nil && label.range(of: badge.short, options: .caseInsensitive) == nil
            }
        }
        guard text != nil || !shown.isEmpty else { return nil }
        return Detail(text: text, size: size(name), badges: shown)
    }

    /// Every episode's line that has one, by episode id, next to the labels the pickers show (`EpisodeLabels`). Worked out
    /// with them, off the main thread: a line can hold thousands of episodes.
    public static func details(_ episodes: [Episode], labels: [Episode.ID: String],
                               badges: Bool = MediaBadgeSetting.isOn()) -> [Episode.ID: Detail] {
        var result: [Episode.ID: Detail] = [:]
        for episode in episodes {
            if let detail = detail(episode.name, besides: labels[episode.id] ?? episode.name, badges: badges) { result[episode.id] = detail }
        }
        return result
    }

    /// What each line's names say, the best of its episodes and the line's own name ("4K", "杜比视界"), by line: the
    /// show's page sums up the line it shows (#2542).
    public static func lineTags(_ episodes: [Episode]) -> [String: MediaTags] {
        var result: [String: MediaTags] = [:]
        for episode in episodes {
            let tags = MediaTags(episode.name)
            if let kept = result[episode.flag] { result[episode.flag] = MediaTags.best([kept, tags]) }
            else { result[episode.flag] = MediaTags.best([MediaTags(episode.flag), tags]) }
        }
        return result.filter { !$0.value.isEmpty }
    }

    /// 8K, 4K, 2K, 1080P, 720P or 480P, from its own name (4K, UHD) or its line count (2160p), as a word of its own:
    /// `S01E04K` or `24K纯金` is not 4K.
    static func resolution(_ name: String) -> String? { MediaTags(name).resolution?.label }

    /// "5.2G" for 5.2GB, "797M" for 796.61MB: a size with its unit (GB, MB, TB), or a bare G/M/T in brackets (【1.7G】).
    /// A G or M alone elsewhere is too often something else (5G, 60M).
    static func size(_ name: String) -> String? {
        let range = NSRange(name.startIndex..., in: name)
        guard let match = sizeWithUnit.firstMatch(in: name, range: range) ?? bracketedSize.firstMatch(in: name, range: range),
              let number = Range(match.range(at: 1), in: name).flatMap({ Double(name[$0]) }), number > 0,
              let unit = Range(match.range(at: 2), in: name).map({ name[$0].uppercased() }) else { return nil }
        // Megabytes as a whole number; gigabytes and terabytes with one decimal, without a trailing .0.
        let shown = unit == "M" ? String(Int(number.rounded())) : String(format: "%.1f", number).replacingOccurrences(of: ".0", with: "")
        return shown + unit
    }

    private static let sizeWithUnit = try! NSRegularExpression(pattern: #"(?<![0-9.A-Z])([0-9]{1,4}(?:\.[0-9]{1,3})?)\s?([TGM])i?B(?![A-Z])"#,
                                                                options: .caseInsensitive)
    private static let bracketedSize = try! NSRegularExpression(pattern: #"[\[(【（]\s*([0-9]{1,4}(?:\.[0-9]{1,3})?)\s?([TGM])\s*[\])】）]"#,
                                                                 options: .caseInsensitive)
}

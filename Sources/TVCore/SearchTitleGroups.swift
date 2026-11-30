import Foundation

/// A search of every source, one entry per work (#1088, #2480, #2615): ten sources answering "凡人修仙传" make one card
/// that says "10 sources", not ten cards to try one by one. The best copy leads its group: the sharpest picture the
/// title or note admits to, then the caller's source order (healthy and preferred sources first), then the most episodes.
public enum SearchTitleGroups {
    public struct Group<Item>: Identifiable {
        /// The work's normalized name, its season past the first, and the year it was first seen with: stable while
        /// more pages arrive, so a card keeps its place and identity.
        public let id: String
        /// Best first; never empty.
        public internal(set) var items: [Item]
        public var best: Item { items[0] }
        fileprivate var year: Int?
    }

    /// `items` (already in the order the page shows them) as groups in order of first appearance. Two items are one
    /// work when their names match once a season past the first, bracketed notes (【4K】, [国语]), case, width,
    /// script and punctuation are set aside, and their years (when both have one) are at most a year apart.
    /// `mergeable` false (a folder, a plugin setting) keeps an item to itself under `id`.
    public static func group<Item>(_ items: [Item], id: (Item) -> String, name: (Item) -> String, year: (Item) -> String?,
                                   note: (Item) -> String = { _ in "" }, mergeable: (Item) -> Bool = { _ in true },
                                   sourceRank: (Item) -> Int = { _ in 0 }) -> [Group<Item>] {
        var groups: [Group<Item>] = []
        var buckets: [String: [Int]] = [:]
        for item in items {
            let key = mergeable(item) ? workKey(name(item)) : nil
            guard let key else {
                groups.append(Group(id: "item:" + id(item), items: [item]))
                continue
            }
            let found = firstYear(year(item))
            if let index = buckets[key]?.first(where: { index in
                guard let have = groups[index].year, let found else { return true }
                return abs(have - found) <= 1
            }) {
                groups[index].items.append(item)
                if groups[index].year == nil { groups[index].year = found }
            } else {
                buckets[key, default: []].append(groups.count)
                groups.append(Group(id: "work:\(key)#\(found.map(String.init) ?? "")", items: [item], year: found))
            }
        }
        // Best first inside each group; the groups themselves keep the order they first showed in.
        for index in groups.indices where groups[index].items.count > 1 {
            // Scored once per copy, not once per comparison: the scores run regular expressions.
            let scored = groups[index].items.enumerated().map { offset, item in
                (item: item, key: (-VideoQualityHint.rank(name(item) + " " + note(item)), sourceRank(item), -episodes(note(item)), offset))
            }
            groups[index].items = scored.sorted { $0.key < $1.key }.map(\.item)
        }
        return groups
    }

    /// The work a title names: its core, normalized, with a season past the first kept apart (第二季 is another work to
    /// watch); nil when nothing of the name is left.
    static func workKey(_ title: String) -> String? {
        let parsed = SeasonTitles.parse(title)
        let bare = (parsed.core.isEmpty ? title : parsed.core).replacingOccurrences(of: tags, with: " ", options: .regularExpression)
        let stripped = TitleMatch.normalize(bare)
        let core = stripped.isEmpty ? TitleMatch.normalize(title) : stripped
        guard !core.isEmpty else { return nil }
        if let season = parsed.season, season > 1 { return "\(core)#s\(season)" }
        return core
    }

    /// How many episodes a note says the copy has ("更新至160集", "全 40 集", "第12集"); 0 when it doesn't say.
    static func episodes(_ note: String) -> Int {
        guard let match = note.range(of: #"[0-9]{1,5}(?=\s*[集話话期])"#, options: .regularExpression) else { return 0 }
        return Int(note[match]) ?? 0
    }

    /// Notes a copy's title carries outside brackets ("X 4K", "X 国语 1080P"): the picture, the language, being
    /// complete. They tell copies apart, not works.
    private static let tags = #"(?i)(?<![0-9a-z])(4k|2160p?|1080[pi]?|720p?|uhd|fhd|hdr10\+?|hdr|dovi|60fps|h\.?26[45]|hevc)(?![0-9a-z])|杜比视界|杜比視界|高码|高碼|蓝光|藍光|60帧|国语|國語|粤语|粵語|中字|双语|雙語|完结|完結|全集"#

    /// The first plausible four-digit year in a source's year field ("2008", "2008-01-20", "2008年").
    public static func firstYear(_ text: String?) -> Int? {
        guard let text else { return nil }
        var run = 0, value = 0
        for character in text {
            if let digit = character.wholeNumberValue, character.isASCII {
                run += 1; value = value * 10 + digit
                if run == 4 { return (1900...2100).contains(value) ? value : nil }
            } else {
                run = 0; value = 0
            }
        }
        return nil
    }
}

/// What a source's title or note says of the picture: "【4K高码】", "1080P", "蓝光", "HDR". Only a hint (a source can
/// claim anything), used to put the sharper copy of a work first and to label it.
public enum VideoQualityHint {
    private static let tiers: [(rank: Int, label: String, pattern: NSRegularExpression)] = [
        (8, "4K", try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])(4k|2160p?|uhd)(?![0-9a-z])"#)),
        (6, "1080P", try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])(1080[pi]?|fhd)(?![0-9a-z])|蓝光|藍光|原盘|原盤"#)),
        (4, "720P", try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])720p?(?![0-9a-z])"#)),
        (2, "SD", try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])(480p?|360p?)(?![0-9a-z])|标清|標清"#)),
    ]
    private static let hdr = try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])(hdr10\+?|hdr|dv|dovi)(?![0-9a-z])|杜比|dolby\s*vision"#)

    /// Higher is sharper: 8 4K, 6 1080P, 4 720P, 2 SD, 0 unknown; HDR or Dolby Vision adds one.
    public static func rank(_ text: String) -> Int {
        let range = NSRange(text.startIndex..., in: text)
        let tier = tiers.first { $0.pattern.firstMatch(in: text, range: range) != nil }?.rank ?? 0
        return tier + (hdr.firstMatch(in: text, range: range) != nil ? 1 : 0)
    }

    /// "4K", "4K HDR", "1080P", "HDR"; nil when the text says nothing of the picture (or only SD).
    public static func label(_ text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        let tier = tiers.first { $0.pattern.firstMatch(in: text, range: range) != nil }
        let isHDR = hdr.firstMatch(in: text, range: range) != nil
        let words = [tier.flatMap { $0.rank > 2 ? $0.label : nil }, isHDR ? "HDR" : nil].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}

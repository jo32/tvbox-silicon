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
    /// A year in the name ("X.2026", "X（2026）…") stands in for an empty year field. `mergeable` false (a plugin's
    /// setting or button) keeps an item to itself under `id`; a folder is a copy like any other (cloud-drive sources
    /// answer with the shared folder).
    /// `memo` keeps what each title and note came to between calls (`Memo`).
    public static func group<Item>(_ items: [Item], id: (Item) -> String, name: (Item) -> String, year: (Item) -> String?,
                                   note: (Item) -> String = { _ in "" }, mergeable: (Item) -> Bool = { _ in true },
                                   sourceRank: (Item) -> Int = { _ in 0 }, memo: Memo? = nil) -> [Group<Item>] {
        memo?.trim()
        func work(_ title: String) -> String? {
            if let known = memo?.works[title] { return known }
            let found = workKey(title)
            memo?.works[title] = .some(found)
            return found
        }
        func setOffYear(_ title: String) -> Int? {
            if let known = memo?.years[title] { return known }
            let found = titleYear(title)
            memo?.years[title] = .some(found)
            return found
        }
        func score(_ name: String, _ note: String) -> (quality: Int, episodes: Int) {
            let key = name + "\u{1}" + note
            if let known = memo?.scores[key] { return known }
            let found = (quality: VideoQualityHint.rank(name + " " + note), episodes: episodes(note))
            memo?.scores[key] = found
            return found
        }
        var groups: [Group<Item>] = []
        var buckets: [String: [Int]] = [:]
        for item in items {
            let title = name(item)
            let key = mergeable(item) ? work(title) : nil
            guard let key else {
                groups.append(Group(id: "item:" + id(item), items: [item]))
                continue
            }
            let found = firstYear(year(item)) ?? setOffYear(title)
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
                let points = score(name(item), note(item))
                return (item: item, key: (-points.quality, sourceRank(item), -points.episodes, offset))
            }
            groups[index].items = scored.sorted { $0.key < $1.key }.map(\.item)
        }
        return groups
    }

    /// What `group` worked out of each title and note, kept between calls: a search's results only grow as its
    /// sources answer, and the page grouped every one of them again for each answer, running the same regular
    /// expressions over the same titles (some 30 ms for 1,200 results on a Mac, #3993). With a memo only the new
    /// titles are read. For one caller at a time (the search page keeps one).
    public final class Memo {
        fileprivate var works: [String: String?] = [:]
        fileprivate var years: [String: Int?] = [:]
        fileprivate var scores: [String: (quality: Int, episodes: Int)] = [:]
        public init() {}
        /// Searches come and go; what a long session of them collected is let go now and then.
        fileprivate func trim() {
            if works.count + years.count + scores.count > 60_000 { works = [:]; years = [:]; scores = [:] }
        }
    }

    /// Whether a title is exactly what was searched for, for exact-match search: the same work key as the
    /// keyword, once both are normalized as grouping normalizes them (bracketed notes, case, width, script and
    /// punctuation set aside, a set-off year and quality/language tags dropped). A season past the first on
    /// either side still counts — searching the work's name finds its seasons, and searching one season finds
    /// the work. An alias or another language's name is not exact, however right the copy is.
    public static func isExact(title: String, keyword: String) -> Bool {
        func core(_ text: String) -> String? {
            guard let key = workKey(text) else { return nil }
            return key.split(separator: "#", maxSplits: 1).first.map(String.init)
        }
        guard let wanted = core(keyword), let found = core(title) else { return false }
        // A bare season number ("喜人奇妙夜3") is a season too, on either side (#6510).
        if TitleMatch.withoutBareSeasonNumber(found) == TitleMatch.withoutBareSeasonNumber(wanted) { return true }
        // A code that names the work itself (#6693): searching "sivr-059" found nothing exact, though every
        // copy was titled "SIVR-059 【VR】…" — case was never the problem (normalizing folds it), the words
        // after the code were. The code is the work's identifier, so a title whose first token is exactly
        // that code is the work searched for; a longer or shorter code ("SIVR-0599", "SIVR-06") is not.
        guard isCode(wanted) else { return false }
        return firstToken(title) == wanted
    }

    /// A work code, normalized: at least two letters then at least two digits, nothing else ("sivr059").
    private static func isCode(_ normalized: String) -> Bool {
        let letters = normalized.prefix { $0.isASCII && $0.isLetter }
        let digits = normalized.dropFirst(letters.count)
        return letters.count >= 2 && digits.count >= 2 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A title's first token, normalized, past any bracketed note it opens with ("【VR】SIVR-059 …").
    private static func firstToken(_ title: String) -> String {
        var rest = Substring(title.trimmingCharacters(in: .whitespaces))
        while let open = rest.first, "【[（(".contains(open),
              let close = rest.firstIndex(where: { "】]）)".contains($0) }) {
            rest = rest[rest.index(after: close)...].drop { $0.isWhitespace }
        }
        let token = rest.prefix { !$0.isWhitespace && !"【[（(】]）)".contains($0) }
        return TitleMatch.normalize(String(token))
    }

    /// The work a title names: its core, normalized, with a season past the first kept apart (第二季 is another work to
    /// watch); nil when nothing of the name is left.
    static func workKey(_ title: String) -> String? {
        let whole = SeasonTitles.parse(title)
        // Cloud-drive and forum titles run on past the year ("X (2026)【电影】主演…导演…"): the work is what comes
        // before it. The season can sit on either side, so it's read from the whole title.
        let named = beforeYear(title).map(SeasonTitles.parse) ?? whole
        let bare = (named.core.isEmpty ? title : named.core).replacingOccurrences(of: tags, with: " ", options: .regularExpression)
        let stripped = TitleMatch.normalize(bare)
        let core = stripped.isEmpty ? TitleMatch.normalize(title) : stripped
        guard !core.isEmpty else { return nil }
        if let season = whole.season ?? named.season, season > 1 { return "\(core)#s\(season)" }
        return core
    }

    /// A year set off after the name: "X.2026", "X 2026", "X (2026)", "X（2026）", "X【2026】". Never at the very start
    /// ("2046" and "1917" are names).
    private static let setOffYear = #"[\s._\-]*(?:[（(\[【]\s*(?:19|20)[0-9]{2}\s*[）)\]】]|[\s._](?:19|20)[0-9]{2}(?![0-9]))"#

    /// The name before a set-off year; nil when the title has none, or nothing comes before it.
    static func beforeYear(_ title: String) -> String? {
        guard let match = title.range(of: setOffYear, options: .regularExpression), match.lowerBound > title.startIndex else { return nil }
        let name = title[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// The set-off year a title carries, for sources that leave the year field empty.
    public static func titleYear(_ title: String) -> Int? {
        guard let match = title.range(of: setOffYear, options: .regularExpression), match.lowerBound > title.startIndex else { return nil }
        return firstYear(String(title[match]))
    }

    /// How many episodes a note says the copy has ("更新至160集", "全 40 集", "第12集"); 0 when it doesn't say.
    static func episodes(_ note: String) -> Int {
        guard let match = note.range(of: #"[0-9]{1,5}(?=\s*[集話话期])"#, options: .regularExpression) else { return 0 }
        return Int(note[match]) ?? 0
    }

    /// Notes a copy's title carries outside brackets ("X 4K", "X 国语 1080P"): the picture, the language, being
    /// complete. They tell copies apart, not works.
    private static let tags = #"(?i)(?<![0-9a-z])(4k|2160p?|1080[pi]?|720p?|uhd|fhd|hdr10\+?|hdr|dovi|60fps|h\.?26[45]|hevc)(?![0-9a-z])|杜比视界|杜比視界|高码|高碼|蓝光|藍光|60帧|国语|國語|粤语|粵語|中字|双语|雙語|完结|完結|全集|臻彩版?|高清版|超清版|高清|超清"#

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
        (6, "1080P", try! NSRegularExpression(pattern: #"(?i)(?<![0-9a-z])(1080[pi]?|fhd|bd(rip)?|blu-?ray)(?![0-9a-z])|蓝光|藍光|原盘|原盤"#)),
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

    /// The tier Search's Quality sort (#2841, #2181) puts a result in: 3 for 4K, 2160P, UHD, HDR or Dolby Vision; 2 for
    /// 1080P, 蓝光 or BD; 1 for 720P; 0 for the rest (SD or nothing said).
    public static func tier(_ text: String) -> Int {
        let rank = rank(text)
        // HDR or Dolby Vision ranks with 4K whatever resolution goes with it (odd ranks carry it).
        if rank >= 8 || rank % 2 == 1 { return 3 }
        return rank >= 6 ? 2 : rank >= 4 ? 1 : 0
    }

    /// `items` sharpest first by `tier`, for Search's Quality sort. Only words the results already carry are read
    /// (their titles and notes, then their sources' names): nothing is asked of any site. A result whose own title or
    /// note names the picture leads one whose source's name merely claims it; otherwise the order is kept, so later
    /// answers land at the end of their tier.
    /// `tier` stands in for `tier(_:)`, so a caller can keep what each text came to between calls.
    public static func sorted<Item>(_ items: [Item], titles: (Item) -> [String], sources: (Item) -> [String],
                                    tier: (String) -> Int = tier) -> [Item] {
        let keyed = items.enumerated().map { offset, item in
            let own = titles(item).map(tier).max() ?? 0
            let claimed = sources(item).map(tier).max() ?? 0
            return (item: item, key: (-max(own, claimed), -own, offset))
        }
        return keyed.sorted { $0.key < $1.key }.map(\.item)
    }

    /// The file size a copy's title or note names ("[4.20GB]", "850MB"), in bytes; nil when it names none.
    /// Drive sources write it in the name, which is how a viewer tells a full copy from a squeezed one (#5707).
    public static func sizeBytes(_ text: String) -> Int64? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = sizePattern.firstMatch(in: text, range: range),
              let amount = Double((text as NSString).substring(with: match.range(at: 1))) else { return nil }
        let scale: Double = switch (text as NSString).substring(with: match.range(at: 2)).lowercased() {
        case "tb": 1_099_511_627_776
        case "gb": 1_073_741_824
        case "mb": 1_048_576
        default: 1_024
        }
        let bytes = amount * scale
        return bytes > 0 && bytes < 1e18 ? Int64(bytes) : nil
    }
    private static let sizePattern = try! NSRegularExpression(pattern: #"(?i)([0-9]+(?:\.[0-9]+)?)\s*(tb|gb|mb|kb)(?![a-z])"#)

    /// `items` by the size their words name, largest first; the ones that name none come last, and equals keep their order.
    public static func largestFirst<Item>(_ items: [Item], text: (Item) -> String) -> [Item] {
        items.enumerated().map { (item: $1, size: sizeBytes(text($1)) ?? 0, offset: $0) }
            .sorted { $0.size != $1.size ? $0.size > $1.size : $0.offset < $1.offset }.map(\.item)
    }

    /// The picture's or the whole file's bitrate a copy's title or note names ("25Mbps", "码率 8.5M"), in bits a second;
    /// nil when it names none. A sound track's own ("AAC 320kbps", "音频码率 640K", "1509kbps DTS") says nothing of the
    /// picture, and neither does a bare rate too low to be one.
    public static func bitrate(_ text: String) -> Double? {
        let whole = text as NSString
        for pattern in bitratePatterns {
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                guard let amount = Double(whole.substring(with: match.range(at: 1))) else { continue }
                let inKilobits = whole.substring(with: match.range(at: 2)).lowercased().hasPrefix("k")
                let rate = amount * (inKilobits ? 1_000 : 1_000_000)
                let before = whole.substring(to: match.range.location), after = whole.substring(from: NSMaxRange(match.range))
                guard rate >= 500_000, before.range(of: soundBefore, options: .regularExpression) == nil,
                      // In megabits the codec that follows starts the next thing the name says ("25Mbps DDP5.1").
                      !inKilobits || after.range(of: soundAfter, options: .regularExpression) == nil else { continue }
                return rate
            }
        }
        return nil
    }
    private static let sound = #"(?:aac|e-?ac-?3|ac-?3|dd[p+]?|dts(?:-?(?:hd|x))?(?:[ .-]?ma)?|true-?hd|atmos|flac|opus|mp3|l?pcm|audio|音频|音頻|音轨|音軌|伴音)"#
    /// With its channels or the word itself after it, as in "DDP5.1 768kbps" and "Audio bitrate: 768kbps".
    private static let soundBefore = "(?i)" + sound + #"[ ._:：@-]*(?:[1-9]\.[0-9])?[ ._:：@-]*(?:bit[ -]?rate|码率|碼率|比特率)?[ ._:：@-]*$"#
    private static let soundAfter = #"(?i)^[ ._@-]*"# + sound + #"(?![a-z])"#
    private static let bitratePatterns = [#"(?i)([0-9]+(?:\.[0-9]+)?)\s*([km]bps)(?![a-z])"#, #"(?i)(?:码率|碼率|比特率)\s*[:：]?\s*([0-9]+(?:\.[0-9]+)?)\s*([km])"#]
        .map { try! NSRegularExpression(pattern: $0) }

    /// `items` by the bitrate their words name, highest first; the ones that name none follow, largest file first (#5707).
    public static func highestBitrateFirst<Item>(_ items: [Item], text: (Item) -> String) -> [Item] {
        largestFirst(items, text: text).enumerated().map { (item: $1, rate: bitrate(text($1)) ?? 0, offset: $0) }
            .sorted { $0.rate != $1.rate ? $0.rate > $1.rate : $0.offset < $1.offset }.map(\.item)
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

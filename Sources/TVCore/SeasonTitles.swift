import Foundation

/// A series' other seasons on the same source (#1066). Sources list each season as a title of its own ("X 第二季",
/// "X Season 2", short dramas "X第十六季"), so a page finds them with one search of the title without its season,
/// made only when someone asks for them.
public enum SeasonTitles {
    /// One season found on the source, and the video that plays it.
    public struct Found: Identifiable, Hashable, Sendable {
        public let season: Int
        public let video: Video
        public var id: Int { season }
    }

    /// The season in a title: 第二季, 第2季, 第二部, Season 2, S2 (at the end). The number is the first group.
    private static let patterns: [NSRegularExpression] = [
        #"第\s*([0-9]{1,3}|[一二两三四五六七八九十]{1,3})\s*[季部]"#,
        #"(?i)season\s*([0-9]{1,3})"#,
        #"(?i)(?<![a-z0-9])s([0-9]{1,2})$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The title without its season and without bracketed notes (`[国语]`, `【4K】`), and the season it names (nil
    /// when it names none).
    public static func parse(_ title: String) -> (core: String, season: Int?) {
        var core = title
        var season: Int?
        if let (range, number) = seasonMatch(in: title) {
            season = number
            core.removeSubrange(range)
        }
        core = core.replacingOccurrences(of: #"[\[【(（][^\]】)）]*[\]】)）]"#, with: " ", options: .regularExpression)
        core = core.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        core = core.trimmingCharacters(in: CharacterSet(charactersIn: " -_·:：,，.。|/"))
        return (core, season)
    }

    /// Whether switching from one line to another changes season: both lines name different seasons (#5715).
    /// Lines naming no season (4K线) never count, so ordinary lines are unchanged.
    public static func isSeasonChange(from: String, to: String) -> Bool {
        guard let fromSeason = parse(from).season, let toSeason = parse(to).season else { return false }
        return fromSeason != toSeason
    }

    /// What to search the source for: the title without its season.
    public static func query(for title: String) -> String { parse(title).core }

    /// Another season's title, written the way this one writes its season: "X第十六季" → "X第十七季",
    /// "X 第2季" → "X 第3季", "X S2" → "X S3". Nil when the title names no season.
    public static func renamed(_ title: String, season: Int) -> String? {
        guard season > 0 else { return nil }
        for pattern in patterns {
            let range = NSRange(title.startIndex..., in: title)
            guard let match = pattern.firstMatch(in: title, range: range), let digits = Range(match.range(at: 1), in: title) else { continue }
            let written = title[digits].allSatisfy(\.isNumber) && title[digits].allSatisfy(\.isASCII) ? String(season) : chinese(season)
            guard let written else { return nil }
            var renamed = title
            renamed.replaceSubrange(digits, with: written)
            return renamed
        }
        return nil
    }

    /// A title as shown while `line` is chosen: one video can hold every season as lines ("持械入宋：第二季" with a
    /// 第3季 line), and its name still says the season it was opened under (#9058, #9360). When the line names another
    /// season, the title is written for that one, the way it writes its own; otherwise it stays as it is.
    public static func title(_ title: String, following line: String) -> String {
        guard let lineSeason = parse(line).season, let own = parse(title).season, lineSeason != own else { return title }
        return renamed(title, season: lineSeason) ?? title
    }
    /// The same where all of the video's lines are known: they count as its seasons only when one is the title's own.
    /// Others are something else (servers S1, S2).
    public static func title(_ title: String, following line: String, among lines: [String]) -> String {
        guard let own = parse(title).season, lines.contains(where: { parse($0).season == own }) else { return title }
        return Self.title(title, following: line)
    }

    /// The seasons among a source's answer to `query(for:)`: titles that are this one without their season, one per
    /// season, in order. A title naming no season counts as the first. This video is always among them, in its own
    /// season's place.
    public static func seasons(of video: Video, among results: [Video]) -> [Found] {
        let own = parse(video.name)
        let core = TitleMatch.normalize(own.core)
        var bySeason: [Int: Video] = [own.season ?? 1: video]
        guard !core.isEmpty else { return [Found(season: own.season ?? 1, video: video)] }
        for result in results where result.id != video.id {
            let parsed = parse(result.name)
            guard TitleMatch.normalize(parsed.core) == core else { continue }
            let season = parsed.season ?? 1
            if bySeason[season] == nil { bySeason[season] = result }
        }
        return bySeason.keys.sorted().map { Found(season: $0, video: bySeason[$0]!) }
    }

    /// Finds the seasons of `video` on its source (#1066, #7743): one search of the title without its season; when
    /// that answer lacks the next season, one more search by that season's own name; and each season below the
    /// highest found that the answers skipped, three at a time (#1627). `search` runs one source search for the text
    /// and returns its videos, so the title page, the player's 选集 and the tests share the same discovery. The
    /// result always includes `video` in its own season's place; throws when the first search fails or the work is
    /// cancelled.
    public static func discover(for video: Video,
                                search: @escaping @Sendable (String) async throws -> [Video]) async throws -> [Found] {
        let own = parse(video.name)
        var results = try await search(own.core)
        try Task.checkCancellation()
        var seasons = SeasonTitles.seasons(of: video, among: results)
        let next = (own.season ?? 1) + 1
        if !seasons.contains(where: { $0.season == next }),
           let query = own.season == nil ? own.core + "第二季" : renamed(video.name, season: next),
           let more = try? await search(query) {
            results += more
            seasons = SeasonTitles.seasons(of: video, among: results)
        }
        // A source answering with only its first few seasons skips those between them and this one (#1627):
        // each missing season is looked up by its own name, three at a time.
        let queries = gaps(in: seasons).compactMap { renamed(video.name, season: $0) }
        if !queries.isEmpty, !Task.isCancelled {
            results += await withTaskGroup(of: [Video].self) { group in
                var pending = queries.makeIterator()
                var found: [Video] = []
                for _ in 0..<3 {
                    if let query = pending.next() { group.addTask { (try? await search(query)) ?? [] } }
                }
                while let videos = await group.next() {
                    found += videos
                    if let query = pending.next() { group.addTask { (try? await search(query)) ?? [] } }
                }
                return found
            }
            seasons = SeasonTitles.seasons(of: video, among: results)
        }
        try Task.checkCancellation()
        return seasons
    }

    /// The seasons below the highest one found that the answers left out (#1627): a source answering the title's
    /// search with only its first few seasons lists 1–4 and then this one and the next, skipping those between.
    /// Lowest first, at most `limit`.
    public static func gaps(in seasons: [Found], limit: Int = 20) -> [Int] {
        let have = Set(seasons.map(\.season))
        guard let top = have.max(), top > 1 else { return [] }
        return Array((1..<top).filter { !have.contains($0) }.prefix(limit))
    }

    private static func seasonMatch(in title: String) -> (Range<String.Index>, Int)? {
        for pattern in patterns {
            let range = NSRange(title.startIndex..., in: title)
            guard let match = pattern.firstMatch(in: title, range: range), let whole = Range(match.range, in: title),
                  let digits = Range(match.range(at: 1), in: title) else { continue }
            let text = String(title[digits])
            guard let number = Int(text) ?? number(chinese: text), number > 0 else { continue }
            return (whole, number)
        }
        return nil
    }

    private static let units: [Character: Int] = ["一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]

    /// 一 to 九十九: 十六 is 16, 二十 is 20, 二十三 is 23.
    static func number(chinese text: String) -> Int? {
        let characters = Array(text)
        if let ten = characters.firstIndex(of: "十") {
            guard characters.filter({ $0 == "十" }).count == 1 else { return nil }
            let tens = ten == 0 ? 1 : (ten == 1 ? units[characters[0]] : nil)
            guard let tens else { return nil }
            let rest = characters[(ten + 1)...]
            guard rest.count <= 1 else { return nil }
            let ones = rest.first.map { units[$0] } ?? 0
            guard let ones else { return nil }
            return tens * 10 + ones
        }
        guard characters.count == 1 else { return nil }
        return units[characters[0]]
    }

    /// 1 to 99 in Chinese numerals, as season names write them: 十, 十六, 二十, 二十三.
    static func chinese(_ number: Int) -> String? {
        let digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
        switch number {
        case 1...9: return digits[number]
        case 10...19: return "十" + digits[number - 10]
        case 20...99: return digits[number / 10] + "十" + digits[number % 10]
        default: return nil
        }
    }
}

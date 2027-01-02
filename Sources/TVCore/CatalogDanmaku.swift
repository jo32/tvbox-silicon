import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct CatalogDanmakuComment: Sendable, Hashable, Codable {
    public enum Mode: Int, Sendable, Codable { case scroll = 1, bottom = 4, top = 5 }
    public let time: Double
    public let mode: Mode
    public let color: UInt32
    public let text: String

    public init?(time: Double, mode: Int, color: UInt32, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard time.isFinite, (0...604_800).contains(time), let mode = Mode(rawValue: mode), !text.isEmpty else { return nil }
        self.time = time; self.mode = mode; self.color = color & 0xffffff
        self.text = String(text.replacingOccurrences(of: "\n", with: " ").prefix(120))
    }
}

public enum CatalogDanmakuParser {
    /// A busy episode's file can run past 8 MB and was refused outright (#4209: 9.4 MB, 93,000 comments). What comes
    /// back is still thinned to `maximumComments` by `spread`, but the parse itself grows with the file (about 87 MB
    /// for that one, 250 MB for 30 MB), so the cap stays at twice the old one rather than open-ended.
    public static let maximumBytes = 16 * 1024 * 1024
    public static let maximumComments = 30_000
    /// The stretch of the video that `spread` gives an equal share of the comments.
    static let spreadSeconds = 5.0

    /// Dandanplay v2 JSON: p = time,mode,color,user. Bilibili-style XML uses
    /// time,mode,size,color,... instead; these two layouts must not be confused.
    public static func parse(_ data: Data) throws -> [CatalogDanmakuComment] {
        guard data.count <= maximumBytes else { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
        if data.first(where: { ![9, 10, 13, 32].contains($0) }) == 60 {
            let reader = DanmakuXMLReader()
            return try reader.read(data)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["success"] as? Bool != false, root["comments"] != nil || root["danmuku"] != nil else {
            throw TVError.unsupported(L10n.text("The service did not return a supported danmaku list."))
        }
        // dmku (code 23): time,"right"|"top"|"bottom",color,size,text. danmu.zxz.ee (code 200): time,mode,color,text,sent.
        let code = (root["code"] as? NSNumber)?.intValue
        if let rows = root["danmuku"] as? [[Any]], code == 23 || code == 200 {
            var seen = Set<CatalogDanmakuComment>()
            return spread(rows.compactMap { row in
                guard row.count >= 5, let time = row[0] as? NSNumber else { return nil }
                let mode: Int, text: String
                if code == 23 {
                    guard let value = row[4] as? String else { return nil }
                    let direction = row[1] as? String ?? "right"
                    mode = direction == "top" ? 5 : direction == "bottom" ? 4 : 1; text = value
                } else {
                    // Its first row announces the count ("有475条弹幕正在赶来…"); it isn't a comment.
                    guard let value = row[3] as? String, let number = row[1] as? NSNumber, !value.contains("条弹幕正在赶来") else { return nil }
                    // It sends 0 for scrolling comments now (it was 1): read as an unknown mode, every comment was
                    // dropped and official-page danmaku vanished (#3839, #3841).
                    mode = number.intValue == 0 ? 1 : number.intValue; text = value
                }
                var colorText = (row[2] as? String ?? "").replacingOccurrences(of: "#", with: "")
                if colorText.count == 3 { colorText = colorText.map { "\($0)\($0)" }.joined() }
                let color = UInt32(colorText, radix: 16) ?? 0xffffff
                guard let comment = CatalogDanmakuComment(time: time.doubleValue, mode: mode, color: color, text: text), seen.insert(comment).inserted else { return nil }
                return comment
            })
        }
        guard let rows = root["comments"] as? [[String: Any]] else {
            throw TVError.unsupported(L10n.text("The service did not return a supported danmaku list."))
        }
        var seen = Set<CatalogDanmakuComment>()
        return spread(rows.compactMap { row -> CatalogDanmakuComment? in
            guard let p = row["p"] as? String, let text = row["m"] as? String else { return nil }
            let fields = p.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3, let time = Double(fields[0]), let mode = Int(fields[1]), let color = UInt32(fields[2]),
                  let comment = CatalogDanmakuComment(time: time, mode: mode, color: color, text: text), seen.insert(comment).inserted else { return nil }
            return comment
        })
    }

    /// At most `maximumComments`, in time order and spread over the whole video. Services list comments in the order
    /// they were posted or played, so cutting the list at the limit dropped everything after it, and the end of a busy
    /// episode had no comments (#1061). Each `spreadSeconds` stretch gets the same largest share that keeps the total
    /// within the limit: quiet stretches keep all of theirs, and the busiest are thinned evenly within the stretch.
    static func spread(_ comments: [CatalogDanmakuComment]) -> [CatalogDanmakuComment] {
        let sorted = comments.sorted { $0.time < $1.time }
        guard sorted.count > maximumComments else { return sorted }
        var stretches: [ArraySlice<CatalogDanmakuComment>] = []
        var start = 0
        for index in 1...sorted.count where index == sorted.count
            || Int(sorted[index].time / spreadSeconds) != Int(sorted[start].time / spreadSeconds) {
            stretches.append(sorted[start..<index])
            start = index
        }
        var share = 0, most = stretches.map(\.count).max() ?? 0
        while share < most {
            let middle = (share + most + 1) / 2
            if stretches.reduce(0, { $0 + min($1.count, middle) }) <= maximumComments { share = middle } else { most = middle - 1 }
        }
        // More stretches than the limit (a list over days, which no video has): every nth comment instead.
        guard share > 0 else { return (0..<maximumComments).map { sorted[$0 * sorted.count / maximumComments] } }
        return stretches.flatMap { stretch -> [CatalogDanmakuComment] in
            guard stretch.count > share else { return Array(stretch) }
            return (0..<share).map { stretch[stretch.startIndex + $0 * stretch.count / share] }
        }
    }
}

private final class DanmakuXMLReader: NSObject, XMLParserDelegate {
    private var comments: [CatalogDanmakuComment] = []
    private var attributes: String?
    private var text = ""
    private var rootIsValid = false
    func read(_ data: Data) throws -> [CatalogDanmakuComment] {
        // Local files need no DTD/entity expansion or external network access.
        guard !String(decoding: data, as: UTF8.self).uppercased().contains("<!DOCTYPE") else { throw TVError.unsupported(L10n.text("The service did not return a supported danmaku list.")) }
        let parser = XMLParser(data: data)
        parser.delegate = self; parser.shouldResolveExternalEntities = false
        let valid = parser.parse()
        guard rootIsValid, valid else { throw TVError.unsupported(L10n.text("The service did not return a supported danmaku list.")) }
        return CatalogDanmakuParser.spread(Array(Set(comments)))
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes fields: [String: String]) {
        if name == "i" { rootIsValid = true }
        if name == "d" { attributes = fields["p"]; text = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if attributes != nil, text.count < 512 { text += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "d", let p = attributes else { return }
        attributes = nil
        let fields = p.split(separator: ",", omittingEmptySubsequences: false)
        if let time = fields.first.flatMap({ Double($0) }), fields.count >= 3, let mode = Int(fields[1]), let color = Self.color(fields),
           let comment = CatalogDanmakuComment(time: time, mode: mode, color: color, text: text) { comments.append(comment) }
    }
    /// Bilibili's own lines are time,mode,size,color and four more. Some CatPawOpen bundles write their danmu_api's JSON
    /// fields into the XML as they are, time,mode,color,[source]: with the source read as the color, every comment was
    /// dropped (#8803). A line that short whose third field is no text size has its color there.
    private static func color(_ fields: [Substring]) -> UInt32? {
        if fields.count > 4 { return UInt32(fields[3]) }
        guard let third = UInt32(fields[2]) else { return nil }
        if fields.count == 4, third <= 100, let color = UInt32(fields[3]) { return color }
        return third
    }
}

public struct CatalogDanmakuAnime: Identifiable, Sendable, Hashable {
    /// The service's catalog ID, not the platform-native bangumi ID.
    public let id: String
    public let title: String
    public let type: String
    public let source: String
    public let year: String?
    public let typeCode: String?
    public let bangumiID: String?
    public var provider: DanmakuProvider { DanmakuProvider(source: source) }
    public var sourceTitle: String { provider == .automatic ? source : provider.title }

    public init(id: String, title: String, type: String = "", source: String = "", year: String? = nil,
                typeCode: String? = nil, bangumiID: String? = nil) {
        let metadata = CatalogDanmakuMatcher.titleMetadata(title)
        self.id = id; self.title = title; self.type = type.isEmpty ? metadata.type ?? "" : type
        self.source = source.isEmpty ? metadata.source ?? "" : source
        // Badge text such as "VIP" can arrive in the year slot; only a real year counts.
            self.year = year.flatMap(CatalogDanmakuMatcher.parseYear) ?? metadata.year; self.typeCode = typeCode; self.bangumiID = bangumiID
    }
}

public struct CatalogDanmakuEpisode: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let episodeNumber: Int?
    public let source: String
    public let url: URL?
    public var provider: DanmakuProvider { DanmakuProvider(source: source) }
    public var sourceTitle: String { provider == .automatic ? source : provider.title }

    public init(id: String, title: String, episodeNumber: Int? = nil, source: String = "", url: URL? = nil) {
        self.id = id; self.title = title
        self.episodeNumber = episodeNumber.flatMap { (1...9999).contains($0) ? $0 : nil } ?? CatalogDanmakuMatcher.explicitEpisodeNumber(title)
        self.source = source.isEmpty ? CatalogDanmakuMatcher.episodeSource(title: title, url: url) : source
        self.url = url
    }
}

/// How automatic danmaku lookup compares a requested title with catalog titles.
/// `smart` ranks by edit distance; `precise` requires a strict Dice coefficient.
public enum DanmakuTitleMatchingMode: String, CaseIterable, Identifiable, Sendable {
    case smart
    case precise

    public var id: String { rawValue }
}

/// Prefer no track to a wrong one: exact titles win, otherwise a clear fuzzy winner.
public enum CatalogDanmakuMatcher {
    /// A movie's single episode carries one of these names (`episode(name:seriesTitle:in:)`, `DanmakuMapping.track`);
    /// both places must use the same list, or a saved mapping misses the episode it was made for.
    static let movieTitles = ["正片", "电影", "電影", "剧场版", "劇場版", "hd", "hd中字", "hd国语", "1080p", "720p", "蓝光", "藍光", "完整版", "fullmovie",
        "高清", "超清", "标清", "原画", "播放"]

    public static func anime(title: String, year: String? = nil, source: DanmakuProvider = .automatic,
                             matchingMode: DanmakuTitleMatchingMode = .smart,
                             in results: [CatalogDanmakuAnime]) -> CatalogDanmakuAnime? {
        let matches = animeCandidates(title: title, year: year, source: source, matchingMode: matchingMode, in: results)
        return matches.count == 1 ? matches.first : nil
    }

    /// Exact work/season matches with a conservative spelling fallback. Multiple platforms are kept separate by the resolver; duplicate
    /// editions within one platform remain ambiguous. Unknown aggregators can expose a requested platform.
    ///
    /// A source may end a title with its year ("新聊斋2026") where the catalogs list the work without it, so when the title
    /// as written finds nothing it is matched without the year too, and only with a work the catalog dates to that year.
    static func animeCandidates(title: String, year: String?, source: DanmakuProvider,
                                matchingMode: DanmakuTitleMatchingMode = .smart,
                                in results: [CatalogDanmakuAnime]) -> [CatalogDanmakuAnime] {
        let found = candidatesAsNamed(title: title, year: year, source: source, matchingMode: matchingMode, in: results)
        guard found.isEmpty, let dated = trailingYear(title), (year.flatMap(parseYear) ?? dated.year) == dated.year else { return found }
        return candidatesAsNamed(title: dated.title, year: dated.year, source: source, matchingMode: matchingMode,
                                 in: results.filter { $0.year == dated.year })
    }

    /// A title that ends in a year ("新聊斋2026", "新聊斋（2026）"), apart from it, or nil. The year can be the title's own
    /// ("请回答1988"), so the title is always tried whole first.
    static func trailingYear(_ title: String) -> (title: String, year: String)? {
        let text = withoutReleaseNotes(title)
        guard let range = text.range(of: #"(?<![0-9])(?:[（(]\s*(?:19|20)[0-9]{2}\s*[）)]|(?:19|20)[0-9]{2})$"#, options: .regularExpression) else { return nil }
        let base = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized(base).isEmpty else { return nil }
        return (base, String(text[range].filter { $0.isASCII && $0.isNumber }))
    }

    /// What the search field starts with: the title without the year its source put after it ("新聊斋2026"), which the
    /// services' own search finds nothing for (#10416). A year that isn't the work's ("请回答1988") is part of the title.
    public static func searchTitle(_ title: String, year: String?, now: Date = Date()) -> String {
        let post = postTitle(title)
        if post.year != nil { return post.title }
        let text = withoutReleaseNotes(post.title)
        guard let split = trailingYear(text), let number = Int(split.year) else { return text }
        if let year, !year.isEmpty { return year.contains(split.year) ? split.title : text }
        let current = Calendar(identifier: .gregorian).component(.year, from: now)
        return (current - 1...current + 1).contains(number) ? split.title : text
    }

    private static func candidatesAsNamed(title: String, year: String?, source: DanmakuProvider, matchingMode: DanmakuTitleMatchingMode,
                                          in results: [CatalogDanmakuAnime]) -> [CatalogDanmakuAnime] {
        let metadata = titleMetadata(title), key = canonicalTitle(metadata.title) , requestedSeason = SeasonTitles.parse(metadata.title).season, work = workKey(metadata.title)
        guard !key.isEmpty else { return [] }
        let requestedYear = year.flatMap(parseYear) ?? metadata.year
        if let year = year.flatMap(parseYear), let titledYear = metadata.year, year != titledYear { return [] }
        var seen = Set<String>()
        let eligible = results.filter { anime in
            let candidate = titleMetadata(anime.title)
            guard source == .automatic || anime.provider == source || anime.provider == .automatic,
                  anime.year == nil || candidate.year == nil || anime.year == candidate.year,
                  requestedYear == nil || anime.year == nil || anime.year == requestedYear else { return false }
            return seen.insert(anime.source + "|" + anime.id + "|" + canonicalTitle(candidate.title) + "|" + (anime.year ?? "")).inserted
        }
        // Keep every exact edition so the caller can preserve ambiguity. Similarity is a fallback for minor title
        // differences only, ranked independently within each source so matching catalogs do not compete.
        let exact = uniqueEntries(eligible.filter { canonicalTitle(titleMetadata($0.title).title) == key })
         let found = eligible.filter { sameWork(workKey(titleMetadata($0.title).title), work) }
        let matches: [CatalogDanmakuAnime]
        if !exact.isEmpty {
          let spelled = exact.filter { normalized(titleMetadata($0.title).title) == normalized(metadata.title) }
            matches = spelled.isEmpty ? exact : spelled
        } else if !found.isEmpty {
              matches = uniqueEntries(found)
        } else {
            let threshold = matchingMode == .precise ? 0.90 : 0.82
            let bySource = Dictionary(grouping: eligible, by: \.source)
            matches = bySource.keys.sorted().compactMap { catalog in
                let ranked = uniqueRanked((bySource[catalog] ?? []).compactMap { anime -> (CatalogDanmakuAnime, Double)? in
                    let candidate = titleMetadata(anime.title)
                    // Only the first season may be named on one side alone; later seasons must agree.
                    guard seasonsCompatible(requestedSeason, SeasonTitles.parse(candidate.title).season) else { return nil }
                    // Numeric sequel markers are significant even when they are not season markers.
                    guard numericTitleSignature(candidate.title) == numericTitleSignature(metadata.title) else { return nil }
                    return (anime, titleSimilarity(key, canonicalTitle(candidate.title), matchingMode))
                }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.id < $1.0.id })
                guard let best = ranked.first, best.1 >= threshold,
                      ranked.dropFirst().first.map({ best.1 - $0.1 >= 0.08 }) ?? true else { return nil }
                if requestedYear == nil, Set(ranked.filter { $0.1 >= threshold }.map { $0.0.year }).count > 1 { return nil }
                return best.0
            }
        }
        if requestedYear == nil, Set(matches.compactMap(\.year)).count > 1 { return [] }
        // A known exact year is stronger than an undated duplicate, but only for that platform.
        return matches.filter { anime in
            requestedYear == nil || anime.year != nil || !matches.contains { $0.source == anime.source && $0.year == requestedYear }
        }
    }

    /// Normalized character edit similarity, bounded to titles long enough for a one-character typo to be useful.
    /// This deliberately handles spelling differences, not translated aliases or semantic similarity.
    /// Catalogs name the first season both ways, so "第一季" and no season marker
    /// canonicalize to the same title. Later seasons keep their marker.
    private static func canonicalTitle(_ title: String) -> String {
        let parsed = SeasonTitles.parse(title)
        return normalized(parsed.season == 1 ? parsed.core : title)
    }

    private static func seasonsCompatible(_ requested: Int?, _ candidate: Int?) -> Bool {
        requested == candidate || (requested == nil && candidate == 1) || (requested == 1 && candidate == nil)
    }

    /// Collapse duplicate rows for one catalog entry, keeping rows whose years
    /// disagree so the ambiguity checks above can still reject them.
    private static func uniqueEntries(_ animes: [CatalogDanmakuAnime]) -> [CatalogDanmakuAnime] {
        var seen = Set<String>()
        return animes.filter { anime in seen.insert(anime.source + "|" + anime.id + "|" + (anime.year ?? "")).inserted }
    }

    /// Ranked rows are sorted best first, so the first row per entry is its best.
    private static func uniqueRanked(_ ranked: [(CatalogDanmakuAnime, Double)]) -> [(CatalogDanmakuAnime, Double)] {
        var seen = Set<String>()
        return ranked.filter { entry in seen.insert(entry.0.source + "|" + entry.0.id + "|" + (entry.0.year ?? "")).inserted }
    }

    private static func titleSimilarity(_ left: String, _ right: String, _ mode: DanmakuTitleMatchingMode) -> Double {
        if mode == .precise { return diceSimilarity(left, right) }
        guard left.count <= 256, right.count <= 256 else { return 0 }
        let a = Array(left), b = Array(right)
        let length = max(a.count, b.count)
        guard length >= 5, !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = Array(0...b.count)
        for (i, character) in a.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, other) in b.enumerated() {
                current[j + 1] = min(current[j] + 1, previous[j + 1] + 1, previous[j] + (character == other ? 0 : 1))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(length)
    }

        /// Dice coefficient over character bigrams, counted with multiplicity so
        /// repeated bigrams cannot inflate the score.
        private static func diceSimilarity(_ left: String, _ right: String) -> Double {
            let a = Array(left), b = Array(right)
            guard a.count >= 5, b.count >= 5 else { return 0 }
            var bigrams: [String: Int] = [:]
            for index in 0..<(a.count - 1) { bigrams[String(a[index...index + 1]), default: 0] += 1 }
                var shared = 0
            for index in 0..<(b.count - 1) {
                let bigram = String(b[index...index + 1])
                if let count = bigrams[bigram], count > 0 { bigrams[bigram] = count - 1; shared += 1 }
            }
        return 2 * Double(shared) / Double(a.count + b.count - 2)
        }

    private static func numericTitleSignature(_ title: String) -> [String] {
        let parsed = SeasonTitles.parse(title); let title = parsed.season == 1 ? parsed.core : title
        let simplified = title.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? title
        let core = simplified.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let pattern = #"[0-9零〇一二三四五六七八九十百千万两壹贰叁肆伍陆柒捌玖拾佰仟]+|(?<![a-z])[ivxlcdm]+(?![a-z])|[\u2160-\u217f]+"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: core, range: NSRange(core.startIndex..., in: core)).compactMap { match in
            guard let range = Range(match.range, in: core) else { return nil }
            return String(core[range])
        }
    }

    public static func episode(name: String, in episodes: [CatalogDanmakuEpisode]) -> CatalogDanmakuEpisode? {
        episode(name: name, seriesTitle: "", in: episodes)
    }

    /// Titles with an explicit episode number outrank metadata. Metadata never overrides an explicit
    /// contradictory title, nor supplies a number to a preview, special, or an arbitrary named extra.
    public static func episode(name: String, seriesTitle: String, source: DanmakuProvider = .automatic,
                               in episodes: [CatalogDanmakuEpisode]) -> CatalogDanmakuEpisode? {
        guard !isExtra(name) else { return nil }
        let candidates = episodes.filter { !isExtra($0.title) && (source == .automatic || $0.provider == source) }
        if let number = requestedEpisodeNumber(name) {
            // A variety show's other cuts of an episode share its number too (#8726): never one's comments on another.
            let cut = episodeCut(name)
            let explicit = candidates.filter { explicitEpisodeNumber($0.title) == number && episodeCut($0.title) == cut }
            // A split episode's parts share its number: the part the name gives picks one ("第1期上", #1532).
            let part = episodeQualifier(name)
            let parts = explicit.count > 1 ? explicit.filter { episodeQualifier($0.title) == part } : explicit
            if !explicit.isEmpty || !cut.isEmpty { return parts.count == 1 ? parts.first : nil }
            let metadata = candidates.filter {
                explicitEpisodeNumber($0.title) == nil && $0.episodeNumber == number && isUnnamedMain($0.title, seriesTitle: seriesTitle)
            }
            return metadata.count == 1 ? metadata.first : nil
        }
        let movies = movieTitles
        return candidates.count == 1 && movies.contains(normalized(name)) ? candidates.first : nil
    }

    /// The part of a split episode its title names — "第1集(上)" and "第1集(下)", "第3集前篇" and "第3集后篇" are different
    /// episodes with the same number, so they must not share a danmaku cache entry (`DanmakuResolver.episodeKey`).
    /// Only these markers count: any other text beside the number (the show's name, "HD", a line's own label) still
    /// names the same episode, and the lines of one title keep sharing its comments. "" when the title names no part.
    static func episodeQualifier(_ title: String) -> String {
        let parts: [(part: String, pattern: String)] = [
            // A variety show's "第1期上" too, but not "第3集中字" (Chinese subtitles), "上线" or "下载".
            ("1", #"[(（\[【]\s*上\s*[)）\]】]|上[集篇部]|前[篇编編半]|(?<=[期集话話回])\s*上(?![线線])|(?i)\bpart\s*(1|a|one|i)\b"#),
            ("2", #"[(（\[【]\s*中\s*[)）\]】]|中[集篇部]|(?<=[期集话話回])\s*中(?![字英文])"#),
            ("3", #"[(（\[【]\s*下\s*[)）\]】]|下[集篇部]|[后後][篇编編半]|(?<=[期集话話回])\s*下(?![载載])|(?i)\bpart\s*(2|b|two|ii)\b"#),
        ]
        return parts.first { title.range(of: $0.pattern, options: .regularExpression) != nil }?.part ?? ""
    }

    /// Another cut of a variety show's episode ("第1期纯享版", "第1期加更"), whose comments fit no other cut, or "" for the
    /// episode itself. A series' "第30集（加更）" is episode 30 released early, not another cut.
    static func episodeCut(_ title: String) -> String {
        guard title.range(of: "第\\s*[0-9零〇一二两三四五六七八九十百]+\\s*[集话話回]", options: .regularExpression) == nil else { return "" }
        return [("纯享", ["纯享", "純享"]), ("加更", ["加更"]), ("未播", ["未播"]), ("衍生", ["衍生"])]
            .first { $0.1.contains(where: title.contains) }?.0 ?? ""
    }

    static func isExtra(_ title: String) -> Bool {
        let key = normalized(title)
        let words = ["预告", "预览", "先导", "花絮", "彩蛋", "番外", "特典", "特别篇", "特别节目", "精华", "片段", "剪辑", "幕后", "采访", "访谈", "探班", "官宣", "阵容", "海报", "概念片", "宣传", "预热", "首映礼", "发布会"]
        return words.contains(where: key.contains)
            || title.range(of: #"(?i)(?<![a-z])(?:trailer|preview|teaser|bonus|special|extra|ova|oad)(?![a-z])"#, options: .regularExpression) != nil
            || title.range(of: #"(?i)(?:^|[\s【\[])SP\s*\d"#, options: .regularExpression) != nil
    }

    /// When DanmakuQuery leaves a source's name as it was, don't read a bare year or picture size back as an
    /// episode. A catalog can still name the episode "1080" when the source asks for "第1080集".
    public static func requestedEpisodeNumber(_ name: String) -> Int? {
        if let number = Int(name.trimmingCharacters(in: .whitespacesAndNewlines)), DanmakuNames.isYearOrResolution(number) { return nil }
        return explicitEpisodeNumber(name)
    }

    public static func explicitEpisodeNumber(_ title: String) -> Int? {
        guard !isExtra(title) else { return nil }
        // Service titles often prefix the platform and work name: 【qq】 三体 第1集 …
        let pattern = #"第\s*([0-9]{1,4}|[零〇一二两三四五六七八九十百]+)\s*[集话話回期]"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = expression.matches(in: title, range: NSRange(title.startIndex..., in: title))
        let numbers = matches.compactMap { match -> Int? in
            guard let range = Range(match.range, in: title) else { return nil }
            return episodeNumber(String(title[range]).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "期", with: "集"))
        }
        if !matches.isEmpty { return Set(numbers).count == 1 ? numbers.first : nil }
        // A catalog that names its episodes by platform and number alone ("【qq&qiyi】 01:美人首（一）…", #11265):
        // the number after the tag is the episode, as a hand pick of that row shows. A colon followed by a digit
        // is a time of day, not an episode, so it never reads as one.
        let tagged = #"^\s*[【\[][^】\]]+[】\]]\s*0*([0-9]{1,4})\s*[:：](?![0-9])"#
        if let expression = try? NSRegularExpression(pattern: tagged),
           let match = expression.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let range = Range(match.range(at: 1), in: title),
           let number = Int(title[range]), number > 0 { return number }
        return episodeNumber(title)
    }

    static func isUnnamedMain(_ title: String, seriesTitle: String) -> Bool {
        guard !isExtra(title) else { return false }
        let clean = title.replacingOccurrences(of: #"^\s*[【\[][^】\]]+[】\]]\s*"#, with: "", options: .regularExpression)
        let key = normalized(clean)
        if !seriesTitle.isEmpty && key == normalized(titleMetadata(seriesTitle).title) { return true }
        guard !hasNumberedTitle(clean) else { return false }
        return key.isEmpty || ["正片", "全集", "full", "fullepisode"].contains(key)
    }

    private static func hasNumberedTitle(_ title: String) -> Bool {
        // A range, season/episode notation or malformed explicit label is not an unnamed main episode.
        title.range(of: #"[0-9零〇一二两三四五六七八九十百]"#, options: .regularExpression) != nil
    }

    static func episodeSource(title: String, url: URL?) -> String {
        if let expression = try? NSRegularExpression(pattern: #"^\s*[【\[]([^】\]]+)[】\]]"#),
           let match = expression.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
           let range = Range(match.range(at: 1), in: title) {
            let tag = String(title[range]).replacingOccurrences(of: #"[0-9]+$"#, with: "", options: .regularExpression)
            let provider = DanmakuProvider(source: tag)
            if provider != .automatic { return provider.rawValue }
        }
        let host = url?.host()?.lowercased() ?? ""
        for (domain, provider) in [("iqiyi.com", DanmakuProvider.iqiyi), ("qq.com", .tencent), ("bilibili.com", .bilibili),
                                   ("youku.com", .youku), ("mgtv.com", .imgo), ("miguvideo.com", .migu)] {
            if host == domain || host.hasSuffix("." + domain) { return provider.rawValue }
        }
        return ""
    }

    static func parseYear(_ value: String) -> String? {
        guard let range = value.range(of: #"^(?:19|20)[0-9]{2}(?=$|[-/年])"#, options: .regularExpression) else { return nil }
        return String(value[range])
    }

    /// The words a source tags a title's edition with ("小城良方（臻彩）", "三体【4K 国语】"): picture, sound, language
    /// or cut. They are the source's, not the work's, so the services know the title without them.
    static let releaseWords = ["臻彩", "杜比视界", "杜比", "蓝光", "藍光", "原盘", "原画", "高码率", "高码", "超清", "高清",
        "60帧", "120帧", "60fps", "4k", "8k", "2160p", "1080p", "720p", "hdr10", "hdr", "dolbyvision", "国粤双语", "国粤",
        "双语", "雙語", "国语", "國語", "粤语", "粵語", "中英字幕", "中英双字", "中字", "中英", "未删减版", "未删减", "无删减",
        "完整版", "修复版", "精编版", "加长版", "导演剪辑版"]

    /// The title without edition notes in brackets at its end. A note with anything else in it (a season, a part,
    /// a subtitle) stays, so "（第二季）" is never dropped to match the first season.
    public static func withoutReleaseNotes(_ text: String) -> String {
        var title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let range = title.range(of: #"[（(【\[][^（）()【】\[\]]+[）)】\]]\s*$"#, options: .regularExpression),
              range.lowerBound > title.startIndex {
            var note = normalized(String(title[range]))
            for word in releaseWords { note = note.replacingOccurrences(of: word, with: "") }
            guard note.isEmpty else { break }
            title = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    /// The work's name out of a shared drive post's title ("🚩🚩【第24集全】隐瞒之事 (2026)【4K+HDR】【类型：剧情 / 悬疑】"): without the
    /// marks in front, the notes on how many episodes there are, the quality and the labelled details, and the year
    /// behind them. The services find nothing for the whole title (#11878). A title with no such note stays as it is.
    public static func postTitle(_ text: String) -> (title: String, year: String?) {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var title = whole
        func isNote(_ part: Substring) -> Bool {
            if part.range(of: postLabel, options: .regularExpression) != nil { return true }
            var note = normalized(String(part))
            for word in releaseWords { note = note.replacingOccurrences(of: word, with: "") }
            return note.replacingOccurrences(of: postCount, with: "", options: .regularExpression).isEmpty
        }
        if let start = title.range(of: #"^[\p{So}\p{Sk}\p{Cf}\p{Mn}\s]+"#, options: .regularExpression) { title = String(title[start.upperBound...]) }
        while let range = title.range(of: #"^[【\[][^】\]]+[】\]]\s*"#, options: .regularExpression), range.upperBound < title.endIndex, isNote(title[range]) {
            title = String(title[range.upperBound...])
        }
        while let range = title.range(of: #"\s*[（(【\[][^（）()【】\[\]]+[）)】\]]\s*$|\s+\S+\s*$"#, options: .regularExpression),
              range.lowerBound > title.startIndex, isNote(title[range]) {
            title = String(title[..<range.lowerBound])
        }
        guard title != whole, !normalized(title).isEmpty else { return (whole, nil) }
        if let dated = title.range(of: #"\s*[（(]\s*(?:19|20)[0-9]{2}\s*[）)]$"#, options: .regularExpression), dated.lowerBound > title.startIndex {
            return (String(title[..<dated.lowerBound]), String(title[dated].filter { $0.isASCII && $0.isNumber }))
        }
        return (title, nil)
    }
    /// 第24集全, 全24集, 更新至12集, 更12, 已完结: how far a series is.
    private static let postCount = "(?:已?更(?:新)?(?:至|到)?第?[0-9]+[集期]?|第?[0-9]+(?:-[0-9]+)?集全|全[0-9]+[集期]|已?完结|全集|连载中|持续更新|更新中)"
    private static let postLabel = #"^\s*[（(【\[]?\s*(?:类型|题材|标签|主演|演员|导演|地区|年份|年代|语言|字幕|画质|格式|大小|豆瓣|评分)\s*[:：]"#

    /// Remove service-authored metadata only; season names and arbitrary subtitles remain significant.
    static func titleMetadata(_ text: String) -> (title: String, year: String?, source: String?, type: String?) {
        var title = withoutReleaseNotes(text)
        var source: String?, type: String?, year: String?
        // Services write "Title(2023)【电视剧】from tencent". Only that form, or a platform's own name, is a source:
        // "Escape from Alcatraz" and "Escape from Tomorrow" are different films, not one title from two sources.
        if let range = title.range(of: #"(?:\s+|(?<=】))from\s+([a-zA-Z0-9_-]+)\s*$"#, options: [.regularExpression, .caseInsensitive]),
           let word = title[range].split(whereSeparator: { $0.isWhitespace }).last.map(String.init),
           title[..<range.lowerBound].hasSuffix("】") || DanmakuProvider(source: word) != .automatic {
            source = word
            title.removeSubrange(range)
            if let range = title.range(of: #"【[^】]+】\s*$"#, options: .regularExpression) {
                type = String(title[range]).trimmingCharacters(in: CharacterSet(charactersIn: "【】 "))
                title.removeSubrange(range)
            }
        }
        // Some implementations label the source with parentheses instead of `from`.
        if let range = title.range(of: #"[（(][^()（）]+[）)]\s*$"#, options: .regularExpression) {
            let tag = String(title[range]).trimmingCharacters(in: CharacterSet(charactersIn: "（）() "))
            let provider = DanmakuProvider(source: tag)
            if provider != .automatic { source = source ?? provider.rawValue; title.removeSubrange(range) }
        }
        if let range = title.range(of: #"[（(](?:19|20)[0-9]{2}[）)]\s*$"#, options: .regularExpression) {
            year = String(title[range]).trimmingCharacters(in: CharacterSet(charactersIn: "（）() "))
            title.removeSubrange(range)
        }
        return (title.trimmingCharacters(in: .whitespacesAndNewlines), year, source, type)
    }

    public static func episodeNumber(_ name: String) -> Int? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for pattern in [#"^(?:第\s*)?([0-9]{1,4})\s*(?:[集话話回]|$)"#,
                        #"^ep(?:isode)?\.?\s*([0-9]{1,4})(?:\D|$)"#,
                        // Drive sources name an episode by its file, e.g. "[5.1GB]E14.mkv【谷YU2026】".
                        // A bare E/EP marker gives the episode without guessing a season; S##E## stays
                        // unsupported (a season number would risk matching the wrong episode). The bounds
                        // keep sizes, years and source tags ("5.1GB", "2026", "谷YU2026") from matching.
                        #"(?<![a-z0-9])(?:ep(?:isode)?[. ]?|e)([0-9]{1,4})(?![0-9])"#,
                        // The same file with no marker at all: "[1.5GB]1-4K.mp4" (#8588). Only a number with nothing
                        // but the file's extension or picture size after it. Others may be no episode: a date (10.12第1期),
                        // a title (12 Monkeys), channels (5.1), a picture size (720) or a frame rate (60 fps).
                        #"^\[[0-9.]+ ?[kmgt]i?b?\] ?(?!(?:480|540|576|720)\.)([0-9]{1,3})(?:\.(?:mp4|mkv|mp3|m2ts|ts|mov|avi|flv|wmv|rmvb|m4v|webm|iso|strm)|[-_. ]+(?:[48]k|(?:480|720|1080|2160)[pi]))(?![a-z0-9])"#] {
            if let expression = try? NSRegularExpression(pattern: pattern),
               let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
               let range = Range(match.range(at: 1), in: value), let number = Int(value[range]), number > 0 { return number }
        }
        let expression = try! NSRegularExpression(pattern: #"^第([零〇一二两三四五六七八九十百]+)[集话話回]"#)
        guard let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        let digits: [Character: Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        var total = 0, digit = 0
        for char in value[range] {
            if let number = digits[char] { digit = number }
            else { total += max(1, digit) * (char == "百" ? 100 : 10); digit = 0 }
        }
        let number = total + digit
        return number > 0 ? number : nil
    }

    public static func normalized(_ text: String) -> String {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return String(simplified.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    /// A title as the work and its season: "庆余年第二季", "庆余年 第2季" and "庆余年 Season 2" are one (#3022).
    static func workKey(_ title: String) -> (base: String, season: Int?) {
        let split = DanmakuNames.title(titleMetadata(title).title)
        return (normalized(split.title), split.season)
    }

    /// The same work and season. A title without a season is its first, as the catalogs list a first season ("三体")
    /// beside its later ones ("三体 第二季"); a sequel's own number ("喏人奇妙夜2") is part of its title.
    static func sameWork(_ left: (base: String, season: Int?), _ right: (base: String, season: Int?)) -> Bool {
        !left.base.isEmpty && left.base == right.base && (left.season ?? 1) == (right.season ?? 1)
    }

    public static func sameWork(_ left: String, _ right: String) -> Bool { sameWork(workKey(left), workKey(right)) }
}

/// Dandanplay's requests for this app are few and shared by every install. Once they are used up it answers
/// HTTP 429, or HTTP 200 with `errorCode` 429.
public struct DandanplayLimitReached: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? {
        L10n.text("Dandanplay has reached its request limit for now. Try again later, or choose another danmaku server.")
    }
}

/// The server refused the request (HTTP 401 or 403): a token in its address is wrong or has expired, or it isn't public.
public struct DanmakuAuthorizationRequired: LocalizedError, Sendable {
    public var errorDescription: String? {
        L10n.text("This danmaku server requires authorization. Choose a compatible public or self-hosted server.")
    }
}

/// Automatic matching and manual searches send only titles and IDs, and a public official episode page to a server
/// added by hand (`comments(page:)`). Stream URLs, subscription URLs, headers and credentials are never sent.
public struct CatalogDanmakuClient: Sendable {
    public static let defaultServer = "https://api.dandanplay.net"
    public static let legacyDefaultServer = "https://danmaku-api.152468.xyz"
    public let server: URL
    private let transport: DanmakuHTTP?
    private let credentials: DandanplayCredentials?

    public init(address: String = Self.defaultServer, transport: DanmakuHTTP? = nil,
                credentials: DandanplayCredentials? = .bundled) throws {
        self.transport = transport
        self.credentials = credentials
        let url = try WebAddress.resolve(address.trimmingCharacters(in: .whitespacesAndNewlines))
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw TVError.unsupported(L10n.text("Enter the danmaku server base URL, without a query or fragment."))
        }
        // Work on the encoded path: a token containing %2F or %2B must not be decoded or re-encoded.
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme?.lowercased(); parts.host = parts.host?.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/api/v2") { path = String(path.dropLast(7)) }
        parts.percentEncodedPath = path
        guard let base = parts.url else { throw TVError.invalidURL }
        server = base.absoluteString == Self.legacyDefaultServer ? URL(string: Self.defaultServer)! : base
    }

    public func search(_ keyword: String, source: DanmakuProvider = .automatic) async throws -> [CatalogDanmakuAnime] {
        let data = try await request("search/anime", query: [.init(name: "keyword", value: keyword)], timeout: 45)
        let root = try object(data)
        guard let rows = root["animes"] as? [[String: Any]] else { throw unsupported() }
        return rows.prefix(100).compactMap { row in
            // Self-hosted services return a numeric animeId alongside an opaque platform bangumiId.
            guard let id = Self.identifier(row["animeId"]) ?? Self.identifier(row["bangumiId"]),
                  let title = row["animeTitle"] as? String else { return nil }
            let anime = CatalogDanmakuAnime(id: id, title: title, type: row["typeDescription"] as? String ?? "",
                source: row["source"] as? String ?? "", year: (row["startDate"] as? String).flatMap(CatalogDanmakuMatcher.parseYear),
                typeCode: Self.text(row["type"]), bangumiID: Self.identifier(row["bangumiId"]))
            return source == .automatic || anime.provider == source || anime.provider == .automatic ? anime : nil
        }
    }

    /// A search typed by hand: a title that ends in a year and finds nothing is looked up without it (#9590).
    public func search(typed keyword: String, source: DanmakuProvider = .automatic) async throws -> [CatalogDanmakuAnime] {
        let found = try await search(keyword, source: source)
        guard found.isEmpty, let dated = CatalogDanmakuMatcher.trailingYear(keyword) else { return found }
        try Task.checkCancellation()
        return try await search(dated.title, source: source)
    }

    public func episodes(_ anime: CatalogDanmakuAnime) async throws -> [CatalogDanmakuEpisode] {
        guard let animeID = Self.identifier(anime.id) else { throw unsupported() }
        let root = try object(try await request("bangumi/" + animeID))
        guard let bangumi = root["bangumi"] as? [String: Any], let rows = bangumi["episodes"] as? [[String: Any]] else { throw unsupported() }
        return rows.prefix(5_000).compactMap { row in
            guard let id = Self.identifier(row["episodeId"]) else { return nil }
            let title = row["episodeTitle"] as? String ?? ""
            let url = (row["url"] as? String).flatMap { try? WebAddress.resolve($0) }
            let inferred = CatalogDanmakuMatcher.episodeSource(title: title, url: url)
            let source = row["source"] as? String ?? (inferred.isEmpty ? anime.source : inferred)
            return CatalogDanmakuEpisode(id: id, title: title, episodeNumber: Self.text(row["episodeNumber"]).flatMap(Int.init), source: source, url: url)
        }
    }

    public func comments(_ episode: CatalogDanmakuEpisode) async throws -> [CatalogDanmakuComment] {
        guard let id = Self.identifier(episode.id) else { throw unsupported() }
        return try CatalogDanmakuParser.parse(await request("comment/" + id, query: [
            .init(name: "withRelated", value: "true"), .init(name: "chConvert", value: "0"), .init(name: "format", value: "json")]))
    }

    /// Comments for an official episode page, from a server that reads pages itself (danmu_api's `comment?url=`, #1408).
    /// Plain Dandanplay-compatible servers answer 404.
    public func comments(page: URL) async throws -> [CatalogDanmakuComment] {
        try CatalogDanmakuParser.parse(await request("comment", query: [
            .init(name: "url", value: page.absoluteString), .init(name: "format", value: "json")], timeout: 35))
    }

    /// What a file's name alone matches (`matchMode: fileNameOnly`, Dandanplay's `match`; danmu_api reads it too): the
    /// episode, only when the server says it is sure and names one. No hash: nothing of the video is read for it.
    public func match(fileName: String) async throws -> (episode: CatalogDanmakuEpisode, animeTitle: String)? {
        let body = try JSONSerialization.data(withJSONObject: ["fileName": fileName, "fileHash": "00000000000000000000000000000000",
            "fileSize": 0, "videoDuration": 0, "matchMode": "fileNameOnly"])
        let root = try object(await request("match", body: body))
        guard root["isMatched"] as? Bool == true, let rows = root["matches"] as? [[String: Any]], rows.count == 1,
              let id = Self.identifier(rows[0]["episodeId"]) else { return nil }
        let title = rows[0]["episodeTitle"] as? String ?? ""
        return (CatalogDanmakuEpisode(id: id, title: title, source: rows[0]["source"] as? String ?? ""), rows[0]["animeTitle"] as? String ?? "")
    }

    /// A title search with a shorter wait, to see that a server being added answers as Dandanplay does.
    public func check() async throws {
        guard try object(await request("search/anime", query: [.init(name: "keyword", value: "test")], timeout: 20))["animes"] is [Any] else {
            throw unsupported()
        }
    }

    private static func text(_ value: Any?) -> String? { (value as? String) ?? (value as? NSNumber)?.stringValue }
    private static func identifier(_ value: Any?) -> String? {
        guard let text = text(value), !text.isEmpty, text.count <= 128,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return text
    }

    private func request(_ path: String, query: [URLQueryItem] = [], body: Data? = nil, timeout: TimeInterval = 25) async throws -> Data {
        var parts = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        parts.percentEncodedPath += "/api/v2/" + path
        parts.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: parts.url!, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body { request.httpMethod = "POST"; request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("Yingxia (danmaku; https://www.getmegaportal.com)", forHTTPHeaderField: "User-Agent")
        if DandanplayCredentials.isOfficial(request.url!) {
            guard let credentials else {
                throw TVError.unsupported(L10n.text("This build is missing its Dandanplay API configuration."))
            }
            credentials.sign(&request)
        }
        if let transport {
            let data: Data
            do { data = try await transport.send(request) }
            catch TVError.http(429) { throw DandanplayLimitReached() }
            catch TVError.http(let status) where status == 401 || status == 403 { throw DanmakuAuthorizationRequired() }
            guard data.count <= CatalogDanmakuParser.maximumBytes else { throw unsupported() }
            try Self.checkLimit(data)
            return data
        }
        let (bytes, response) = try await URLSession.shared.httpBytes(for: request, delegate: request.value(forHTTPHeaderField: "X-AppId") == nil ? nil : DandanplayRedirectPolicy.shared)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 429 { throw DandanplayLimitReached() }
            if status == 401 || status == 403 { throw DanmakuAuthorizationRequired() }
            // Preserve HTTP status identity so a stale catalog ID can be refreshed on 404.
            throw TVError.http(status)
        }
        if response.expectedContentLength > CatalogDanmakuParser.maximumBytes { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
        var data = Data()
        for try await byte in bytes {
            if data.count >= CatalogDanmakuParser.maximumBytes { throw TVError.unsupported(L10n.text("The danmaku file is too large.")) }
            data.append(byte)
        }
        try Task.checkCancellation()
        try Self.checkLimit(data)
        return data
    }

    /// A refusal is a short JSON object; comments and episode lists are far longer and never parsed here.
    static func checkLimit(_ data: Data) throws {
        guard data.count < 2048, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["success"] as? Bool == false, (root["errorCode"] as? NSNumber)?.intValue == 429 else { return }
        throw DandanplayLimitReached()
    }

    private func object(_ data: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["success"] as? Bool != false else { throw unsupported() }
        return root
    }
    private func unsupported() -> TVError { .unsupported(L10n.text("The danmaku server could not complete this request. Try another server.")) }
}

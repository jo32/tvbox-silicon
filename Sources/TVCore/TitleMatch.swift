import Foundation

/// Whether a search result's title is what was searched for (#374). Plenty of sources answer a search with loosely
/// related titles; the ones that match come first, and the search page keeps the rest behind one button (#770).
public enum TitleMatch {
    /// Lower case, half-width, simplified, with spaces and punctuation gone: "Mission: Impossible" and "MISSION IMPOSSIBLE"
    /// and "機動搜查隊" and "机动搜查队" compare equal.
    public static func normalize(_ text: String) -> String {
        var value = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        value = value.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? value
        return String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// A season at the end of what was typed ("第二季", "s2", "season 2") doesn't have to be in the title.
    private static let season = try! NSRegularExpression(pattern: "(第[一二三四五六七八九十百零0-9]+[季部期]|s[0-9]+|season[0-9]+)$")

    /// A bare season number at the end of a Chinese title ("喜人奇妙夜3" for the third season, #6510), dropped
    /// the way a written-out season is. Only one or two digits after at least three characters ending in a
    /// Chinese one: "2046" is a name, "机动搜查队404" keeps its 404, and a Latin title keeps its number
    /// ("Frozen 2" is how the sequel is named, not a season to set aside). Takes a normalized string.
    static func withoutBareSeasonNumber(_ normalized: String) -> String {
        let digits = normalized.reversed().prefix { $0.isASCII && $0.isNumber }.count
        guard (1...2).contains(digits) else { return normalized }
        let core = normalized.dropLast(digits)
        guard core.count >= 3, let last = core.last,
              last.unicodeScalars.allSatisfy({ (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) })
        else { return normalized }
        return String(core)
    }

    /// The title holds the keyword, or, for a keyword of three characters or more, all of its characters in order
    /// (so "机动搜查队" finds "机动搜查队404" and "机动搜查队 劇場版"). An empty keyword matches everything.
    public static func matches(title: String, keyword: String) -> Bool {
        Wanted(keyword).map { $0.matches(title) } ?? true
    }

    /// The items whose title matches and the rest, each in the order they came. An empty keyword matches them all.
    /// `memo` keeps each title's answer for the keyword between calls (`Memo`).
    public static func split<T>(_ items: [T], keyword: String, title: (T) -> String, memo: Memo? = nil) -> (matching: [T], other: [T]) {
        // The keyword is the same for every title: normalized once, not once per result of the search.
        guard let wanted = Wanted(keyword) else { return (items, []) }
        if let memo, memo.keyword != keyword || memo.answers.count > 20_000 { memo.keyword = keyword; memo.answers = [:] }
        var matching: [T] = [], other: [T] = []
        for item in items {
            let name = title(item)
            let matches: Bool
            if let known = memo?.answers[name] { matches = known } else {
                matches = wanted.matches(name)
                memo?.answers[name] = matches
            }
            if matches { matching.append(item) } else { other.append(item) }
        }
        return (matching, other)
    }

    /// Which titles matched a keyword, kept between `split`s of one search's growing results: each answer that comes
    /// in splits them all again (#3993). For one caller at a time; a new keyword starts it over.
    public final class Memo {
        fileprivate var keyword = ""
        fileprivate var answers: [String: Bool] = [:]
        public init() {}
    }

    /// The keyword, normalized, and without a season at its end; nil for an empty keyword.
    private struct Wanted {
        let full: String
        let core: String
        init?(_ keyword: String) {
            full = normalize(keyword)
            guard !full.isEmpty else { return nil }
            let range = NSRange(full.startIndex..., in: full)
            if let found = season.firstMatch(in: full, range: range), let cut = Range(found.range, in: full), cut.lowerBound != full.startIndex,
               Self.seasonIsSeparate(full[cut], in: keyword) {
                core = withoutBareSeasonNumber(String(full[..<cut.lowerBound]))
            } else {
                core = withoutBareSeasonNumber(full)
            }
        }

        /// A Latin `s2`/`season2` at the end is a season only when it stood apart in what was typed
        /// ("Severance S2", "庆余年S2"): glued to a Latin word it is the word's own tail, and cutting it
        /// turned "windows11" into "window" and matched the wrong titles. A Chinese season always counts.
        private static func seasonIsSeparate(_ matched: Substring, in keyword: String) -> Bool {
            guard matched.first == "s" else { return true }
            let typed = (keyword.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? keyword)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard let tail = typed.range(of: "(?i)(season|s)\\s*[0-9]+$", options: .regularExpression) else { return false }
            guard tail.lowerBound > typed.startIndex else { return false }
            let before = typed[typed.index(before: tail.lowerBound)]
            return !(before.isASCII && before.isLetter)
        }

        func matches(_ title: String) -> Bool {
            let name = normalize(title)
            if name.contains(full) || (core != full && name.contains(core)) { return true }
            guard core.count >= 3 else { return false }
            var remaining = core[...]
            for character in name {
                if character == remaining.first { remaining = remaining.dropFirst(); if remaining.isEmpty { return true } }
            }
            return false
        }
    }

    /// The items whose title matches first, then the rest, each in the order they came.
    public static func ordered<T>(_ items: [T], keyword: String, title: (T) -> String) -> [T] {
        let parts = split(items, keyword: keyword, title: title)
        return parts.matching + parts.other
    }
}

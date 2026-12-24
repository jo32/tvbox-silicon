import Foundation

/// What else a subtitle or audio track is besides its language (#6818): forced (signs and foreign lines only), SDH
/// (sounds described for the deaf and hard of hearing) or commentary. A remembered pick keeps its kind, so the next
/// video gets the plain English subtitle the viewer chose rather than the forced one listed first.
public struct TrackKind: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let forced = TrackKind(rawValue: 1)
    public static let sdh = TrackKind(rawValue: 2)
    public static let commentary = TrackKind(rawValue: 4)

    /// The kind a track's title names: "English (Forced)", "SDH", "Director's Commentary", "导演评论".
    public static func named(_ title: String?) -> TrackKind {
        guard let title, !title.isEmpty else { return [] }
        let lower = title.lowercased()
        let words = Set(lower.split { !($0.isLetter || $0.isNumber) }.map(String.init))
        var kind: TrackKind = []
        if words.contains("forced") || ["强制", "強制"].contains(where: lower.contains) { kind.insert(.forced) }
        if words.contains("sdh") || lower.contains("hearing impaired") || lower.contains("hard of hearing")
            || ["听障", "聽障"].contains(where: lower.contains) { kind.insert(.sdh) }
        if words.contains("commentary") || words.contains("commentaire") || words.contains("kommentar")
            || ["评论", "評論", "导评", "導評", "评论音轨", "コメンタリー", "코멘터리"].contains(where: lower.contains) { kind.insert(.commentary) }
        return kind
    }
}

/// How a remembered pick finds its track among another video's (#6818).
public enum TrackLanguage {
    /// The tracks in `language`: those tagged with it, else those of the same language where one of the two tags
    /// leaves the script or region out (`zh` and `zh-Hans`, `en` and `en-US`). Simplified and Traditional Chinese
    /// stay apart.
    public static func candidates(_ language: String?, among tracks: [String?]) -> [Int] {
        guard let language, !language.isEmpty else { return tracks.indices.filter { tracks[$0] == language } }
        let exact = tracks.indices.filter { tracks[$0] == language }
        if !exact.isEmpty { return exact }
        return tracks.indices.filter { related(tracks[$0], language) }
    }

    /// The same language: one tag, or one with a script or region the other leaves out.
    public static func related(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs, !lhs.isEmpty, !rhs.isEmpty else { return false }
        let a = parts(lhs), b = parts(rhs)
        guard a.base == b.base else { return false }
        return a.variant == nil || b.variant == nil || a.variant == b.variant
    }

    /// A tag's language and its script or region; Chinese regions become their scripts (`zh-TW` is `zh-Hant`).
    /// Three-letter codes become two-letter ones, as files tag tracks `chi`, `ger` or `jpn` where the other copy
    /// of the same show, or the pick remembered from it, says `zh`, `de` or `ja`.
    static func parts(_ tag: String) -> (base: String, variant: String?) {
        let pieces = tag.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
        let base = shortCode(pieces.first ?? "")
        guard pieces.count > 1 else { return (base, nil) }
        if base == "zh" {
            // The explicit script takes precedence over the regional default.
            if pieces[1] == "hans" || pieces[1] == "hant" { return ("zh", pieces[1]) }
            if pieces.contains("hans") || pieces.contains(where: { ["cn", "sg"].contains($0) }) { return ("zh", "hans") }
            if pieces.contains("hant") || pieces.contains(where: { ["tw", "hk", "mo"].contains($0) }) { return ("zh", "hant") }
            return ("zh", nil)
        }
        return (base, pieces[1])
    }

    /// ISO 639-2 bibliographic codes, which `Locale` doesn't know, as their two-letter codes.
    private static let bibliographic = ["alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "chi": "zh", "cze": "cs",
                                        "dut": "nl", "fre": "fr", "geo": "ka", "ger": "de", "gre": "el", "ice": "is",
                                        "mac": "mk", "mao": "mi", "may": "ms", "per": "fa", "rum": "ro", "slo": "sk",
                                        "tib": "bo", "wel": "cy"]

    private static func shortCode(_ code: String) -> String {
        guard code.count == 3 else { return code }
        return bibliographic[code] ?? Locale.LanguageCode(code).identifier(.alpha2) ?? code
    }

    /// Of `candidates` (indices into `kinds`), the one of the kind wanted; else a plain one; else the first.
    public static func closest(_ candidates: [Int], kinds: [TrackKind], wanted: TrackKind) -> Int? {
        candidates.first { kinds[$0] == wanted } ?? candidates.first { kinds[$0].isEmpty } ?? candidates.first
    }
}

extension PlaybackHistoryContext {
    /// The source a video plays from, as the subtitle and audio picks are remembered for it (#6818): its key, or for
    /// Cloud Files the drive.
    public var trackChoiceSource: String {
        sourceKey == CloudFiles.sourceKey ? sourceKey + "|" + origin.absoluteString : sourceKey
    }
}

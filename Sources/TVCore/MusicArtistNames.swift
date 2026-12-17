import Foundation

/// A song's artists one by one, for Go to Artist (#7269). Catalogs name a duet as one entry at times
/// ("古巨基&周慧敏", "周杰伦/杨瑞代", "A feat. B"), and each singer should be a way to their own page.
///
/// Spaced slashes, "、", semicolons and "feat." always part two artists. "&", commas, an unspaced "/", "×" and " x "
/// part them only when a Chinese, Japanese or Korean name is among the parts, as Western names keep them inside
/// one act ("Simon & Garfunkel", "Earth, Wind & Fire", "AC/DC"). "和" parts two Chinese names of two or more
/// characters each ("张学友和汤宝如"), or any two names when spaced; a name like "王和平" stays whole.
public enum MusicArtistNames {
    private static let mark = "\u{1F}"
    private static let bracketedFeaturing = #"\s*[\(\[（【]\s*(?:feat\.?|ft\.|featuring)\s+([^\)\]）】]+)[\)\]）】]"#
    private static let featuring = #"\s+(?:feat\.?|ft\.|featuring)\s+"#
    private static let clear = #"\s*[、;；]\s*|\s+[/／]\s+"#
    private static let loose = #"\s*[&＆,，×/／]\s*|\s+x\s+"#

    public static func separate(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.flatMap(split).filter { name in
            let key = MusicMatching.normalize(name)
            return seen.insert(key.isEmpty ? name.lowercased() : key).inserted
        }
    }

    static func split(_ name: String) -> [String] {
        var text = name.replacingOccurrences(of: bracketedFeaturing, with: mark + "$1", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: featuring, with: mark, options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: clear, with: mark, options: .regularExpression)
        return pieces(text).flatMap(splitLoose)
    }

    private static func splitLoose(_ name: String) -> [String] {
        let parts = pieces(name.replacingOccurrences(of: loose, with: mark, options: [.regularExpression, .caseInsensitive]))
        guard parts.count > 1, parts.contains(where: isEastAsian) else { return splitAnd(name) }
        return parts.flatMap(splitAnd)
    }

    private static func splitAnd(_ name: String) -> [String] {
        let spaced = pieces(name.replacingOccurrences(of: #"\s+和\s+"#, with: mark, options: .regularExpression))
        if spaced.count > 1 { return spaced }
        let parts = name.components(separatedBy: "和")
        guard parts.count > 1, parts.allSatisfy({ $0.count >= 2 && $0.unicodeScalars.allSatisfy(isHan) }) else { return [name] }
        return parts
    }

    private static func pieces(_ text: String) -> [String] {
        text.components(separatedBy: mark).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value)
    }

    private static func isEastAsian(_ name: String) -> Bool {
        name.unicodeScalars.contains { scalar in
            isHan(scalar) || (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value) || (0x1100...0x11FF).contains(scalar.value)
        }
    }
}

extension MusicTrack {
    /// The song's artists one by one (`MusicArtistNames`). A song of the listener's own server or folder keeps its
    /// names as tagged: its artist pages are the library's own, named as the tags name them.
    public var separateArtists: [String] {
        let names = artists.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return isOwn ? names : MusicArtistNames.separate(names)
    }
}

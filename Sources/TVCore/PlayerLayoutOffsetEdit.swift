import Foundation

/// Writing a dragged part's offset back into a player layout script (the editor's preview). Only the first call of the
/// part is touched, and only a plain chain after it (or after a lowercase helper wrapping it, as the template's
/// `icon(Back(), …).glass(…)`); anything it can't place returns nil and the script is left alone. Offsets written here
/// carry a marker, so a later drag adds to them and Reset Offsets removes only them, never one written by hand.
public enum PlayerLayoutOffsetEdit {
    private static let marker = "/* Yingxia preview */"
    /// A call's arguments, allowing two levels of nested calls (`SeekBar({…}).font(…)`, `.background(Gradient(…))`).
    private static let args = #"\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)"#
    /// Modifiers that take the room around the part: the offset goes before them, not after.
    private static let around: Set<String> = ["align", "topBar", "hidesWhileScrubbing", "keepsPlace", "animation"]

    public static func applying(part: String, dx: Int, dy: Int, to source: String) -> String? {
        guard !part.isEmpty, part.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        let dx = min(2000, max(-2000, dx)), dy = min(2000, max(-2000, dy))
        if dx == 0, dy == 0 { return source }
        let whole = NSRange(source.startIndex..., in: source)
        guard let call = matches(#"(?<![\w$.])"# + part + #"\s*"# + args, in: source, whole)
            .first(where: { !insideText(source, $0.range.location) }) else { return nil }
        var end = call.range.upperBound
        // A lowercase helper around the part (`icon(Back(), size).glass(…)`): its chain is the part's, so the
        // glass moves with the button instead of staying behind.
        let before = slice(source, 0, call.range.location)
        if matches(#"(?<![\w$])[a-z][\w$]*\s*\(\s*$"#, in: before, NSRange(before.startIndex..., in: before)).last != nil,
           let open = before.range(of: "(", options: .backwards),
           let wrapped = matchAt(args, in: source, NSRange(open, in: before).location) { end = wrapped.end }
        var insert = end
        while let step = matchAt(#"\s*\.(\w+)\s*"# + args, in: source, insert, capture: 1) {
            if around.contains(step.word) { break }
            if step.word == "offset", let marked = matchAt(#"\s*/\* Yingxia preview \*/"#, in: source, step.end) {
                let old = matches(#"-?\d+"#, in: slice(source, insert, step.end), NSRange(location: 0, length: step.end - insert))
                    .map { Int(slice(slice(source, insert, step.end), $0.range.location, $0.range.upperBound)) ?? 0 }
                let x = (old.first ?? 0) + dx, y = (old.count > 1 ? old[1] : 0) + dy
                return slice(source, 0, insert) + (x == 0 && y == 0 ? "" : ".offset(\(x), \(y)) \(marker)") + slice(source, marked.end, whole.length)
            }
            insert = step.end
        }
        return slice(source, 0, insert) + ".offset(\(dx), \(dy)) \(marker)" + slice(source, insert, whole.length)
    }
    public static func hasPreviewOffsets(in source: String) -> Bool { resettingOffsets(in: source) != source }
    /// The script with every offset the preview wrote removed; hand-written offsets stay.
    public static func resettingOffsets(in source: String) -> String {
        let pattern = #"\.offset\(\s*-?\d+\s*,\s*-?\d+\s*\)\s*/\* Yingxia preview \*/"#
        return (try? NSRegularExpression(pattern: pattern))?.stringByReplacingMatches(
            in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "") ?? source
    }
    private static func matches(_ pattern: String, in source: String, _ range: NSRange) -> [NSTextCheckingResult] {
        (try? NSRegularExpression(pattern: pattern))?.matches(in: source, range: range) ?? []
    }
    /// A match anchored at `place` (UTF-16 units, as NSRange counts): where it ends, and a captured word if asked.
    private static func matchAt(_ pattern: String, in source: String, _ place: Int, capture: Int = 0) -> (end: Int, word: String)? {
        let rest = slice(source, place, NSRange(source.startIndex..., in: source).length)
        guard let found = matches(#"\A"# + pattern, in: rest, NSRange(rest.startIndex..., in: rest)).first else { return nil }
        let word = capture > 0 ? slice(rest, found.range(at: capture).location, found.range(at: capture).upperBound) : ""
        return (place + found.range.length, word)
    }
    private static func slice(_ source: String, _ from: Int, _ to: Int) -> String {
        guard let range = Range(NSRange(location: from, length: to - from), in: source) else { return "" }
        return String(source[range])
    }
    /// Whether a place in the script is inside a string or comment, where a part's name is only words.
    private static func insideText(_ source: String, _ place: Int) -> Bool {
        let text = Array(slice(source, 0, place))
        var index = 0, quote: Character?, comment = false
        while index < text.count {
            if let quote {
                if text[index] == "\\" { index += 1 } else if text[index] == quote { quote = nil }
            } else if comment {
                if text[index] == "\n" { comment = false }
            } else if text[index] == "\"" || text[index] == "'" || text[index] == "`" { quote = text[index] }
            else if text[index] == "/", index + 1 < text.count, text[index + 1] == "/" { comment = true; index += 1 }
            else if text[index] == "/", index + 1 < text.count, text[index + 1] == "*" {
                index += 2
                while index + 1 < text.count, !(text[index] == "*" && text[index + 1] == "/") { index += 1 }
                if index + 1 >= text.count { return true }
                index += 1
            }
            index += 1
        }
        return quote != nil || comment
    }
}

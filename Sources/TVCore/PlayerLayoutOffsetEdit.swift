import Foundation

/// Writing a part's preview edits back into a player layout script (the editor's preview): a dragged or stepped
/// offset, a stepped scale, hiding it. Only the first call of the part is touched, and only a plain chain after it
/// (or after a lowercase helper wrapping it, as the template's `icon(Back(), …).glass(…)`); anything it can't place
/// returns nil and the script is left alone. Edits written here carry a marker, so a later edit changes them and
/// resetting removes only them, never a modifier written by hand (a marked scale or opacity multiplies a hand-written
/// one, as the engine multiplies both).
public enum PlayerLayoutOffsetEdit {
    private static let marker = "/* Yingxia preview */"
    /// A call's arguments, allowing two levels of nested calls (`SeekBar({…}).font(…)`, `.background(Gradient(…))`).
    private static let args = #"\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)"#
    /// Modifiers that take the room around the part: the edit goes before them, not after.
    private static let around: Set<String> = ["align", "topBar", "hidesWhileScrubbing", "keepsPlace", "animation"]

    public static func applying(part: String, dx: Int, dy: Int, to source: String) -> String? {
        let dx = min(2000, max(-2000, dx)), dy = min(2000, max(-2000, dy))
        if dx == 0, dy == 0 { return source }
        guard let current = marked(part: part, in: source) else { return nil }
        let x = current.x + dx, y = current.y + dy
        return editing(part: part, word: "offset", value: x == 0 && y == 0 ? nil : "\(x), \(y)", in: source)
    }
    /// The marked scale in tenths, held to 0.5–2.0; back at 1.0 the marked scale is removed.
    public static func settingScale(part: String, tenths: Int, to source: String) -> String? {
        let tenths = min(20, max(5, tenths))
        return editing(part: part, word: "scale", value: tenths == 10 ? nil : tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)", in: source)
    }
    /// Hiding writes a marked `.opacity(0)`; showing removes the marked opacity, whatever it says.
    public static func settingHidden(part: String, _ hidden: Bool, to source: String) -> String? {
        editing(part: part, word: "opacity", value: hidden ? "0" : nil, in: source)
    }
    /// What the preview has written for a part, for its inspector; nil when the part can't be placed.
    public static func marked(part: String, in source: String) -> (x: Int, y: Int, scale: Double, hidden: Bool)? {
        guard let chain = chain(part: part, in: source) else { return nil }
        func numbers(_ word: String) -> [Double] {
            guard let step = chain.steps.first(where: { $0.word == word && $0.markedEnd != nil }) else { return [] }
            let text = slice(source, step.start, step.end)
            return matches(#"-?\d+(?:\.\d+)?"#, in: text, NSRange(location: 0, length: step.end - step.start))
                .map { Double(slice(text, $0.range.location, $0.range.upperBound)) ?? 0 }
        }
        let offset = numbers("offset"), scale = numbers("scale"), opacity = numbers("opacity")
        return (Int(offset.first ?? 0), offset.count > 1 ? Int(offset[1]) : 0, scale.first ?? 1, opacity.first == 0)
    }
    /// The script with every marked edit of one part removed; nil when the part can't be placed.
    public static func resetting(part: String, in source: String) -> String? {
        guard chain(part: part, in: source) != nil else { return nil }
        return ["offset", "scale", "opacity"].reduce(source) { editing(part: part, word: $1, value: nil, in: $0) ?? $0 }
    }
    public static func hasPreviewEdits(in source: String) -> Bool { resettingPreviewEdits(in: source) != source }
    /// The script with every edit the preview wrote removed; hand-written modifiers stay.
    public static func resettingPreviewEdits(in source: String) -> String {
        let pattern = #"\.(?:offset\(\s*-?\d+\s*,\s*-?\d+\s*\)|scale\(\s*[\d.]+\s*\)|opacity\(\s*[\d.]+\s*\))\s*/\* Yingxia preview \*/"#
        return (try? NSRegularExpression(pattern: pattern))?.stringByReplacingMatches(
            in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "") ?? source
    }
    /// Replaces, removes (value nil) or appends the marked `word` modifier in the part's chain.
    private static func editing(part: String, word: String, value: String?, in source: String) -> String? {
        guard let chain = chain(part: part, in: source) else { return nil }
        let whole = NSRange(source.startIndex..., in: source).length
        if let step = chain.steps.first(where: { $0.word == word && $0.markedEnd != nil }) {
            return slice(source, 0, step.start) + (value.map { ".\(word)(\($0)) \(marker)" } ?? "") + slice(source, step.markedEnd!, whole)
        }
        guard let value else { return source }
        return slice(source, 0, chain.insert) + ".\(word)(\(value)) \(marker)" + slice(source, chain.insert, whole)
    }
    private struct Step { let word: String, start: Int, end: Int, markedEnd: Int? }
    /// The plain modifier chain after the part's first call, stopping before a modifier that takes the room around
    /// it, and where a new marked modifier goes (after the chain, and after a trailing marker).
    private static func chain(part: String, in source: String) -> (steps: [Step], insert: Int)? {
        guard !part.isEmpty, part.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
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
        var steps: [Step] = [], insert = end
        while let step = matchAt(#"\s*\.(\w+)\s*"# + args, in: source, insert, capture: 1) {
            if around.contains(step.word) { break }
            let marked = matchAt(#"\s*/\* Yingxia preview \*/"#, in: source, step.end)
            steps.append(Step(word: step.word, start: insert, end: step.end, markedEnd: marked?.end))
            insert = marked?.end ?? step.end
        }
        return (steps, insert)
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

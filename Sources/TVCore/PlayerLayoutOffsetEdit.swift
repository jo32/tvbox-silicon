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

/// Where a dragged part lands in the preview: its edges and centre snap to the canvas centre and edges and to
/// other parts' edges and centres within a few points (the guide line to draw comes back with it), and a move
/// near a multiple of eight points lands on it, so parts line up without stepping them one point at a time.
public enum PlayerLayoutSnap {
    public struct Frame: Equatable {
        public let x: Double, y: Double, width: Double, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
        var minX: Double { x }
        var midX: Double { x + width / 2 }
        var maxX: Double { x + width }
        var minY: Double { y }
        var midY: Double { y + height / 2 }
        var maxY: Double { y + height }
    }
    public static func snapped(dx: Double, dy: Double, frame: Frame, others: [Frame], canvasWidth: Double, canvasHeight: Double)
        -> (dx: Int, dy: Int, guideX: Double?, guideY: Double?) {
        let x = axis(dx, [frame.minX, frame.midX, frame.maxX], [0, canvasWidth / 2, canvasWidth] + others.flatMap { [$0.minX, $0.midX, $0.maxX] })
        let y = axis(dy, [frame.minY, frame.midY, frame.maxY], [0, canvasHeight / 2, canvasHeight] + others.flatMap { [$0.minY, $0.midY, $0.maxY] })
        return (Int(x.move.rounded()), Int(y.move.rounded()), x.guide, y.guide)
    }
    private static func axis(_ move: Double, _ anchors: [Double], _ lines: [Double]) -> (move: Double, guide: Double?) {
        var best: (adjust: Double, guide: Double)?
        for anchor in anchors {
            for line in lines {
                let adjust = line - (anchor + move)
                if abs(adjust) <= 6, best == nil || abs(adjust) < abs(best!.adjust) { best = (adjust, line) }
            }
        }
        if let best { return (move + best.adjust, best.guide) }
        let grid = (move / 8).rounded() * 8
        return (abs(move - grid) <= 3 ? grid : move, nil)
    }
}

/// Undo and redo for the preview's own edits, as before/after script snapshots. An undo only applies while the
/// script is still the edit's after state, so typing in the code in between can't be silently reverted; the
/// caller drops the history then. A new edit clears redo, and only the last fifty edits are kept.
public struct PlayerLayoutHistory {
    private var undone: [(before: String, after: String)] = []
    private var redone: [(before: String, after: String)] = []
    public init() {}
    public var canUndo: Bool { !undone.isEmpty }
    public var canRedo: Bool { !redone.isEmpty }
    public mutating func record(before: String, after: String) {
        guard before != after else { return }
        undone.append((before, after))
        if undone.count > 50 { undone.removeFirst() }
        redone = []
    }
    public mutating func undo(current: String) -> String? {
        guard let last = undone.last, last.after == current else { return nil }
        undone.removeLast(); redone.append(last)
        return last.before
    }
    public mutating func redo(current: String) -> String? {
        guard let last = redone.last, last.before == current else { return nil }
        redone.removeLast(); undone.append(last)
        return last.after
    }
}

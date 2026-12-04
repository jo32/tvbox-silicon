import Foundation

extension MusicLyrics {
    /// Apple lyric TTML uses absolute media times, including on nested syllable spans.
    public static func parseTTML(_ text: String, platform: MusicPlatform) -> MusicLyrics? {
        guard text.utf8.count <= 1_048_576,
              !text.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !text.localizedCaseInsensitiveContains("<!ENTITY") else { return nil }
        let reader = MusicTTMLReader()
        let parser = XMLParser(data: Data(text.utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), !reader.failed, let root = reader.root, root.name == "tt" else { return nil }
        let lines = root.lyricParagraphs().compactMap { $0.lyricLine() }
        guard !lines.isEmpty else { return nil }
        // Without a complete timeline, retain document order and show readable, unsynced lines.
        let synced = lines.allSatisfy { $0.timed }
        let ordered = synced ? lines.enumerated().sorted {
            $0.element.line.time == $1.element.line.time ? $0.offset < $1.offset : $0.element.line.time < $1.element.line.time
        }.map(\.element) : lines
        return MusicLyrics(lines: ordered.map(\.line), synced: synced, platform: platform)
    }

    /// NetEase's YRC carries absolute word starts and durations in milliseconds.
    static func parseYRC(_ text: String, platform: MusicPlatform) -> MusicLyrics? {
        guard text.utf8.count <= 1_048_576 else { return nil }
        var result: [MusicLyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let row = raw.trimmingCharacters(in: .whitespaces)
            guard row.hasPrefix("[") else { continue } // YRC also includes JSON credit records.
            let ns = row as NSString
            guard let header = yrcLine.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)),
                  let start = Double(ns.substring(with: header.range(at: 1))),
                  let duration = Double(ns.substring(with: header.range(at: 2))),
                  start.isFinite, duration.isFinite, (start + duration).isFinite else { return nil }
            // Credits can come untimed, as `[0,0](0,0,0) 作词 : …`: nothing to sing along to.
            if duration == 0 { continue }
            let range = NSRange(location: header.range.length, length: ns.length - header.range.length)
            let matches = yrcWord.matches(in: row, range: range)
            guard let first = matches.first, first.range.location == range.location else { return nil }
            var words: [MusicLyricWord] = []
            var punctuation = ""
            for (index, match) in matches.enumerated() {
                guard let begin = Double(ns.substring(with: match.range(at: 1))),
                      let length = Double(ns.substring(with: match.range(at: 2))), begin.isFinite, length.isFinite,
                      begin >= start, begin + length <= start + duration else { return nil }
                let textStart = NSMaxRange(match.range)
                let textEnd = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
                let token = ns.substring(with: NSRange(location: textStart, length: textEnd - textStart))
                // YRC marks punctuation with zero-length intervals. Attach it to a sung word instead of
                // dropping every line's word timing, or inventing a duration for the punctuation.
                if length == 0 { punctuation += token; continue }
                words.append(MusicLyricWord(time: begin / 1000, endTime: (begin + length) / 1000,
                                           text: punctuation + token))
                punctuation = ""
            }
            guard !words.isEmpty else { return nil }
            words[words.count - 1].text += punctuation
            // NetEase pads credits as ` 作词 : …`; the line starts at its first letter, as a TTML line does.
            words[0].text = words[0].text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
            words[words.count - 1].text = words[words.count - 1].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            words.removeAll { $0.text.isEmpty }
            let line = words.map(\.text).joined()
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result.append(MusicLyricLine(time: start / 1000, text: line, endTime: (start + duration) / 1000, words: words))
        }
        guard !result.isEmpty else { return nil }
        result = result.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map(\.element)
        return MusicLyrics(lines: result, synced: true, platform: platform)
    }

    private static let yrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\]")
    private static let yrcWord = try! NSRegularExpression(pattern: "\\((\\d+),(\\d+),\\d+\\)")

    func addingTranslation(_ text: String?) -> MusicLyrics {
        guard let text, let translated = Self.parse(text, platform: platform), translated.synced else { return self }
        let usable = translated.lines.filter { !$0.text.isEmpty && $0.text != "//" }
        var result = self
        for index in result.lines.indices where result.lines[index].translation == nil {
            let line = result.lines[index]
            if let match = usable.min(by: { abs($0.time - line.time) < abs($1.time - line.time) }),
               abs(match.time - line.time) < 0.35, match.text != line.text {
                result.lines[index].translation = match.text
            }
        }
        return result
    }
}

private final class MusicTTMLReader: NSObject, XMLParserDelegate {
    var root: MusicTTMLNode?
    var stack: [MusicTTMLNode] = []
    var failed = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        guard stack.count < 64 else { failed = true; parser.abortParsing(); return }
        let node = MusicTTMLNode(name: elementName.split(separator: ":").last.map(String.init) ?? elementName,
                                 attributes: attributeDict)
        if let parent = stack.last { parent.content.append(.node(node)) }
        else {
            guard root == nil, node.name == "tt" else { failed = true; parser.abortParsing(); return }
            let prefix = elementName.split(separator: ":").dropLast().first
            let namespace = attributeDict[prefix.map { "xmlns:" + String($0) } ?? "xmlns"]
            guard namespace == nil || namespace == "http://www.w3.org/ns/ttml" else {
                failed = true; parser.abortParsing(); return
            }
            root = node
        }
        stack.append(node)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let node = stack.last else { return }
        // XMLParser may split one text run (including entities) across multiple callbacks.
        if case .text(let previous) = node.content.last {
            node.content[node.content.count - 1] = .text(previous + string)
        } else { node.content.append(.text(string)) }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard let text = String(data: CDATABlock, encoding: .utf8) else { return }
        self.parser(parser, foundCharacters: text)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if !stack.isEmpty { stack.removeLast() }
    }
}

private final class MusicTTMLNode {
    enum Content { case text(String), node(MusicTTMLNode) }
    struct Fragment { var text: String; var time: Double?; var end: Double? }
    let name: String
    let attributes: [String: String]
    var content: [Content] = []

    init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }

    private var role: String { attributes.first { $0.key.split(separator: ":").last == "role" }?.value ?? "" }

    func lyricParagraphs(inBody: Bool = false) -> [MusicTTMLNode] {
        if name == "head" || name == "metadata" { return [] }
        if name == "p", inBody { return [self] }
        return content.flatMap { part -> [MusicTTMLNode] in
            guard case .node(let child) = part else { return [] }
            return child.lyricParagraphs(inBody: inBody || name == "body")
        }
    }

    /// Whitespace between pretty-printed XML tags is indentation, not a new syllable.
    private static func text(_ raw: String, preserve: Bool) -> String {
        if preserve { return raw }
        if let newline = raw.firstIndex(of: "\n"), raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Apple files put a space before a formatting newline between words, but no space when
            // wrapping between syllables of one word. Indentation after that newline is not sung text.
            return raw[..<newline].contains(where: { $0 == " " || $0 == "\t" }) ? " " : ""
        }
        return raw.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
    }

    private func fragments(time: Double? = nil, end: Double? = nil, preserve: Bool = false,
                           translation: inout String) -> [Fragment] {
        if role == "x-roman" || role == "x-romanization" || name == "metadata" { return [] }
        let preserve = attributes["xml:space"].map { $0 == "preserve" } ?? preserve
        var begin = time, finish = end
        if name == "span", attributes["begin"] != nil || attributes["end"] != nil || attributes["dur"] != nil {
            begin = attributes["begin"].flatMap(Self.seconds)
            finish = attributes["end"].flatMap(Self.seconds)
            if finish == nil, let begin, let duration = attributes["dur"].flatMap(Self.seconds) { finish = begin + duration }
        }
        var parts: [Fragment] = []
        for part in content {
            switch part {
            case .text(let raw): parts.append(Fragment(text: Self.text(raw, preserve: preserve), time: begin, end: finish))
            case .node(let node):
                if node.name == "br" { parts.append(Fragment(text: "\n", time: begin, end: finish)) }
                else { parts += node.fragments(time: begin, end: finish, preserve: preserve, translation: &translation) }
            }
        }
        if role == "x-translation" {
            translation += parts.map(\.text).joined()
            return []
        }
        return parts
    }

    func lyricLine() -> (line: MusicLyricLine, timed: Bool)? {
        var translation = ""
        let parts = fragments(translation: &translation)
        let text = parts.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let begin = attributes["begin"].flatMap(Self.seconds) ?? parts.compactMap(\.time).min()
        var end = attributes["end"].flatMap(Self.seconds)
        if end == nil, let begin, let duration = attributes["dur"].flatMap(Self.seconds) { end = begin + duration }
        if attributes["begin"] != nil && attributes["begin"].flatMap(Self.seconds) == nil { return nil }
        if attributes["end"] != nil && end == nil || attributes["dur"] != nil && attributes["dur"].flatMap(Self.seconds) == nil { return nil }
        if let begin, let end, end <= begin { return nil }
        var words: [MusicLyricWord] = [], pending = "", valid = true
        for part in parts where !part.text.isEmpty {
            if let start = part.time, let finish = part.end, finish > start,
               start >= (begin ?? 0), end.map({ finish <= $0 }) ?? true {
                if let last = words.last, last.time == start, last.endTime == finish {
                    words[words.count - 1].text += pending + part.text
                } else { words.append(MusicLyricWord(time: start, endTime: finish, text: pending + part.text)) }
                pending = ""
            } else if part.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !words.isEmpty { words[words.count - 1].text += part.text } else { pending += part.text }
            } else { valid = false }
        }
        if !words.isEmpty {
            words[0].text = words[0].text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
            words[words.count - 1].text = words[words.count - 1].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        valid = valid && !words.isEmpty && words.map(\.text).joined() == text
        let translated = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        return (MusicLyricLine(time: begin ?? 0, text: text, translation: translated.isEmpty ? nil : translated,
                               endTime: end, words: valid ? words : nil), begin != nil)
    }

    private static func seconds(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        var result: Double?
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 || parts.count == 3 {
            let values = parts.compactMap { Double($0) }
            guard values.count == parts.count, values.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  values.dropFirst().allSatisfy({ $0 < 60 }), values.dropLast().allSatisfy({ $0.rounded() == $0 }) else { return nil }
            result = values.reduce(0) { $0 * 60 + $1 }
        } else {
            for (unit, multiplier) in [("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0)] where text.hasSuffix(unit) {
                result = Double(text.dropLast(unit.count)).map { $0 * multiplier }
                break
            }
        }
        guard let result, result.isFinite, result >= 0 else { return nil }
        return result
    }
}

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
        let auxiliaries = root.linkedAuxiliaries()
        let lines = root.lyricParagraphs().flatMap { voice in
            voice.node.lyricLines(preserve: voice.preserve, agent: voice.agent,
                                  auxiliary: auxiliaries[voice.node.attribute("key") ?? ""] ?? .init())
        }
        guard !lines.isEmpty, !isPlaceholderOnly(lines.map { $0.line.text }) else { return nil }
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
        // One bad line must not cost the whole song its word timing: a word that merely crosses the
        // line's edge is clamped into it, and a line that cannot be read is skipped on its own.
        lineLoop: for raw in text.components(separatedBy: .newlines) {
            let row = raw.trimmingCharacters(in: .whitespaces)
            guard row.hasPrefix("[") else { continue } // YRC also includes JSON credit records.
            let ns = row as NSString
            guard let header = yrcLine.firstMatch(in: row, range: NSRange(location: 0, length: ns.length)),
                  let start = Double(ns.substring(with: header.range(at: 1))),
                  let duration = Double(ns.substring(with: header.range(at: 2))),
                  start.isFinite, duration.isFinite, (start + duration).isFinite else { continue }
            // Credits can come untimed, as `[0,0](0,0,0) 作词 : …`: nothing to sing along to.
            if duration == 0 { continue }
            let range = NSRange(location: header.range.length, length: ns.length - header.range.length)
            let matches = yrcWord.matches(in: row, range: range)
            guard let first = matches.first, first.range.location == range.location else { continue }
            var words: [MusicLyricWord] = []
            var punctuation = ""
            var previousBegin: Double?
            for (index, match) in matches.enumerated() {
                guard let begin = Double(ns.substring(with: match.range(at: 1))),
                      let length = Double(ns.substring(with: match.range(at: 2))), begin.isFinite, length.isFinite,
                      (begin + length).isFinite,
                      previousBegin.map({ begin >= $0 }) ?? true else { continue lineLoop }
                previousBegin = begin
                // Clamp into the line: providers round a word's end a millisecond past the line's, or
                // start the first word just before it. A sung word wholly outside the line is not a
                // rounding difference, so that line is skipped instead of inventing a place for it.
                let clampedBegin = max(begin, start)
                let clampedEnd = min(begin + length, start + duration)
                guard length == 0 || clampedEnd > clampedBegin else { continue lineLoop }
                let textStart = NSMaxRange(match.range)
                let textEnd = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
                let token = ns.substring(with: NSRange(location: textStart, length: textEnd - textStart))
                // YRC marks punctuation with zero-length intervals. Attach it to a sung word instead of
                // dropping every line's word timing, or inventing a duration for the punctuation.
                if length == 0 { punctuation += token; continue }
                words.append(MusicLyricWord(time: clampedBegin / 1000, endTime: clampedEnd / 1000,
                                           text: punctuation + token))
                punctuation = ""
            }
            guard !words.isEmpty else { continue }
            words[words.count - 1].text += punctuation
            // NetEase pads credits as ` 作词 : …`; the line starts at its first letter, as a TTML line does.
            words[0].text = words[0].text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
            words[words.count - 1].text = words[words.count - 1].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            words.removeAll { $0.text.isEmpty }
            let line = words.map(\.text).joined()
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            result.append(MusicLyricLine(time: start / 1000, text: line, endTime: (start + duration) / 1000, words: words))
        }
        guard !result.isEmpty, !isPlaceholderOnly(result.map(\.text)) else { return nil }
        result = result.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map(\.element)
        return MusicLyrics(lines: result, synced: true, platform: platform)
    }

    private static let yrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\]")
    private static let yrcWord = try! NSRegularExpression(pattern: "\\((\\d+),(\\d+),\\d+\\)")

    func addingTranslation(_ text: String?) -> MusicLyrics {
        addingAuxiliary(text, at: \.translation)
    }

    func addingRomanization(_ text: String?) -> MusicLyrics {
        addingAuxiliary(text, at: \.romanization)
    }

    private func addingAuxiliary(_ text: String?, at field: WritableKeyPath<MusicLyricLine, String?>) -> MusicLyrics {
        guard let text, let auxiliary = Self.parse(text, platform: platform), auxiliary.synced else { return self }
        let usable = auxiliary.lines.filter { !$0.text.isEmpty && $0.text != "//" && $0.isBackground != true }
        var result = self
        for index in result.lines.indices where result.lines[index][keyPath: field] == nil && result.lines[index].isBackground != true {
            let line = result.lines[index]
            if let match = usable.min(by: { abs($0.time - line.time) < abs($1.time - line.time) }),
               abs(match.time - line.time) < 0.35, match.text != line.text {
                result.lines[index][keyPath: field] = match.text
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
    struct Fragment {
        var text: String
        var time: Double?
        var end: Double?
        var preserve: Bool = false
        var valid: Bool = true
    }
    struct Voice {
        var node: MusicTTMLNode
        var preserve: Bool
        var agent: String?
        var fallbackBegin: Double? = nil
        var fallbackEnd: Double? = nil
    }
    struct Annotations {
        var translations: [String] = []
        var romanizations: [String] = []

        static func joined(_ values: [String]) -> String? {
            var seen = Set<String>()
            let unique = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
            return unique.isEmpty ? nil : unique.joined(separator: "\n")
        }
    }
    struct Auxiliary {
        var main = Annotations()
        var backgrounds: [Annotations] = []
    }
    let name: String
    let attributes: [String: String]
    var content: [Content] = []

    init(name: String, attributes: [String: String]) { self.name = name; self.attributes = attributes }

    func attribute(_ localName: String) -> String? {
        attributes.first { $0.key.split(separator: ":").last == Substring(localName) }?.value
    }
    private func hasRole(_ value: String) -> Bool {
        attribute("role")?.split(whereSeparator: { $0.isWhitespace }).contains(Substring(value)) ?? false
    }
    private var isRomanization: Bool { hasRole("x-roman") || hasRole("x-romanization") }
    private var isAnnotation: Bool { hasRole("x-translation") || isRomanization }
    private var hasValidTiming: Bool {
        for key in ["begin", "end", "dur"] where attributes[key] != nil {
            guard attributes[key].flatMap(Self.seconds) != nil else { return false }
        }
        if attributes["dur"].flatMap(Self.seconds) == 0 { return false }
        if let begin = attributes["begin"].flatMap(Self.seconds) {
            if let end = attributes["end"].flatMap(Self.seconds), end <= begin { return false }
            if let duration = attributes["dur"].flatMap(Self.seconds), !(begin + duration).isFinite { return false }
        }
        return true
    }
    private func preservesSpace(_ inherited: Bool) -> Bool {
        attributes["xml:space"].map { $0 == "preserve" } ?? inherited
    }
    private var children: [MusicTTMLNode] {
        content.compactMap { if case .node(let node) = $0 { return node }; return nil }
    }

    func lyricParagraphs(inBody: Bool = false, preserve: Bool = false, agent: String? = nil) -> [Voice] {
        if name == "head" || name == "metadata" { return [] }
        let preserve = preservesSpace(preserve), agent = attribute("agent") ?? agent
        if name == "p", inBody { return [Voice(node: self, preserve: preserve, agent: agent)] }
        return children.flatMap { $0.lyricParagraphs(inBody: inBody || name == "body", preserve: preserve, agent: agent) }
    }

    /// An x-bg container is a separate voice, with its own timing and auxiliary text.
    private func backgroundVoices(preserve: Bool, agent: String?, begin inheritedBegin: Double? = nil,
                                  end inheritedEnd: Double? = nil) -> [Voice] {
        guard hasValidTiming else { return [] }
        let preserve = preservesSpace(preserve), agent = attribute("agent") ?? agent
        let begin = attributes["begin"].flatMap(Self.seconds) ?? inheritedBegin
        let end = attributes["end"].flatMap(Self.seconds)
            ?? begin.flatMap { start in attributes["dur"].flatMap(Self.seconds).map { start + $0 } } ?? inheritedEnd
        if let end, !end.isFinite || (begin.map { end <= $0 } ?? false) { return [] }
        return children.flatMap { node -> [Voice] in
            guard !node.isAnnotation, node.name != "metadata" else { return [] }
            if node.hasRole("x-bg") {
                return [Voice(node: node, preserve: node.preservesSpace(preserve), agent: node.attribute("agent") ?? agent,
                              fallbackBegin: begin, fallbackEnd: end)]
            }
            return node.backgroundVoices(preserve: preserve, agent: agent, begin: begin, end: end)
        }
    }

    /// Apple Music stores auxiliary tracks in head/metadata and links them through itunes:key.
    func linkedAuxiliaries() -> [String: Auxiliary] {
        var result: [String: Auxiliary] = [:]
        collectLinkedAuxiliaries(inHead: false, romanized: nil, preserve: false, into: &result)
        return result
    }

    private func collectLinkedAuxiliaries(inHead: Bool, romanized: Bool?, preserve: Bool,
                                          into result: inout [String: Auxiliary]) {
        guard name != "body" else { return }
        let inHead = inHead || name == "head", preserve = preservesSpace(preserve)
        let romanized = name == "translation" ? false : name == "transliteration" ? true : romanized
        if inHead, name == "text", let key = attributes["for"], let romanized {
            var auxiliary = result[key] ?? Auxiliary()
            let text = plainText(preserve: preserve)
            let backgrounds = backgroundVoices(preserve: preserve, agent: nil)
            while auxiliary.backgrounds.count < backgrounds.count { auxiliary.backgrounds.append(Annotations()) }
            if romanized { auxiliary.main.romanizations.append(text) }
            else { auxiliary.main.translations.append(text) }
            for (index, voice) in backgrounds.enumerated() {
                let text = voice.node.plainText(preserve: voice.preserve)
                if romanized { auxiliary.backgrounds[index].romanizations.append(text) }
                else { auxiliary.backgrounds[index].translations.append(text) }
            }
            result[key] = auxiliary
            return
        }
        for child in children {
            child.collectLinkedAuxiliaries(inHead: inHead, romanized: romanized, preserve: preserve, into: &result)
        }
    }

    /// Whitespace between pretty-printed XML tags is indentation, not a new syllable.
    private static func text(_ raw: String, preserve: Bool) -> String {
        if preserve { return raw }
        if let newline = raw.firstIndex(of: "\n"), raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Keep the existing Apple-file convention: a space before a formatting newline separates words.
            return raw[..<newline].contains(where: { $0 == " " || $0 == "\t" }) ? " " : ""
        }
        return raw.replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
    }

    private func plainText(preserve: Bool) -> String {
        let preserve = preservesSpace(preserve)
        // Ruby readings annotate the base text; they are never a second sung copy of it.
        if ["text", "textContainer", "delimiter"].contains(attribute("ruby") ?? "") { return "" }
        return content.map { part in
            switch part {
            case .text(let raw): return Self.text(raw, preserve: preserve)
            case .node(let node):
                if node.hasRole("x-bg") || node.name == "metadata" { return "" }
                return node.name == "br" ? "\n" : node.plainText(preserve: preserve)
            }
        }.joined()
    }

    private func rubyNodes(_ value: String) -> [MusicTTMLNode] {
        if attribute("ruby") == value { return [self] }
        return children.flatMap { $0.rubyNodes(value) }
    }

    private func fragments(time: Double? = nil, end: Double? = nil, preserve: Bool = false,
                           includeBackground: Bool = false, valid: Bool = true, annotations: inout Annotations) -> [Fragment] {
        if name == "metadata" || hasRole("x-bg") && !includeBackground { return [] }
        let preserve = preservesSpace(preserve), valid = valid && hasValidTiming
        if isAnnotation {
            let text = plainText(preserve: preserve)
            if isRomanization { annotations.romanizations.append(text) }
            else { annotations.translations.append(text) }
            return []
        }
        var begin = time, finish = end
        if name == "span" {
            if let raw = attributes["begin"] { begin = Self.seconds(raw) }
            if let raw = attributes["end"] { finish = Self.seconds(raw) }
            else if let raw = attributes["dur"] { finish = begin.flatMap { start in Self.seconds(raw).map { start + $0 } } }
        }
        if attribute("ruby") == "container" {
            let base = rubyNodes("base").map { $0.plainText(preserve: preserve) }.joined()
            let readings = rubyNodes("text")
            // Parent spans may cover an entire background phrase. Prefer this base's own
            // readings before inherited times so adjacent ruby bases stay separate syllables.
            let ownRubyBegin: Double? = attributes["begin"].flatMap(Self.seconds)
            let readingBegins: [Double] = readings.compactMap { reading -> Double? in
                reading.attributes["begin"].flatMap(Self.seconds)
            }
            let rubyBegin: Double? = ownRubyBegin ?? readingBegins.min() ?? begin
            var rubyEnd: Double? = attributes["end"].flatMap(Self.seconds)
            if rubyEnd == nil, let start = rubyBegin, let duration = attributes["dur"].flatMap(Self.seconds) {
                rubyEnd = start + duration
            }
            if rubyEnd == nil {
                let readingEnds: [Double] = readings.compactMap { reading -> Double? in
                    if let end = reading.attributes["end"].flatMap(Self.seconds) { return end }
                    guard let start = reading.attributes["begin"].flatMap(Self.seconds),
                          let duration = reading.attributes["dur"].flatMap(Self.seconds) else { return nil }
                    return start + duration
                }
                rubyEnd = readingEnds.max()
            }
            rubyEnd = rubyEnd ?? finish
            if !base.isEmpty {
                return [Fragment(text: base, time: rubyBegin, end: rubyEnd, preserve: preserve,
                                 valid: valid && readings.allSatisfy { $0.hasValidTiming })]
            }
        }
        if ["text", "textContainer", "delimiter"].contains(attribute("ruby") ?? "") { return [] }
        return content.flatMap { part -> [Fragment] in
            switch part {
            case .text(let raw):
                return [Fragment(text: Self.text(raw, preserve: preserve), time: begin, end: finish, preserve: preserve, valid: valid)]
            case .node(let node):
                if node.name == "br" { return [Fragment(text: "\n", time: begin, end: finish, preserve: preserve, valid: valid)] }
                return node.fragments(time: begin, end: finish, preserve: preserve, valid: valid, annotations: &annotations)
            }
        }
    }

    func lyricLines(preserve: Bool, agent: String?, auxiliary: Auxiliary) -> [(line: MusicLyricLine, timed: Bool)] {
        // A malformed parent interval cannot supply a valid fallback for any of its voices.
        guard hasValidTiming else { return [] }
        let isBackground = hasRole("x-bg")
        var result: [(line: MusicLyricLine, timed: Bool)] = []
        if let line = lyricLine(preserve: preserve, agent: agent, isBackground: isBackground, annotations: auxiliary.main) {
            result.append(line)
        }
        for (index, voice) in backgroundVoices(preserve: preserve, agent: agent).enumerated() {
            let annotations = index < auxiliary.backgrounds.count ? auxiliary.backgrounds[index] : Annotations()
            if let line = voice.node.lyricLine(preserve: voice.preserve, agent: voice.agent, isBackground: true,
                                               fallbackBegin: voice.fallbackBegin, fallbackEnd: voice.fallbackEnd, annotations: annotations) {
                result.append(line)
            }
        }
        return result
    }

    private func lyricLine(preserve: Bool, agent: String?, isBackground: Bool, fallbackBegin: Double? = nil,
                           fallbackEnd: Double? = nil, annotations: Annotations) -> (line: MusicLyricLine, timed: Bool)? {
        guard hasValidTiming else { return nil }
        var annotations = annotations
        var parts = fragments(preserve: preserve, includeBackground: isBackground, annotations: &annotations)
        // Trim formatting at the line edges without discarding explicitly preserved whitespace.
        for index in parts.indices {
            if parts[index].preserve { break }
            parts[index].text = parts[index].text.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
            if !parts[index].text.isEmpty { break }
        }
        for index in parts.indices.reversed() {
            if parts[index].preserve { break }
            parts[index].text = parts[index].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if !parts[index].text.isEmpty { break }
        }
        let text = parts.map(\.text).joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // A background voice uses its own syllables, even when it starts before or finishes after the main voice.
        let timedParts = parts.filter(\.valid)
        let begin = attributes["begin"].flatMap(Self.seconds) ?? timedParts.compactMap(\.time).min() ?? fallbackBegin
        var end = attributes["end"].flatMap(Self.seconds)
        if end == nil, let begin, let duration = attributes["dur"].flatMap(Self.seconds) { end = begin + duration }
        end = end ?? timedParts.compactMap(\.end).max() ?? fallbackEnd
        if let end, !end.isFinite || (begin.map { end <= $0 } ?? false) { return nil }
        var words: [MusicLyricWord] = [], pending = "", valid = true
        for part in parts where !part.text.isEmpty {
            if part.valid, let start = part.time, let finish = part.end, start.isFinite, finish.isFinite, finish > start,
               start >= (begin ?? 0), end.map({ finish <= $0 }) ?? true,
               words.last.map({ start >= $0.time }) ?? true {
                if let last = words.last, last.time == start, last.endTime == finish {
                    words[words.count - 1].text += pending + part.text
                } else { words.append(MusicLyricWord(time: start, endTime: finish, text: pending + part.text)) }
                pending = ""
            } else if part.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !words.isEmpty { words[words.count - 1].text += part.text } else { pending += part.text }
            } else { valid = false }
        }
        valid = valid && !words.isEmpty && words.map(\.text).joined() == text
        var line = MusicLyricLine(time: begin ?? 0, text: text, translation: Annotations.joined(annotations.translations),
                                  endTime: end, words: valid ? words : nil)
        line.romanization = Annotations.joined(annotations.romanizations)
        line.isBackground = isBackground ? true : nil
        line.agent = attribute("agent") ?? agent
        return (line, begin != nil)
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
        } else if parts.count == 1 {
            // AMLL's native format uses bare seconds (including decimals); retain TTML unit forms too.
            result = Double(text)
            if result == nil {
                for (unit, multiplier) in [("ms", 0.001), ("h", 3600.0), ("m", 60.0), ("s", 1.0)] where text.hasSuffix(unit) {
                    result = Double(text.dropLast(unit.count)).map { $0 * multiplier }
                    break
                }
            }
        }
        guard let result, result.isFinite, result >= 0 else { return nil }
        return result
    }
}

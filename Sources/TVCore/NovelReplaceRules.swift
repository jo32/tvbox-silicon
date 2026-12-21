import Foundation

/// One Legado replace rule (`BookSource.replaceRule` entry, github.com/gedoor/legado `ReplaceRule`): a literal or
/// regular-expression substitution applied in order to a chapter's title and paragraphs (#3221).
public struct NovelReplaceRule: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var isEnabled: Bool
    public var isRegex: Bool
    public var pattern: String
    public var replacement: String
    public var id: String { name + "\u{1F}" + pattern + "\u{1F}" + replacement + "\u{1F}" + (isRegex ? "r" : "l") }

    public init(name: String = "", isEnabled: Bool = true, isRegex: Bool = false, pattern: String, replacement: String = "") {
        self.name = name; self.isEnabled = isEnabled; self.isRegex = isRegex
        self.pattern = pattern; self.replacement = replacement
    }
}

/// Legado book sources carry a `replaceRule` list for scrubbing ads and other junk out of a chapter's text (#3221).
/// The rules are read from the source's JSON (a JSON array string, or an array object), kept in order, and applied to
/// the chapter's title and every paragraph when it is shown, never to the saved copy. Disabled rules, invalid regular
/// expressions and rules that break `Limits` are skipped; a rule with no pattern does nothing.
public enum NovelReplaceRules {
    /// The source's enabled text replacement rules, parsed from its JSON text. Empty when the source has none or the
    /// field isn't readable.
    public static func rules(fromSourceJSON json: String) -> [NovelReplaceRule] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["replaceRule"] else { return [] }
        return rules(from: raw)
    }

    /// Rules from a `replaceRule` value as Legado writes it: usually a string holding a JSON array, but some lists
    /// write the array (or a single rule object) directly.
    public static func rules(from raw: Any) -> [NovelReplaceRule] {
        let value: Any
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) else { return [] }
            value = parsed
        } else {
            value = raw
        }
        let objects: [[String: Any]]
        if let array = value as? [Any] { objects = array.compactMap { $0 as? [String: Any] } }
        else if let single = value as? [String: Any] { objects = [single] }
        else { return [] }
        return objects.compactMap { object in
            let pattern = text(object["pattern"]) ?? ""
            guard !pattern.isEmpty else { return nil }
            // Older lists wrote `enabled`; current Legado writes `isEnabled`. A missing switch means enabled.
            let enabled = flag(object["isEnabled"]) ?? flag(object["enabled"]) ?? true
            guard enabled else { return nil }
            let regex = flag(object["isRegex"]) ?? false
            return NovelReplaceRule(name: text(object["name"]) ?? "", isEnabled: enabled, isRegex: regex,
                                    pattern: pattern, replacement: text(object["replacement"]) ?? "")
        }
    }

    /// Parses a `replaceRule` JSON string on its own (the form most lists write).
    public static func parse(_ raw: String) -> [NovelReplaceRule] {
        rules(from: raw)
    }

    /// How far one chapter's cleanup may go (#3221). A source's rules are untrusted: a regular expression can
    /// backtrack for minutes, and a rule that matches the empty string can grow the text without end.
    public struct Limits: Sendable {
        /// One rule over the whole chapter. A rule still running at this point is dropped and the text it was given
        /// is kept.
        public var perRule: Duration
        /// All the rules over one chapter. Rules not reached in time are skipped.
        public var perChapter: Duration
        /// The cleaned chapter may be at most `growth` times the length of the text the source gave...
        public var growth: Int
        /// ...and never more than this many characters (UTF-16) longer than it.
        public var extra: Int

        public init(perRule: Duration = .milliseconds(100), perChapter: Duration = .seconds(1), growth: Int = 2, extra: Int = 64 * 1024) {
            self.perRule = perRule; self.perChapter = perChapter; self.growth = growth; self.extra = extra
        }

        public static let standard = Limits()

        /// The longest the cleaned text may be, for a chapter of `length` characters.
        func longest(_ length: Int) -> Int { min(length * growth, length + extra) }
    }

    /// Why a rule was left out of a chapter's cleanup.
    public enum Skip: String, Sendable, Equatable {
        /// Its regular expression doesn't compile.
        case invalid
        /// It ran past `perRule`, or the chapter ran past `perChapter`.
        case timedOut
        /// Its result was longer than `Limits.longest`.
        case tooLong
        /// It left a chapter that had text with none.
        case emptied
    }

    /// A rule left out of a chapter's cleanup, and why.
    public struct Skipped: Sendable, Equatable {
        public var name: String
        public var reason: Skip
    }

    public struct Outcome: Sendable {
        public var content: NovelContent
        /// The rules left out, in order. Each is also written to the diagnostics log.
        public var skipped: [Skipped]
    }

    /// The chapter as it is shown: the rules applied in order to its title and paragraphs, within `limits`.
    ///
    /// The `content` given is never changed: callers keep the source's text as the saved copy and clean it each
    /// time it is shown, so a bad rule never costs the chapter. A rule that fails a limit is skipped and the text it
    /// was given goes on to the next rule; illustration markers are left alone.
    public static func cleaned(_ content: NovelContent, rules: [NovelReplaceRule], limits: Limits = .standard,
                               clock: () -> ContinuousClock.Instant = { ContinuousClock.now }) -> Outcome {
        let rules = rules.filter { $0.isEnabled && !$0.pattern.isEmpty }
        guard !rules.isEmpty else { return Outcome(content: content, skipped: []) }
        var title = content.title
        var paragraphs = content.paragraphs
        let original = length(title, paragraphs)
        let longest = limits.longest(original)
        let chapterEnd = clock() + limits.perChapter
        var skipped: [Skipped] = []
        func skip(_ rule: NovelReplaceRule, _ reason: Skip) {
            skipped.append(Skipped(name: rule.name, reason: reason))
            Diagnostics.shared.record(.info, "novel", "replace rule skipped (\(reason.rawValue)): \(rule.name.isEmpty ? rule.pattern : rule.name)")
        }
        for rule in rules {
            let start = clock()
            guard start < chapterEnd else { skip(rule, .timedOut); continue }
            guard let matcher = compiled(rule) else { skip(rule, .invalid); continue }
            var pass = Pass(regex: matcher.regex, template: matcher.template, deadline: min(start + limits.perRule, chapterEnd),
                            budget: longest - length(title, paragraphs))
            guard let newTitle = pass.run(title, clock: clock) else { skip(rule, pass.failure ?? .timedOut); continue }
            var newParagraphs: [String] = []
            newParagraphs.reserveCapacity(paragraphs.count)
            var failed = false
            for paragraph in paragraphs {
                if NovelContent.isImageMarker(paragraph) { newParagraphs.append(paragraph); continue }
                guard let next = pass.run(paragraph, clock: clock) else { failed = true; break }
                newParagraphs.append(next)
            }
            if failed { skip(rule, pass.failure ?? .timedOut); continue }
            let hadText = hasText(title, paragraphs)
            if hadText, !hasText(newTitle, newParagraphs) { skip(rule, .emptied); continue }
            title = newTitle
            paragraphs = newParagraphs
        }
        var copy = content
        copy.title = title
        copy.paragraphs = paragraphs
        return Outcome(content: copy, skipped: skipped)
    }

    /// `cleaned(_:rules:limits:clock:)`'s chapter alone.
    public static func apply(_ rules: [NovelReplaceRule], to content: NovelContent, limits: Limits = .standard) -> NovelContent {
        cleaned(content, rules: rules, limits: limits).content
    }

    /// One rule's run over one chapter: every piece of text it changes counts against the same deadline and the same
    /// room left to grow.
    private struct Pass {
        let regex: NSRegularExpression
        let template: String
        let deadline: ContinuousClock.Instant
        /// How many more characters the chapter may gain under this rule.
        var budget: Int
        private(set) var failure: Skip?

        init(regex: NSRegularExpression, template: String, deadline: ContinuousClock.Instant, budget: Int) {
            self.regex = regex; self.template = template; self.deadline = deadline; self.budget = budget
        }

        /// The text with the rule applied, or nil when the rule ran out of time or room. `.reportProgress` has the
        /// matcher call back while it works on a long match, so a backtracking pattern is stopped too.
        mutating func run(_ text: String, clock: () -> ContinuousClock.Instant) -> String? {
            guard failure == nil else { return nil }
            guard !text.isEmpty else { return text }
            if clock() >= deadline { failure = .timedOut; return nil }
            let source = text as NSString
            var output = ""
            var last = 0
            var grown = 0
            var failed: Skip?
            // Copies for the matcher's callback, so it doesn't capture this mutating pass.
            let matcher = regex, replacing = template, end = deadline, room = budget
            matcher.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(location: 0, length: source.length)) { match, _, stop in
                if clock() >= end { failed = .timedOut; stop.pointee = true; return }
                guard let match else { return }
                let replacement = matcher.replacementString(for: match, in: text, offset: 0, template: replacing)
                grown += (replacement as NSString).length - match.range.length
                if grown > room { failed = .tooLong; stop.pointee = true; return }
                output += source.substring(with: NSRange(location: last, length: match.range.location - last))
                output += replacement
                last = match.range.location + match.range.length
            }
            if let failed { failure = failed; return nil }
            budget -= grown
            output += source.substring(from: last)
            return output
        }
    }

    private static func compiled(_ rule: NovelReplaceRule) -> (regex: NSRegularExpression, template: String)? {
        if rule.isRegex {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (regex, template(rule.replacement))
        }
        // A literal rule goes through the same matcher, so it is held to the same limits.
        guard let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: rule.pattern)) else { return nil }
        return (regex, NSRegularExpression.escapedTemplate(for: rule.replacement))
    }

    private static func length(_ title: String, _ paragraphs: [String]) -> Int {
        paragraphs.reduce((title as NSString).length) { $0 + ($1 as NSString).length }
    }

    private static func hasText(_ title: String, _ paragraphs: [String]) -> Bool {
        let blank = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return !blank(title) || paragraphs.contains { !NovelContent.isImageMarker($0) && !blank($0) }
    }

    /// Converts a Java/Legado replacement (`$1` for a captured group, as in `String.replaceAll`) to the ICU template
    /// `NSRegularExpression` takes: group references stay `$n`/`${name}`, a backslash or a lone dollar is escaped so
    /// it stays literal.
    static func template(_ replacement: String) -> String {
        var output = ""
        let characters = Array(replacement)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                output += "\\\\"
                index += 1
            } else if character == "$", index + 1 < characters.count,
                      characters[index + 1].isNumber || characters[index + 1] == "{" {
                output.append("$")
                index += 1
            } else if character == "$" {
                output += "\\$"
                index += 1
            } else {
                output.append(character)
                index += 1
            }
        }
        return output
    }

    private static func text(_ value: Any?) -> String? {
        switch value {
        case let text as String: text
        case let number as NSNumber: number.stringValue
        default: nil
        }
    }

    private static func flag(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

public extension NovelSource {
    /// The source's enabled replace rules (#3221), parsed from its JSON when asked.
    var replaceRules: [NovelReplaceRule] { NovelReplaceRules.rules(fromSourceJSON: json) }
}

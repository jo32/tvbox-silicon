import Foundation

/// One reader-side replacement rule ("Replace & Purify"). Applied only to chapter text the reader shows, never to
/// the source's search or chapter-fetch payload, so a bad rule cannot break browsing or chapter lookup.
public struct NovelPurifyRule: Codable, Hashable, Identifiable, Sendable {
    public enum Target: String, Codable, Sendable {
        case body, title
    }

    public var id: String
    public var name: String
    /// Text to match, or a regular expression when `usesRegex` is on.
    public var pattern: String
    /// What matches become; empty deletes them (e.g. ads).
    public var replacement: String
    public var usesRegex: Bool
    public var appliesToBody: Bool
    public var appliesToTitle: Bool
    /// User-defined grouping label, only shown in the rule list.
    public var group: String
    /// Semicolon-separated full book titles or book-source URLs; empty means every book.
    public var scope: String
    /// Semicolon-separated full book titles or book-source URLs the rule must skip.
    public var excludeScope: String
    /// Upper bound for one rule's run on a single paragraph or title, in milliseconds.
    public var timeoutMs: Int
    public var enabled: Bool

    public static let defaultTimeoutMs = 3000
    public static let timeoutRange = 100...30000
    public static let maxPatternLength = 4000

    public init(id: String = UUID().uuidString, name: String = "", pattern: String = "", replacement: String = "",
                usesRegex: Bool = false, appliesToBody: Bool = true, appliesToTitle: Bool = false,
                group: String = "", scope: String = "", excludeScope: String = "",
                timeoutMs: Int = NovelPurifyRule.defaultTimeoutMs, enabled: Bool = true) {
        self.id = id; self.name = name; self.pattern = pattern; self.replacement = replacement
        self.usesRegex = usesRegex; self.appliesToBody = appliesToBody; self.appliesToTitle = appliesToTitle
        self.group = group; self.scope = scope; self.excludeScope = excludeScope
        self.timeoutMs = Self.clampTimeout(timeoutMs); self.enabled = enabled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { ((try? c.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
        func flag(_ key: CodingKeys, default value: Bool) -> Bool {
            (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? value
        }
        id = text(.id).isEmpty ? UUID().uuidString : text(.id)
        name = text(.name); pattern = text(.pattern); replacement = text(.replacement)
        usesRegex = flag(.usesRegex, default: false)
        appliesToBody = flag(.appliesToBody, default: true)
        appliesToTitle = flag(.appliesToTitle, default: false)
        group = text(.group); scope = text(.scope); excludeScope = text(.excludeScope)
        timeoutMs = Self.clampTimeout((try? c.decodeIfPresent(Int.self, forKey: .timeoutMs)) ?? NovelPurifyRule.defaultTimeoutMs)
        enabled = flag(.enabled, default: true)
    }

    public static func clampTimeout(_ value: Int) -> Int {
        min(timeoutRange.upperBound, max(timeoutRange.lowerBound, value))
    }

    public var clampedTimeoutMs: Int { Self.clampTimeout(timeoutMs) }

    public var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? pattern : trimmed
    }

    /// Why this rule cannot be saved, or nil when it is good.
    public var validationError: String? {
        guard !pattern.isEmpty else { return L10n.text("Enter text to match.") }
        guard pattern.count <= Self.maxPatternLength else { return L10n.text("The match text is too long.") }
        guard appliesToBody || appliesToTitle else { return L10n.text("Choose at least one target.") }
        if usesRegex {
            do { _ = try regex() }
            catch { return L10n.text("That regular expression isn't valid.") }
        }
        return nil
    }

    public func regex() throws -> NSRegularExpression {
        try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    /// Semicolon-separated values, also accepting full-width semicolons and newlines from pasted rules.
    public static func split(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == ";" || $0 == "；" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public func applies(to target: Target) -> Bool {
        switch target {
        case .body: return appliesToBody
        case .title: return appliesToTitle
        }
    }

    /// Scope is a list of full book titles or book-source URLs. An empty scope matches every book.
    public func scopeMatches(_ book: NovelBook) -> Bool {
        let excluded = Self.split(excludeScope)
        if !excluded.isEmpty, Self.matches(any: excluded, book: book) { return false }
        let included = Self.split(scope)
        return included.isEmpty || Self.matches(any: included, book: book)
    }

    private static func matches(any values: [String], book: NovelBook) -> Bool {
        let wanted = Set(values.map { normalize($0) })
        return [book.name, book.sourceKey, book.url].contains { wanted.contains(normalize($0)) }
    }

    private static func normalize(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.lowercased()
    }

    /// Foundation's replacement template uses `\1`; imported rules often use Legado's `$1`.
    public func foundationTemplate() -> String {
        guard usesRegex else { return replacement }
        let chars = Array(replacement)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "$", i + 1 < chars.count, ("0"..."9").contains(chars[i + 1]) {
                var j = i + 1
                while j < chars.count, j - i <= 2, ("0"..."9").contains(chars[j]) { j += 1 }
                out.append("\\")
                out.append(contentsOf: chars[i + 1..<j])
                i = j
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }
}

/// What one pass of the engine did; empty failure lists mean every rule ran cleanly.
public struct NovelPurifyOutcome: Equatable, Sendable {
    public var text: String
    public var timedOutRules: [String]
    public var invalidRules: [String]

    public init(text: String, timedOutRules: [String] = [], invalidRules: [String] = []) {
        self.text = text; self.timedOutRules = timedOutRules; self.invalidRules = invalidRules
    }
}

/// Runs enabled, in-scope replacement rules in order on reader-visible text. Pure value logic: no network, no UI,
/// no shared state, so it can be unit-tested and reused by paged, scroll and read-aloud text alike.
public enum NovelPurifyEngine {
    public static func apply(_ content: NovelContent, rules: [NovelPurifyRule], book: NovelBook) -> NovelContent {
        let active = rules.filter { $0.enabled && $0.scopeMatches(book) }
        guard !active.isEmpty else { return content }
        let titleRules = active.filter { $0.applies(to: .title) }
        let bodyRules = active.filter { $0.applies(to: .body) }
        guard !titleRules.isEmpty || !bodyRules.isEmpty else { return content }
        let title = titleRules.isEmpty ? content.title : apply(content.title, rules: titleRules).text
        let paragraphs = bodyRules.isEmpty ? content.paragraphs : content.paragraphs.map { paragraph in
            // A picture placeholder is a private-use UTF-16 unit that keeps bookmark offsets intact; never touch it.
            NovelContent.isImageMarker(paragraph) ? paragraph : apply(paragraph, rules: bodyRules).text
        }
        return NovelContent(title: title, paragraphs: paragraphs, images: content.images)
    }

    public static func apply(_ text: String, rules: [NovelPurifyRule]) -> NovelPurifyOutcome {
        guard !rules.isEmpty, !text.isEmpty else {
            return NovelPurifyOutcome(text: text)
        }
        var current = text
        var timedOut: [String] = []
        var invalid: [String] = []
        for rule in rules {
            guard rule.enabled, !rule.pattern.isEmpty else { continue }
            let start = Date()
            let deadline = start.addingTimeInterval(Double(rule.clampedTimeoutMs) / 1000.0)
            if rule.usesRegex {
                do {
                    let regex = try rule.regex()
                    let ns = current as NSString
                    let full = NSRange(location: 0, length: ns.length)
                    let template = rule.foundationTemplate()
                    var replacements: [(NSRange, String)] = []
                    var stopped = false
                    // .reportProgress invokes the block during matching, so a slow pattern can be abandoned
                    // at the rule's own timeout instead of freezing the reader.
                    regex.enumerateMatches(in: current, options: [.reportProgress], range: full) { match, _, stop in
                        guard let match else { return }
                        if Date() > deadline { stopped = true; stop.pointee = true; return }
                        let expanded = regex.replacementString(for: match, in: current, offset: 0,
                                                               templateAttributes: nil, error: nil)
                        replacements.append((match.range, expanded ?? template))
                    }
                    if stopped {
                        timedOut.append(rule.displayName)
                        continue
                    }
                    if !replacements.isEmpty {
                        let mutable = NSMutableString(string: current)
                        for (range, value) in replacements.reversed()
                            where range.location + range.length <= mutable.length {
                            mutable.replaceCharacters(in: range, with: value)
                        }
                        current = mutable as String
                    }
                } catch {
                    invalid.append(rule.displayName)
                }
            } else {
                current = current.replacingOccurrences(of: rule.pattern, with: rule.replacement)
                if Date() > deadline { timedOut.append(rule.displayName) }
            }
        }
        return NovelPurifyOutcome(text: current, timedOutRules: timedOut, invalidRules: invalid)
    }
}

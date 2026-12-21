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
/// the chapter's title and every paragraph. Disabled rules and invalid regular expressions are skipped; a rule with
/// no pattern does nothing.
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

    /// Applies the enabled rules in order to one piece of text.
    public static func applying(_ rules: [NovelReplaceRule], to text: String) -> String {
        guard !rules.isEmpty, !text.isEmpty else { return text }
        var result = text
        for rule in rules where rule.isEnabled && !rule.pattern.isEmpty {
            if rule.isRegex {
                guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: []) else {
                    Diagnostics.shared.record(.info, "novel", "replace rule skipped (invalid regex): \(rule.name)")
                    continue
                }
                let template = Self.template(rule.replacement)
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
            } else {
                result = result.replacingOccurrences(of: rule.pattern, with: rule.replacement)
            }
        }
        return result
    }

    /// Applies the rules to a chapter's title and every paragraph, keeping the images and other fields.
    public static func apply(_ rules: [NovelReplaceRule], to content: NovelContent) -> NovelContent {
        guard !rules.isEmpty else { return content }
        var copy = content
        copy.title = applying(rules, to: content.title)
        copy.paragraphs = content.paragraphs.map { applying(rules, to: $0) }
        return copy
    }

    /// A chapter's title and paragraphs with the rules applied.
    public static func apply(_ rules: [NovelReplaceRule], title: String, paragraphs: [String]) -> (title: String, paragraphs: [String]) {
        guard !rules.isEmpty else { return (title, paragraphs) }
        return (applying(rules, to: title), paragraphs.map { applying(rules, to: $0) })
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

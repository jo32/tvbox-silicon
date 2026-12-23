import Foundation

/// The ordered replacement rules, saved under `Novels/purify-rules.json`. Order is the order they run in, so the
/// array itself is the source of truth and `revision` tells an open reader when to repurify its cached chapters.
public final class NovelPurifyStore: @unchecked Sendable {
    public static let shared = NovelPurifyStore()

    public struct ImportResult: Equatable, Sendable {
        public var added: Int
        /// Short human-readable reasons for the entries that were skipped, at most a few shown by the UI.
        public var skipped: [String]
    }

    private static let maxImport = 2000
    private let lock = NSLock()
    private let root: URL
    private var file: URL { root.appendingPathComponent("purify-rules.json") }
    private var rules: [NovelPurifyRule]
    private var generation = 0

    /// `root` is the Novels section's folder; tests pass their own.
    public init(root: URL = NovelLibrary.root) {
        self.root = root
        self.rules = (try? JSONDecoder().decode([NovelPurifyRule].self,
                                                from: Data(contentsOf: root.appendingPathComponent("purify-rules.json")))) ?? []
    }

    public var revision: Int { lock.withLock { generation } }
    public func snapshot() -> [NovelPurifyRule] { lock.withLock { rules } }

    public func save(_ rules: [NovelPurifyRule]) {
        lock.withLock {
            self.rules = rules
            generation += 1
            saveLocked()
        }
    }

    public func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(snapshot())
    }

    /// Imports rules from an exported JSON file, a Legado `replaceRules` object, or `pattern=>replacement` lines.
    /// Existing rules are kept and the imported ones are appended; invalid entries are reported, never silently lost.
    public func importData(_ data: Data) -> ImportResult {
        let parsed = Self.parse(data)
        guard !parsed.entries.isEmpty else {
            return ImportResult(added: 0, skipped: parsed.skipped.isEmpty ? [L10n.text("No rules were found in that file.")] : parsed.skipped)
        }
        return lock.withLock {
            var accepted: [NovelPurifyRule] = []
            var skipped = parsed.skipped
            for (index, candidate) in parsed.entries.enumerated() {
                if accepted.count >= Self.maxImport {
                    skipped.append(L10n.text("Only the first %lld rules can be imported.", Self.maxImport))
                    break
                }
                if let error = candidate.validationError {
                    skipped.append(L10n.text("Rule %lld: %@", index + 1, error))
                    continue
                }
                var rule = candidate
                rule.id = UUID().uuidString
                rule.enabled = true
                accepted.append(rule)
            }
            guard !accepted.isEmpty else { return ImportResult(added: 0, skipped: skipped) }
            rules += accepted
            generation += 1
            saveLocked()
            return ImportResult(added: accepted.count, skipped: skipped)
        }
    }

    private func saveLocked() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rules).write(to: file, options: .atomic)
        } catch {
            Diagnostics.shared.record(.warning, "novel", "purify rules save failed: \(error)")
        }
    }

    private struct Parsed {
        var entries: [NovelPurifyRule] = []
        var skipped: [String] = []
    }

    private static func parse(_ data: Data) -> Parsed {
        var result = Parsed()
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            return parseLines(text, into: &result)
        }
        if let array = json as? [[String: Any]] {
            add(array, legacyRegex: false, into: &result)
            return result
        }
        if let object = json as? [String: Any] {
            if let rules = object["rules"] as? [[String: Any]] {
                add(rules, legacyRegex: false, into: &result)
                return result
            }
            // Legado's book source stores `replaceRules` as a JSON string of {rule, replacement} objects.
            if let raw = object["replaceRules"] as? String, let data = raw.data(using: .utf8),
               let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                add(list, legacyRegex: true, into: &result)
                return result
            }
            if let list = object["replaceRules"] as? [[String: Any]] {
                add(list, legacyRegex: true, into: &result)
                return result
            }
        }
        result.skipped.append(L10n.text("That file isn't a supported rule format."))
        return result
    }

    private static func add(_ list: [[String: Any]], legacyRegex: Bool, into result: inout Parsed) {
        for dict in list {
            var normalized = dict
            if normalized["pattern"] == nil, let rule = normalized.removeValue(forKey: "rule") {
                normalized["pattern"] = rule
            }
            if normalized["replacement"] == nil, let replacement = normalized.removeValue(forKey: "replace") {
                normalized["replacement"] = replacement
            }
            if legacyRegex, normalized["usesRegex"] == nil { normalized["usesRegex"] = true }
            guard let data = try? JSONSerialization.data(withJSONObject: normalized),
                  let rule = try? JSONDecoder().decode(NovelPurifyRule.self, from: data) else {
                result.skipped.append(L10n.text("One rule could not be read."))
                continue
            }
            result.entries.append(rule)
        }
    }

    private static func parseLines(_ text: String, into result: inout Parsed) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("//") else { continue }
            let parts: [String]
            if trimmed.contains("=>") {
                parts = trimmed.components(separatedBy: "=>").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            } else {
                parts = trimmed.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            guard parts.count >= 1, !parts[0].isEmpty else { continue }
            result.entries.append(NovelPurifyRule(name: parts[0], pattern: parts[0],
                                                  replacement: parts.count > 1 ? parts[1] : "",
                                                  usesRegex: true))
        }
    }
}

import Foundation

/// The last availability check of one Legado book source, kept across launches so the viewer can find and clear dead
/// sources (#8840). A source answered the probe once -> `valid`; its search threw -> `invalid` with why and when.
public struct NovelSourceHealth: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case valid, invalid
    }
    /// `bookSourceUrl`, the same key `NovelSources` uses.
    public var key: String
    public var state: State
    public var checkedAt: Date
    /// Why the source failed, in plain words; nil for a source that answered.
    public var reason: String?
    public var id: String { key }

    public init(key: String, state: State, checkedAt: Date = Date(), reason: String? = nil) {
        self.key = key; self.state = state; self.checkedAt = checkedAt; self.reason = reason
    }

    public static func valid(key: String, at date: Date = Date()) -> NovelSourceHealth {
        NovelSourceHealth(key: key, state: .valid, checkedAt: date)
    }

    public static func invalid(key: String, reason: String, at date: Date = Date()) -> NovelSourceHealth {
        NovelSourceHealth(key: key, state: .invalid, checkedAt: date, reason: reason)
    }

    /// A failure in words fit for a row: one line, at most `maxLength` characters.
    public static func reason(from error: Error, maxLength: Int = 200) -> String {
        let text = error.localizedDescription
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return L10n.text("No reason given.") }
        return String(text.prefix(maxLength))
    }
}

/// The last check of every source, saved under `Novels/source-health.json`. Results are kept in memory while a batch
/// runs and written to disk at intervals and when it finishes, so checking thousands of sources does not rewrite the
/// file on every answer.
public final class NovelSourceHealthStore: @unchecked Sendable {
    public static let shared = NovelSourceHealthStore()

    private let lock = NSLock()
    private let root: URL
    private var file: URL { root.appendingPathComponent("source-health.json") }
    private var results: [String: NovelSourceHealth]

    /// `root` is the Novels section's folder; tests pass their own.
    public init(root: URL = NovelLibrary.root) {
        self.root = root
        results = (try? JSONDecoder().decode([String: NovelSourceHealth].self, from: Data(contentsOf: root.appendingPathComponent("source-health.json")))) ?? [:]
    }

    public func result(for key: String) -> NovelSourceHealth? { lock.withLock { results[key] } }
    public func snapshot() -> [String: NovelSourceHealth] { lock.withLock { results } }

    public func record(_ result: NovelSourceHealth) { lock.withLock { results[result.key] = result } }

    /// Removes the results of deleted sources so they don't linger in the file.
    public func forget(keys: [String]) {
        lock.withLock {
            for key in keys { results[key] = nil }
            saveLocked()
        }
    }

    public func clear() {
        lock.withLock { results = [:]; saveLocked() }
    }

    public func save() { lock.withLock { saveLocked() } }

    private func saveLocked() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(results) { try? data.write(to: file, options: .atomic) }
    }

    /// Counts valid, invalid and unchecked sources among `keys`.
    public func summary(for keys: [String]) -> (valid: Int, invalid: Int, unchecked: Int) {
        lock.withLock {
            var valid = 0, invalid = 0, unchecked = 0
            for key in keys {
                switch results[key]?.state {
                case .valid: valid += 1
                case .invalid: invalid += 1
                case nil: unchecked += 1
                }
            }
            return (valid, invalid, unchecked)
        }
    }
}

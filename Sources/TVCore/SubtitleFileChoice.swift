import Foundation

/// A subtitle file the viewer picked from a source's results, kept for the episode it was picked for (#6044): the
/// next time that episode plays, the file is fetched again instead of looked for again. What the source said about
/// the file is kept, not the file: a source's address is often signed and short-lived, so the file is asked for
/// once more, as the search would have.
public enum SubtitleFileChoiceStore {
    /// The episodes remembered. These are the viewer's own picks, so a handful is plenty, and the record stays
    /// small next to the library it is kept in.
    public static let limit = 40
    static let key = "subtitleFileChoices.v1"

    private struct Entry: Codable {
        var candidate: SubtitleCandidate
        /// When it was picked, so the oldest go first.
        var at: Date
    }

    /// The file picked for `scope` last, if one was.
    public static func choice(for scope: String?, _ defaults: UserDefaults = .standard) -> SubtitleCandidate? {
        guard let scope, !scope.isEmpty else { return nil }
        return entries(defaults)[scope]?.candidate
    }

    /// Keeps `candidate` for `scope`, or forgets the one kept when it is nil. `scope` is the episode's own, the one
    /// its skip times are kept under.
    public static func remember(_ candidate: SubtitleCandidate?, for scope: String?, _ defaults: UserDefaults = .standard) {
        guard let scope, !scope.isEmpty else { return }
        var kept = entries(defaults)
        if let candidate {
            kept[scope] = Entry(candidate: candidate, at: Date())
            // The oldest go first: a viewer picking one per episode for months keeps the recent ones.
            if kept.count > limit {
                for key in kept.sorted(by: { $0.value.at < $1.value.at }).prefix(kept.count - limit).map(\.key) {
                    kept.removeValue(forKey: key)
                }
            }
        } else {
            guard kept.removeValue(forKey: scope) != nil else { return }
        }
        save(kept, defaults)
    }

    private static func entries(_ defaults: UserDefaults) -> [String: Entry] {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return kept
    }

    private static func save(_ kept: [String: Entry], _ defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(kept) else { return }
        defaults.set(data, forKey: key)
    }
}

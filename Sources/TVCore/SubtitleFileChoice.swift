import Foundation

/// A subtitle file the viewer picked from a source's results, kept for the episode it was picked for (#6044): the
/// next time that episode plays, the file is fetched again instead of looked for again. What the source said about
/// the file is kept, not the file: a source's address is often signed and short-lived, so the file is asked for
/// once more, as the search would.
public enum SubtitleFileChoiceStore {
    /// The episodes remembered. These are the viewer's own picks, so a handful is plenty, and the record stays
    /// small next to the library it is kept in.
    public static let limit = 40
    static let key = "subtitleFileChoices.v1"

    private struct Entry: Codable {
        /// Nil is an explicit Off for one episode, so it does not fall back to the title's earlier pick. Optional
        /// decoding also keeps records written before this per-episode key was added readable.
        var candidate: SubtitleCandidate?
        /// When it was picked, so the oldest go first.
        var at: Date
    }

    /// The file picked for `episode` of `scope` last, if one was. A pick saved before episodes were kept apart is
    /// keyed by the title alone and still serves every episode that has no pick of its own.
    public static func choice(for scope: String?, episode: String? = nil, _ defaults: UserDefaults = .standard) -> SubtitleCandidate? {
        guard let scope, !scope.isEmpty else { return nil }
        let kept = entries(defaults)
        if let episode, !episode.isEmpty, let own = kept[episodeKey(scope, episode: episode)] {
            return own.candidate
        }
        guard let title = kept[scope] else { return nil }
        return title.candidate
    }

    /// Keeps `candidate` for `episode` of `scope`, or forgets the one kept when it is nil. `scope` is the title's
    /// own, the one its skip times are kept under; `episode` tells the files of a folder or the episodes of a show
    /// apart. Off is kept as its own record so it hides the title's pick without deleting it.
    public static func remember(_ candidate: SubtitleCandidate?, for scope: String?, episode: String? = nil,
                                _ defaults: UserDefaults = .standard) {
        guard let scope, !scope.isEmpty else { return }
        var kept = entries(defaults)
        let own = episode.flatMap { $0.isEmpty ? nil : episodeKey(scope, episode: $0) }
        if let candidate {
            kept[own ?? scope] = Entry(candidate: candidate, at: Date())
        } else if let own {
            guard kept[own] == nil else { return }
            kept[own] = Entry(candidate: nil, at: Date())
        } else {
            guard kept.removeValue(forKey: scope) != nil else { return }
        }
        // The oldest go first: a viewer picking one per episode for months keeps the recent ones.
        if kept.count > limit {
            for key in kept.sorted(by: { $0.value.at < $1.value.at }).prefix(kept.count - limit).map(\.key) {
                kept.removeValue(forKey: key)
            }
        }
        save(kept, defaults)
    }

    private static func entries(_ defaults: UserDefaults) -> [String: Entry] {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return kept
    }

    /// JSON, as skip settings are keyed, so identifiers containing delimiters cannot collide.
    private static func episodeKey(_ scope: String, episode: String) -> String {
        String(data: try! JSONEncoder().encode([scope, episode]), encoding: .utf8)!
    }

    private static func save(_ kept: [String: Entry], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: key) }
    }
}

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

    /// What tells a title's files apart, given the playing one's id and name. A source that lists one film's qualities as
    /// its episodes ("720P", "1080P 超清专线") plays the same film in each, so they share the title's pick (#8217).
    public static func episode(id: String?, name: String?) -> String? {
        guard let name, namesOnlyQuality(name) else { return id }
        return nil
    }

    static func namesOnlyQuality(_ name: String) -> Bool {
        let quality = "(?:(?:2160|1440|1080|720|540|480|360|240)[pi]?|[248]k|fhd|uhd|hd|sd|hdr|bd|超清|高清|标清|標清|全高清|蓝光|藍光|原画|原畫|流畅|流暢|极速|極速)"
        let rest = name.lowercased().replacingOccurrences(of: quality, with: "#", options: .regularExpression)
        guard rest.contains("#") else { return false }
        return rest.replacingOccurrences(of: "(?:专线|專線|线路|線路|画质|畫質|版|[#\\s·._()（）\\[\\]|/+-])", with: "", options: .regularExpression).isEmpty
    }

    private struct Entry: Codable {
        var candidate: SubtitleCandidate
        /// When it was picked, so the oldest go first.
        var at: Date
        /// The viewer went back to the video's own subtitles, or to none, after `candidate`: nothing to bring back.
        var off: Bool?
    }

    /// The file picked for `episode` of `scope` last, if one was. A pick saved before episodes were kept apart is
    /// keyed by the title alone and serves only a video without an episode: which episode it was picked for is not
    /// known, and bringing it back on every episode was the fault this key fixes.
    public static func choice(for scope: String?, episode: String? = nil, _ defaults: UserDefaults = .standard) -> SubtitleCandidate? {
        guard let key = entryKey(scope, episode: episode) else { return nil }
        let kept = entries(defaults)
        if let entry = kept[key] { return entry.off == true ? nil : entry.candidate }
        // A cached episode whose source left the subscription plays under an offline scope
        // (`tvbox-offline://…`), while the pick was kept under the subscription's address: the same
        // source and video under another address is the same title (#10484), as history folds it.
        guard let title = offlineTitle(scope) else { return nil }
        return kept.filter { key, entry in
            entry.off != true && sameTitle(key, title: title, episode: episode)
        }.max(by: { $0.value.at < $1.value.at })?.value.candidate
    }

    /// The most recent pick for another episode of `scope` (#8637): the source and language the viewer
    /// settled on for this show, so the next episode can ask that source again instead of starting the
    /// search over. A pick keyed by the title alone (before episodes were kept apart) does not count:
    /// which episode it was for is not known. Nil once the viewer turned the show's file off, in this episode or
    /// after the last pick.
    public static func latestChoice(for scope: String?, excluding episode: String?,
                                    _ defaults: UserDefaults = .standard) -> SubtitleCandidate? {
        guard let scope, !scope.isEmpty else { return nil }
        let kept = entries(defaults)
        if let own = entryKey(scope, episode: episode), kept[own]?.off == true { return nil }
        if let latest = latest(in: kept, scope: scope, excluding: episode) {
            return latest.off == true ? nil : latest.candidate
        }
        // As `choice`: an offline scope finds the title's picks kept under its old address (#10484).
        guard let title = offlineTitle(scope) else { return nil }
        let same = kept.filter { key, _ in sameTitle(key, title: title, episode: nil, anyEpisode: true) }
        let latest = same.filter { key, _ in !sameTitle(key, title: title, episode: episode) }
            .max(by: { $0.value.at < $1.value.at })?.value
        guard let latest, latest.off != true else { return nil }
        // Off for this episode under the old address, after that pick, still turns it off here.
        let ownOff = same.filter { key, entry in entry.off == true && sameTitle(key, title: title, episode: episode) }
            .map(\.value.at).max()
        guard ownOff.map({ $0 < latest.at }) ?? true else { return nil }
        return latest.candidate
    }

    /// The source and video an offline scope names, or nil for any other scope: only a cached
    /// episode's scope is bridged to the address its pick was kept under, nothing else rescopes.
    private static func offlineTitle(_ scope: String?) -> [String]? {
        guard let scope, let parts = try? JSONDecoder().decode([String].self, from: Data(scope.utf8)),
              parts.count == 3, parts[0].hasPrefix("tvbox-offline://") else { return nil }
        return [parts[1], parts[2]]
    }

    /// Whether a kept entry's key names `title` (source and video, whatever address) and, unless
    /// `anyEpisode`, exactly `episode` (a title-wide key only for a video without an episode).
    private static func sameTitle(_ key: String, title: [String], episode: String?, anyEpisode: Bool = false) -> Bool {
        let scope: String, keptEpisode: String?
        if let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)), parts.count == 2 {
            scope = parts[0]; keptEpisode = parts[1]
        } else {
            scope = key; keptEpisode = nil
        }
        guard let parts = try? JSONDecoder().decode([String].self, from: Data(scope.utf8)),
              parts.count == 3, [parts[1], parts[2]] == title else { return false }
        if anyEpisode { return keptEpisode != nil }
        return keptEpisode == episode || (keptEpisode == nil && (episode == nil || episode?.isEmpty == true))
    }

    private static func latest(in kept: [String: Entry], scope: String, excluding episode: String?) -> Entry? {
        kept.filter { key, _ in
            guard let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)),
                  parts.count == 2, parts[0] == scope else { return false }
            return parts[1] != episode
        }
        .max(by: { $0.value.at < $1.value.at })?.value
    }

    /// The file among a source's results that carries `previous` on to the episode `hint` asks for (#8637): one that
    /// says it is this episode, in the language picked before. A result that names no episode could be any.
    public static func match(in candidates: [SubtitleCandidate], continuing previous: SubtitleCandidate, hint: SubtitleHint) -> SubtitleCandidate? {
        guard let wanted = hint.episode else { return nil }
        return candidates.first { candidate in
            let named = SubtitleMatch.episode(candidate.title)
            let season = candidate.season ?? named?.season
            return candidate.provider == previous.provider && !candidate.forced
                && (candidate.episode ?? named?.number) == wanted
                && (season == nil || hint.season == nil || season == hint.season)
                && (previous.language.isEmpty || candidate.language.isEmpty || TrackLanguage.related(candidate.language, previous.language))
        }
    }

    /// Keeps `candidate` for `episode` of `scope`, or forgets the one kept when it is nil: a show with picks then
    /// notes that this episode's is off, so an earlier episode's doesn't come back (`latestChoice`). `scope` is the title's
    /// own, the one its skip times are kept under; `episode` tells the files of a folder or the episodes of a show
    /// apart.
    public static func remember(_ candidate: SubtitleCandidate?, for scope: String?, episode: String? = nil,
                                _ defaults: UserDefaults = .standard) {
        guard let key = entryKey(scope, episode: episode) else { return }
        var kept = entries(defaults)
        if let candidate {
            kept[key] = Entry(candidate: candidate, at: Date())
        } else {
            let own = kept.removeValue(forKey: key)
            // An offline scope's pick may live under the title's old address (`choice`): turning it
            // off here still needs its own record, or the fallback brings it straight back.
            let bridged = offlineTitle(scope).flatMap { title in
                kept.filter { key, entry in entry.off != true && sameTitle(key, title: title, episode: episode) }
                    .max(by: { $0.value.at < $1.value.at })?.value
            }
            if let scope, let episode, !episode.isEmpty,
               let last = own ?? bridged ?? latest(in: kept, scope: scope, excluding: episode) {
                kept[key] = Entry(candidate: last.candidate, at: Date(), off: true)
            } else if own == nil { return }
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

    /// The title's scope alone, or with the episode as JSON (as skip settings are keyed), so identifiers containing
    /// delimiters cannot collide.
    private static func entryKey(_ scope: String?, episode: String?) -> String? {
        guard let scope, !scope.isEmpty else { return nil }
        guard let episode, !episode.isEmpty else { return scope }
        guard let data = try? JSONEncoder().encode([scope, episode]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ kept: [String: Entry], _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: key) }
    }
}

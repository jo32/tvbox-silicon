import Foundation

/// Playback History → Sources in History: one line for a show watched on more than one source (#5069, #6972). Someone
/// who switches source partway through a show (the first one stalled, or lacked an episode) had a line for each source
/// tried, all of the same show. On by default; off shows every source's line, as before. Kept in the profile's
/// defaults, as the history's other source choices are (`HiddenHistorySources`).
public enum HistorySourceMerging {
    public static let key = "history.mergesSourceCopies"

    public static func isOn(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }

    public static func set(_ on: Bool, in defaults: UserDefaults) { defaults.set(on, forKey: key) }
}

/// Folding is display only, as one line per title is (#2862): no entry is removed, changed or synced differently, so
/// turning it off, or another device without it, shows every line again. A line removed by the viewer takes the
/// lines it stood for with it (`foldedCopies`), so an older source's line doesn't come back in its place.
extension PlaybackHistory {
    /// The longest name read for a show: titles of cloud-drive and forum posts run on, and nothing past this decides
    /// which show a line is of.
    nonisolated static let showNameLimit = 160

    /// NSCache locks for itself.
    private nonisolated(unsafe) static let showKeys: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4000
        return cache
    }()

    /// The show a history line is of, whatever source it was watched on: its name as search groups a work's copies
    /// (`SearchTitleGroups.workKey`: case, width, Traditional or Simplified, and tags such as 4K or 国语 don't count, a
    /// later season stays its own show). Nil for lines that never fold: Cloud Files and podcasts, whose names are files
    /// and episodes, listening sources, whose songs share names across artists, and a name with nothing to match.
    nonisolated static func showKey(_ context: PlaybackHistoryContext) -> String? {
        guard context.sourceKey != CloudFiles.sourceKey, context.sourceKey != PodcastLibrary.sourceKey,
              !AudioSources.isCandidate(name: context.sourceName, api: "") else { return nil }
        let name = String(context.videoName.prefix(showNameLimit))
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // The key takes several regular expressions, and every line asks for its own each time the history changes.
        if let known = showKeys.object(forKey: name as NSString) { return known as String }
        guard let key = SearchTitleGroups.workKey(name) else { return nil }
        showKeys.setObject(key as NSString, forKey: name as NSString)
        return key
    }

    /// The line whose cover a Cloud Files line can show: the same show watched from a source that gave one. A drive's
    /// folder has no picture of its own, and a new show may not be on TMDB yet (#11908). Not for a later season, whose
    /// cover is another.
    public nonisolated static func coverLine(for context: PlaybackHistoryContext, in lines: [PlaybackHistoryEntry]) -> PlaybackHistoryContext? {
        guard context.sourceKey == CloudFiles.sourceKey, context.poster == nil else { return nil }
        let name = MediaName(context.videoName, isFile: false)
        guard name.isTitle, (name.season ?? 1) <= 1, let key = SearchTitleGroups.workKey(name.title) else { return nil }
        return lines.first { line in
            guard line.context.poster != nil, showKey(line.context) == key else { return false }
            guard let year = name.year, let other = showYear(line.context.year) else { return true }
            return abs(year - other) <= 1
        }?.context
    }

    /// The year a line's source gives its show: "2014", "2014-05-01", "2014年". Nil when it gives none.
    nonisolated static func showYear(_ text: String?) -> Int? {
        guard let text = text?.prefix(32), let match = text.firstMatch(of: /(?:19|20)\d{2}/) else { return nil }
        return Int(match.output)
    }

    /// `lines` (newest first) grouped by show, each group newest first, the groups in the order of their newest line.
    /// Two lines of one name are the same show unless both give a year and the years are more than one apart: sources
    /// often disagree by a year (the premiere here or abroad), and a remake is further away, as in `crossSourcePosition`.
    nonisolated static func showGroups(_ lines: [PlaybackHistoryEntry]) -> [[PlaybackHistoryEntry]] {
        var groups: [[PlaybackHistoryEntry]] = []
        var years: [Int?] = []
        var byShow: [String: [Int]] = [:]
        for line in lines {
            guard let show = showKey(line.context) else {
                groups.append([line]); years.append(nil); continue
            }
            let year = showYear(line.context.year)
            let same = byShow[show]?.first { index in
                guard let year, let known = years[index] else { return true }
                return abs(known - year) <= 1
            }
            if let same {
                groups[same].append(line)
                if years[same] == nil { years[same] = year }
            } else {
                byShow[show, default: []].append(groups.count)
                groups.append([line]); years.append(year)
            }
        }
        return groups
    }

    /// `lines` (newest first, one per title) with each show once, in the place of its newest line: that line, unless
    /// only an older one `opens` (its source is on this device), then that one, as `oneLinePerTitle` chooses.
    nonisolated static func oneLinePerShow(_ lines: [PlaybackHistoryEntry],
                                           opens: ((PlaybackHistoryContext) -> Bool)?) -> [PlaybackHistoryEntry] {
        let groups = showGroups(lines)
        guard groups.count < lines.count else { return lines }
        return groups.compactMap { group in
            guard let newest = group.first else { return nil }
            guard group.count > 1, let opens, !opens(newest.context) else { return newest }
            return group.first { opens($0.context) } ?? newest
        }
    }

    /// The ids of `ids` and of the lines each stood for when shows were folded: the other lines of its show in `lines`,
    /// the history as `visibleEntries` lists it unfolded. Only those: a line of the show from a hidden source wasn't
    /// folded into it and stays. With `since`, a line watched before then stays too, as Clear Recent History keeps it.
    public nonisolated static func foldedCopies(of ids: Set<String>, in lines: [PlaybackHistoryEntry], since: Date? = nil) -> Set<String> {
        guard !ids.isEmpty else { return ids }
        var copies = ids
        for group in showGroups(lines) where group.count > 1 && group.contains(where: { ids.contains($0.id) }) {
            for line in group where since.map({ line.updatedAt >= $0 }) ?? true { copies.insert(line.id) }
        }
        return copies
    }
}

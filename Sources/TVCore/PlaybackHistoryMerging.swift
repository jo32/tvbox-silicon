import Foundation

/// Preference for Playback History (#8581): one card per film with its sources inside, or the original
/// one-row-per-record list. Both views read the same saved records, so switching never removes history.
public enum HistoryMergeByFilm {
    public static let key = "playbackHistory.mergeByFilm"
    public static let defaultValue = true
}

/// One playback source's latest record inside a merged film card.
public struct MergedHistorySource: Identifiable, Hashable, Sendable {
    /// The source line's identity: its subscription address, source key and film id (or the drive, for Cloud Files).
    public let id: String
    public let sourceName: String
    public let entry: PlaybackHistoryEntry
    /// How many saved records of this film came from this source.
    public let recordCount: Int
    /// Whether this source holds the film's most recently watched record.
    public let isMostRecent: Bool
    /// Whether the card shows this source's progress and resumes it by default.
    public let isPreferred: Bool
    public var progress: Double { entry.progress }
}

/// A film watched through one or more sources, newest first (#8581).
public struct MergedHistoryGroup: Identifiable, Hashable, Sendable {
    /// The film identity: normalized title and compatible release year.
    public let id: String
    public let title: String
    /// Every saved record of this film, newest first.
    public let entries: [PlaybackHistoryEntry]
    /// One row per source, newest first, holding that source's most recent record.
    public let sources: [MergedHistorySource]
    /// The record the card shows and resumes by default: the furthest unfinished progress among `sources`.
    public let preferred: PlaybackHistoryEntry
    /// The film's most recently watched record.
    public let mostRecent: PlaybackHistoryEntry
    public var sourceCount: Int { sources.count }
    public var updatedAt: Date { mostRecent.updatedAt }
    public var progress: Double { preferred.progress }
    /// A poster from any of the film's records, preferring the one on the default source.
    public var poster: URL? {
        preferred.context.poster ?? entries.lazy.compactMap(\.context.poster).first
    }
}

/// Groups saved history records by film so switching lines no longer scatters one title across many rows (#8581).
/// Titles are compared after `TitleMatch.normalize`, so case, spacing, punctuation and Traditional/Simplified
/// characters agree; years within one year of each other are treated as the same release, while a remake
/// several years apart stays its own card. Sources with no year join the newest known year of that title.
public enum PlaybackHistoryMerger {
    /// Groups `entries` (in any order) by film identity. Groups and their records are newest first.
    public static func groups(_ entries: [PlaybackHistoryEntry]) -> [MergedHistoryGroup] {
        guard !entries.isEmpty else { return [] }
        let sorted = entries.sorted { $0.updatedAt > $1.updatedAt }
        var byTitle: [String: [PlaybackHistoryEntry]] = [:]
        for entry in sorted {
            let normalized = TitleMatch.normalize(entry.context.videoName)
            let key = normalized.isEmpty
                ? "raw:\(entry.id)" // Untitled records stay individual rows instead of collapsing together.
                : normalized
            byTitle[key, default: []].append(entry)
        }
        // Stable title order, with each group in the place of its newest record.
        let titleKeys = byTitle.keys.sorted { lhs, rhs in
            guard let l = byTitle[lhs]?.first?.updatedAt, let r = byTitle[rhs]?.first?.updatedAt else { return lhs < rhs }
            return l > r
        }
        var result: [MergedHistoryGroup] = []
        for key in titleKeys {
            guard let lines = byTitle[key] else { continue }
            let representative = releaseYear(lines.first?.context.year)
            var byYear: [String: [PlaybackHistoryEntry]] = [:]
            var yearKeys: [String] = []
            for entry in lines {
                let year = releaseYear(entry.context.year)
                let bucket: String
                if let year, let representative, abs(year - representative) > 1 {
                    bucket = "\(key)#\(year)"
                } else {
                    bucket = "\(key)#\(representative ?? 0)"
                }
                if byYear[bucket] == nil { yearKeys.append(bucket) }
                byYear[bucket, default: []].append(entry)
            }
            for bucket in yearKeys {
                guard let records = byYear[bucket] else { continue }
                result.append(makeGroup(id: bucket, title: records[0].context.videoName, entries: records))
            }
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func makeGroup(id: String, title: String, entries: [PlaybackHistoryEntry]) -> MergedHistoryGroup {
        var slotIDs: [String] = []
        var slots: [String: MergedHistorySource] = [:]
        var counts: [String: Int] = [:]
        for entry in entries {
            let key = sourceKey(entry.context)
            counts[key, default: 0] += 1
            guard slots[key] == nil else { continue }
            slotIDs.append(key)
            slots[key] = MergedHistorySource(id: key, sourceName: entry.context.sourceName, entry: entry,
                                             recordCount: 0, isMostRecent: false, isPreferred: false)
        }
        // The card's default progress and the highlighted row always name the same source.
        let preferred = preferred(entries: slotIDs.compactMap { slots[$0]?.entry })
        let mostRecent = entries[0]
        let sources = slotIDs.compactMap { key -> MergedHistorySource? in
            guard var slot = slots[key] else { return nil }
            slot.recordCount = counts[key] ?? 1
            slot.isMostRecent = slot.entry.id == mostRecent.id
            slot.isPreferred = slot.entry.id == preferred.id
            return slot
        }
        return MergedHistoryGroup(id: id, title: title, entries: entries, sources: sources,
                                  preferred: preferred, mostRecent: mostRecent)
    }

    /// The furthest unfinished record, newest first on a tie; when everything is finished, the newest one.
    /// A finished or whole-title-watched record starts over when resumed, so it must not hide an unfinished one.
    private static func preferred(entries: [PlaybackHistoryEntry]) -> PlaybackHistoryEntry {
        let unfinished = entries.filter { !$0.isWatched && !$0.completed }
        let candidates = unfinished.isEmpty ? entries : unfinished
        return candidates.max { lhs, rhs in
            if lhs.progress != rhs.progress { return lhs.progress < rhs.progress }
            return lhs.updatedAt < rhs.updatedAt
        } ?? entries[0]
    }

    /// One saved line per source and subscription address, so switching subscriptions or sources adds a row
    /// rather than overwriting the previous one.
    private static func sourceKey(_ context: PlaybackHistoryContext) -> String {
        if context.sourceKey == CloudFiles.sourceKey { return "cloud|\(context.episodeFlag)" }
        return "\(context.origin.absoluteString)|\(context.sourceKey)|\(context.videoID)"
    }

    private static func releaseYear(_ text: String?) -> Int? {
        guard let match = text?.firstMatch(of: /(?:19|20)\d{2}/) else { return nil }
        return Int(match.output)
    }
}

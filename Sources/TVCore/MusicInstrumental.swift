import Foundation

/// Find Instrumental Version (#7432): the same song's accompaniment, for singing along, found as a release of its own in
/// the catalogs (伴奏, 伴唱, 纯音乐, Instrumental, Karaoke, Off Vocal). Nothing is removed from the recording on the device.
/// Only a release of the same title by the same artist counts, as a version (`MusicVersionTag.instrumental`) of it:
/// a different song with a similar name, or someone else's karaoke track, never does.
public enum MusicInstrumental {
    /// Choices offered at most when several releases fit.
    public static let choices = 4

    /// Whether the menu offers it: a catalog song, not already an instrumental.
    public static func canLook(_ track: MusicTrack) -> Bool {
        track.source == nil && !track.tags.contains(.instrumental) && !MusicMatching.plainTitle(track.title).isEmpty
            && !track.separateArtists.isEmpty
    }

    /// What to search for: the title as written, its first artist, and the word catalogs use.
    public static func queries(for track: MusicTrack) -> [String] {
        let title = MusicMatching.plainTitle(track.title)
        let artist = track.separateArtists.first ?? ""
        return ["伴奏", "instrumental"].map { [title, artist, $0].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    /// Whether `title` names the accompaniment of the song titled `original`: the same title with an instrumental tag in
    /// brackets or after a dash ("晴天 (伴奏)", "Shape of You - Instrumental"), or the same title followed by nothing but
    /// such a word ("晴天伴奏版", "晴天 Karaoke").
    public static func names(_ title: String, accompanimentOf original: String) -> Bool {
        let base = MusicMatching.baseTitle(original)
        guard !base.isEmpty else { return false }
        if MusicMatching.tags(in: title).contains(.instrumental), MusicMatching.baseTitle(title) == base { return true }
        let whole = MusicMatching.normalize(title)
        guard whole.count > base.count, whole.hasPrefix(base) else { return false }
        var rest = String(whole.dropFirst(base.count))
        for ending in ["version", "ver", "版"] where rest.count > ending.count && rest.hasSuffix(ending) {
            rest.removeLast(ending.count)
            break
        }
        return suffixes.contains(rest)
    }
    /// The instrumental words, as `MusicMatching.normalize` leaves them.
    static let suffixes: Set<String> = Set(
        (MusicMatching.keywords.first { $0.0 == .instrumental }?.1 ?? []).map(MusicMatching.normalize).filter { !$0.isEmpty })

    /// The releases among `candidates` that are `original`'s accompaniment, best first, one per recording, at most
    /// `choices`. Each has the same title (`names`), the original's other version tags (a live song's live
    /// accompaniment), an artist in common, and, when both lengths are known, a length within 15% (or 20 s).
    public static func matches(_ candidates: [MusicTrack], for original: MusicTrack) -> [MusicTrack] {
        let artists = Set(original.separateArtists.map(MusicMatching.normalize)).subtracting([""])
        guard canLook(original), !artists.isEmpty else { return [] }
        let versions = original.tags.subtracting([.alternate])
        var scored: [(track: MusicTrack, score: Double)] = []
        for candidate in candidates {
            guard candidate.source == nil, !candidate.ids.contains(where: { original.ids[$0.key] == $0.value }),
                  names(candidate.title, accompanimentOf: original.title),
                  candidate.tags.subtracting([.instrumental, .alternate]) == versions else { continue }
            let theirs = Set(candidate.separateArtists.map(MusicMatching.normalize)).subtracting([""])
            guard !theirs.isDisjoint(with: artists) else { continue }
            var score = theirs == artists ? 10.0 : 5.0
            if let length = original.duration, let other = candidate.duration {
                let gap = abs(length - other)
                guard gap <= max(20, length * 0.15) else { continue }
                score += 5 * (1 - gap / max(20, length * 0.15))
            }
            score += Double(candidate.ids.count - 1)
            scored.append((candidate, score))
        }
        // Stable: ties keep the catalogs' order.
        let ranked = scored.enumerated().sorted { $0.element.score == $1.element.score ? $0.offset < $1.offset : $0.element.score > $1.element.score }.map(\.element.track)
        var kept: [MusicTrack] = []
        for track in ranked where !kept.contains(where: { sameRelease($0, track) }) {
            kept.append(track)
            if kept.count == choices { break }
        }
        return kept
    }

    /// Two entries of one accompaniment: the same title and lengths that agree (or one unknown), or titles that differ only
    /// in how they name it ("伴奏" and "伴奏版") with lengths known to agree.
    static func sameRelease(_ a: MusicTrack, _ b: MusicTrack) -> Bool {
        let sameTitle = MusicMatching.normalize(a.title) == MusicMatching.normalize(b.title)
        guard sameTitle || MusicMatching.baseTitle(a.title) == MusicMatching.baseTitle(b.title) && a.tags == b.tags else { return false }
        guard let left = a.duration, let right = b.duration else { return sameTitle }
        return abs(left - right) <= MusicMatching.durationTolerance(max(left, right))
    }
}

/// Looks for a song's accompaniment in the catalogs (`MusicInstrumental`). Answers are kept for an hour, "none" too.
public actor MusicInstrumentalFinder {
    public static let shared = MusicInstrumentalFinder()
    private let catalogs: [any MusicCatalogSource]
    private var answers: [String: (found: [MusicTrack], date: Date)] = [:]

    public init(catalogs: [any MusicCatalogSource]? = nil) {
        self.catalogs = catalogs ?? MusicSearchModel.defaultCatalogs()
    }

    /// The song's accompaniment releases, best first; empty when no catalog lists one (or none answered).
    public func versions(of track: MusicTrack) async -> [MusicTrack] {
        guard MusicInstrumental.canLook(track) else { return [] }
        if let answer = answers[track.id], Date().timeIntervalSince(answer.date) < 3600 { return answer.found }
        let catalogs = catalogs
        let queries = MusicInstrumental.queries(for: track)
        let lists = await withTaskGroup(of: (Int, [MusicTrack]).self) { group in
            for (q, query) in queries.enumerated() {
                for (c, catalog) in catalogs.enumerated() {
                    group.addTask { (q * catalogs.count + c, (try? await catalog.search(query, page: 1)) ?? []) }
                }
            }
            var lists = [[MusicTrack]](repeating: [], count: queries.count * catalogs.count)
            for await (index, list) in group { lists[index] = list }
            return lists
        }
        guard !Task.isCancelled else { return [] }
        let found = MusicInstrumental.matches(MusicMatching.merge(lists), for: track)
        answers[track.id] = (found, Date())
        if answers.count > 100, let oldest = answers.min(by: { $0.value.date < $1.value.date })?.key { answers[oldest] = nil }
        Diagnostics.shared.record(.info, "music", "instrumental lookup: \(found.count) found")
        return found
    }
}

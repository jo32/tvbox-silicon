import Foundation

/// A saved film whose source has left the current subscription (#8305): what to search for, and the other sources'
/// copies of the title that a search finds. Used by the favorites page, the Home favorites row and Watch Now so a
/// dead favorite offers another source or a search by its title instead of a dead-end alert.
public enum FavoriteSourceRecovery {
    /// The text a search of every source is given: the saved title, trimmed.
    public static func query(for name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func query(for video: FavoriteVideo) -> String { query(for: video.videoName) }

    /// What another source's copy must be called: the saved title's names as `SourceTitleMatch` compares them — the
    /// title itself and it without its season, in either Chinese script, case or width — and its year.
    public static func wanted(for video: FavoriteVideo) -> SourceTitleMatch.Wanted {
        SourceTitleMatch.Wanted(names: [video.videoName], year: video.year.flatMap { Int($0.prefix(4)) })
    }

    /// Whether `site` is the source the favorite was saved from: the same subscription address and source key.
    public static func isOriginalSource(_ site: Site, of favorite: FavoriteVideo) -> Bool {
        site.origin(or: favorite.origin) == favorite.origin && site.sourceKey == favorite.sourceKey
    }

    /// One source's answer to the search.
    public struct Results: Sendable {
        public let site: Site
        public let videos: [Video]
        public init(site: Site, videos: [Video]) { self.site = site; self.videos = videos }
    }

    /// The other sources that have the title, best first (`SourceTitleMatch.ranked`), leaving out the favorite's
    /// own source. Empty when no source has a copy under one of the title's names.
    public static func candidates(in results: [Results], for favorite: FavoriteVideo, sourceOrder: [String: Int] = [:]) -> [SourceTitleMatch.Candidate] {
        let wanted = wanted(for: favorite)
        var found: [SourceTitleMatch.Candidate] = []
        for result in results where !isOriginalSource(result.site, of: favorite) {
            found += SourceTitleMatch.candidates(result.videos, site: result.site, wanted: wanted)
        }
        return SourceTitleMatch.ranked(found, sourceOrder: sourceOrder)
    }
}

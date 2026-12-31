import Foundation

/// A Discover title among the answers to a search of every source: the results that are that work, best first.
/// Discover's title page shows the best one's episodes and lists the rest under Change Source.
public enum SourceTitleMatch {
    /// How a result sits with the work, in its year or its kind: the same, not said, or another. A year a year off
    /// counts as the same: a release in one country and a source's listing of it often differ by one.
    public enum Fit: Int, Comparable, Sendable {
        case same, unknown, other
        public static func < (lhs: Fit, rhs: Fit) -> Bool { lhs.rawValue < rhs.rawValue }
    }
    public typealias Year = Fit

    /// Whether the work is a film or a series, when the page asking knows (#4770): a film and a series can share a
    /// name (傲慢与偏见), and matching on the name and year alone mixes their copies together.
    public enum Kind: Sendable { case movie, series }

    /// A result that is the work.
    public struct Candidate: Identifiable, Equatable, Sendable {
        public let site: Site
        public let video: Video
        /// The season the title names past the first (X 第二季); nil for the work itself, its first season, or a title
        /// that names none.
        public let laterSeason: Int?
        public let year: Year
        /// How its kind sits with the work's: a result the source calls a film is not the series of that name.
        public let kind: Fit
        /// Its place among its source's results.
        public let position: Int
        public var id: String { site.key + "\u{1F}" + video.id }
        public static func == (lhs: Candidate, rhs: Candidate) -> Bool { lhs.id == rhs.id }

        /// The work itself in the year it came out: nothing better can turn up, so it can show at once.
        public var decisive: Bool { laterSeason == nil && year == .same && kind != .other }
    }

    /// The work's names (TMDB's and the original), normalized once for every result.
    public struct Wanted: Sendable {
        var names: Set<String>
        let year: Int?
        /// A series, whose sources may number its later seasons with a bare number after the name (种地吧 3, #7865).
        /// Not for a film, where 复仇者联盟5 is another film.
        let numberedSeasons: Bool
        /// The work's kind, when known; nil matches either, as the player's Change Source asks.
        let kind: Kind?
        public init(names: [String], year: Int?, numberedSeasons: Bool = false, kind: Kind? = nil) {
            self.numberedSeasons = numberedSeasons
            self.kind = kind
            var normalized = Set<String>()
            for name in names {
                for form in [name, SeasonTitles.parse(name).core] {
                    let value = TitleMatch.normalize(form)
                    if !value.isEmpty { normalized.insert(value) }
                }
            }
            self.names = normalized
            self.year = year
        }

        /// A copy also matching these names, or nil when they add nothing new.
        public func widened(with names: [String]) -> Wanted? {
            let extra = Wanted(names: names, year: year)
            guard !extra.names.isSubset(of: self.names) else { return nil }
            var copy = self
            copy.names.formUnion(extra.names)
            return copy
        }
    }

    /// One source's results that are the work, in the source's order: the title is one of the names once normalized
    /// (case, width, traditional or simplified, spaces and punctuation don't count), or is one with a season and
    /// bracketed notes (【4K】, [国语]) after it. Folders and plugin settings never are.
    public static func candidates(_ videos: [Video], site: Site, wanted: Wanted) -> [Candidate] {
        guard !wanted.names.isEmpty else { return [] }
        var found: [Candidate] = []
        var seen = Set<String>()
        for (position, video) in videos.enumerated() where video.action == nil && !video.isFolder && seen.insert(video.id).inserted {
            let laterSeason: Int?
            var bareNumber = false
            if wanted.names.contains(TitleMatch.normalize(video.name)) {
                laterSeason = nil
            } else {
                let parsed = SeasonTitles.parse(video.name)
                if wanted.names.contains(TitleMatch.normalize(parsed.core)) {
                    laterSeason = (parsed.season ?? 1) > 1 ? parsed.season : nil
                } else if let before = SearchTitleGroups.beforeYear(video.name),
                          case let dated = SeasonTitles.parse(before),
                          wanted.names.contains(TitleMatch.normalize(dated.core)) {
                    let season = parsed.season ?? dated.season
                    laterSeason = (season ?? 1) > 1 ? season : nil
                } else if wanted.numberedSeasons, parsed.season == nil, let numbered = numberedSeason(parsed.core),
                          wanted.names.contains(TitleMatch.normalize(numbered.core)) {
                    laterSeason = numbered.season
                    bareNumber = true
                } else {
                    continue
                }
            }
            found.append(Candidate(site: site, video: video, laterSeason: laterSeason, year: yearFit(video, wanted.year),
                                   kind: kindFit(video, wanted: wanted.kind, numberedSeason: bareNumber), position: position))
        }
        return found
    }

    /// A series' later season written as a bare number after its name: "种地吧 3", "种地吧2" → (种地吧, 3). Only 2 to 30,
    /// so a year or a long number in a name isn't taken for one.
    static func numberedSeason(_ title: String) -> (core: String, season: Int)? {
        let digits = title.reversed().prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2, let season = Int(String(digits.reversed())), (2...30).contains(season) else { return nil }
        let core = String(title.dropLast(digits.count)).trimmingCharacters(in: .whitespaces)
        guard let last = core.last, !(last.isASCII && last.isNumber) else { return nil }
        return (core, season)
    }

    /// Best first: the work itself before its later seasons (those in season order), then the work's own kind
    /// before a kind not said before the other kind (#4770), then a matching year before none given before another
    /// year, then the sources in the viewer's Watch Now order (`sourceOrder`, by source key; unlisted ones last),
    /// then each source's own order. Nothing is dropped: the other kind's copies stay, under Change Source.
    /// With `followsOwnOrder` (`sourceOrder` is the viewer's own, from Arrange Sources) a source that leaves out the
    /// kind or the year keeps its place among the others (#10777): many sources give neither, so putting those that
    /// do first undid the order the viewer arranged. Copies of another kind or year still come after, and inside one
    /// source the better fit comes first as before.
    public static func ranked(_ candidates: [Candidate], sourceOrder: [String: Int], followsOwnOrder: Bool = false) -> [Candidate] {
        if followsOwnOrder {
            func key(_ c: Candidate) -> (Int, Int, Int, Int, Int) {
                (c.laterSeason ?? 0, (c.kind == .other ? 2 : 0) + (c.year == .other ? 1 : 0), sourceOrder[c.site.key] ?? .max,
                 c.kind.rawValue * 3 + c.year.rawValue, c.position)
            }
            return candidates.sorted { lhs, rhs in
                let left = key(lhs), right = key(rhs)
                return left == right ? lhs.site.key < rhs.site.key : left < right
            }
        }
        return candidates.sorted { lhs, rhs in
            let left = (lhs.laterSeason ?? 0, lhs.kind.rawValue, lhs.year.rawValue, sourceOrder[lhs.site.key] ?? .max, lhs.position)
            let right = (rhs.laterSeason ?? 0, rhs.kind.rawValue, rhs.year.rawValue, sourceOrder[rhs.site.key] ?? .max, rhs.position)
            return left == right ? lhs.site.key < rhs.site.key : left < right
        }
    }

    /// The season a candidate is: the later season its title names, else the one its name says, else the first.
    public static func season(of candidate: Candidate) -> Int {
        candidate.laterSeason ?? SeasonTitles.parse(candidate.video.name).season ?? 1
    }

    /// Whether a candidate is a media server's series as a whole (an Emby or Plex item whose seasons are lines
    /// inside its details), not one season of it: it can show any season the server holds (#10089).
    public static func isWholeSeries(_ candidate: Candidate) -> Bool {
        candidate.laterSeason == nil && CloudFilesSource.mediaServerKind(of: candidate.site) != nil
    }

    /// The candidate whose episodes show for `season`: the chosen one when it is that season, else that season
    /// from the chosen one's source, else — when the viewer picked that source themselves and it holds the series
    /// as a whole — the chosen one still, so picking a season never undoes picking the source, nor the other way
    /// round (#10089). Without a pick of the viewer's own, another source's season stands in once every source
    /// has answered, as before.
    public static func pick(matches: [Candidate], chosen: Candidate?, season: Int?, finished: Bool,
                            pickedByViewer: Bool) -> Candidate? {
        guard let season else { return chosen }
        if let chosen, Self.season(of: chosen) == season { return chosen }
        if finished, let chosen,
           let same = matches.first(where: { $0.site.key == chosen.site.key && Self.season(of: $0) == season }) {
            return same
        }
        if pickedByViewer, let chosen, isWholeSeries(chosen) { return chosen }
        return finished ? matches.first { Self.season(of: $0) == season } : nil
    }

    /// How a result's kind sits with the work's. The source's own category says it when it names one
    /// (`FavoriteType`: 电影, 电视剧, 综艺, 短剧); anime and documentary say neither, a film and a series both
    /// being either. Failing that, a season in the name (第一季, Season 1), a bare season number the match read,
    /// or episodes in the remarks (更新至第12集) make it a series. Anything else is not said, never guessed a film:
    /// a film's remarks (HD, 正片) are also a series copy's.
    static func kindFit(_ video: Video, wanted: Kind?, numberedSeason: Bool = false) -> Fit {
        guard let wanted else { return .unknown }
        let found: Kind?
        switch FavoriteType(category: video.category) {
        case .movie: found = .movie
        case .series, .variety, .short: found = .series
        case .anime, .documentary, nil:
            // The season as the match reads it, not any 季 (四季); and one episode in all (全1集) is how some sources list a film.
            found = numberedSeason || SeasonTitles.parse(video.name).season != nil || namesEpisodes(video.remarks) ? .series : nil
        }
        guard let found else { return .unknown }
        return found == wanted ? .same : .other
    }

    /// Remarks that count episodes: 更新至第12集, 全24集; not 全1集 or 合集.
    private static func namesEpisodes(_ remarks: String) -> Bool {
        guard let range = remarks.range(of: #"[0-9]+\s*集"#, options: .regularExpression) else { return false }
        let number = Int(remarks[range].prefix { $0.isASCII && $0.isNumber }) ?? 0
        return number > 1 || (number == 1 && !remarks.contains("全") && !remarks.contains("共"))
    }

    /// Year fit from the source's year field, falling back to a release year embedded in the title ("X (2001)",
    /// "X 2026") or remarks when the source omits `vod_year` (#10231).
    static func yearFit(_ video: Video, _ year: Int?) -> Year {
        guard let year else { return .unknown }
        let found = SearchTitleGroups.firstYear(video.year)
            ?? SearchTitleGroups.titleYear(video.name)
            ?? SearchTitleGroups.firstYear(video.remarks)
        guard let found else { return .unknown }
        return abs(found - year) <= 1 ? .same : .other
    }

    /// The first four-digit year in a source's year field ("2008", "2008-01-20", "2008年").
    static func fit(_ text: String?, _ year: Int?) -> Year {
        guard let year, let found = SearchTitleGroups.firstYear(text) else { return .unknown }
        return abs(found - year) <= 1 ? .same : .other
    }
}

/// Change Source in the player (#3981): which of another source's episodes is the one playing, so the switch carries on
/// with the same episode rather than starting the title over.
public enum SourceSwitch {
    /// The same season and number where both copies name them (S02E03), else the same number (第3集, EP03, 03)
    /// where the other copy numbers its episodes; else the same place in its first line. A film (one episode on
    /// its line) is the other copy's first episode. Nil when the other copy has no such episode (fewer episodes
    /// so far, say) — a season-tagged copy with no episode of the playing season has no such episode, however
    /// many of another season share the number.
    public static func episode(for current: Episode?, among playing: [Episode], in episodes: [Episode]) -> Episode? {
        guard let first = episodes.first else { return nil }
        guard let current else { return first }
        let line = playing.filter { $0.flag == current.flag }
        if line.count <= 1 { return first }
        if let number = TMDBMatch.episodeNumber(current.name) {
            let numbered = episodes.compactMap { episode in TMDBMatch.episodeNumber(episode.name).map { (episode, $0) } }
            if let playing = seasonEpisode(current.name) {
                let tagged = numbered.compactMap { pair in seasonEpisode(pair.0.name).map { (pair.0, $0) } }
                if !tagged.isEmpty {
                    return tagged.first { $0.1.season == playing.season && $0.1.episode == playing.episode }?.0
                }
            }
            if !numbered.isEmpty { return numbered.first { $0.1 == number }?.0 }
        }
        guard let index = line.firstIndex(where: { $0.id == current.id }) else { return nil }
        let other = episodes.filter { $0.flag == first.flag }
        return index < other.count ? other[index] : nil
    }

    /// Matches a saved history episode name (such as S02E03 or 第12集) against another source's episode list (#11428).
    /// Nil when it can't tell which one it is, so nobody lands on the first episode of a series they were deep into.
    public static func episode(named episodeName: String, in episodes: [Episode]) -> Episode? {
        guard let first = episodes.first else { return nil }
        if let number = TMDBMatch.episodeNumber(episodeName) {
            let numbered = episodes.compactMap { episode in TMDBMatch.episodeNumber(episode.name).map { (episode, $0) } }
            if let wanted = seasonEpisode(episodeName) {
                let tagged = numbered.compactMap { pair in seasonEpisode(pair.0.name).map { (pair.0, $0) } }
                if !tagged.isEmpty {
                    return tagged.first { $0.1.season == wanted.season && $0.1.episode == wanted.episode }?.0
                }
            }
            if let match = numbered.first(where: { $0.1 == number }) { return match.0 }
            // A film on one source can be "第1集" on another.
            return numbered.isEmpty && episodes.count == 1 && number == 1 ? first : nil
        }
        return episodes.first { $0.name == episodeName } ?? (episodes.count == 1 ? first : nil)
    }

    /// The season and episode a name states as S02E03, when it states both.
    private static func seasonEpisode(_ name: String) -> (season: Int, episode: Int)? {
        guard let match = name.firstMatch(of: seasonEpisodeMark),
              let season = Int(match.1), let episode = Int(match.2) else { return nil }
        return (season, episode)
    }

    // Built once, as `TMDBMatch`'s marks are: a regex literal is parsed again each time it runs.
    nonisolated(unsafe) private static let seasonEpisodeMark = /[Ss](\d{1,2})\s*[Ee][Pp]?\s*(\d+)/
}

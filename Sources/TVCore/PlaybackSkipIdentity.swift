import Foundation

public extension PlaybackSkipLookup.Media {
    /// The viewer's explicit choice wins over a cached automatic match, including "None of these".
    static func match(answer: TMDBMatch.Answer?, choice: TMDBMatchStore.Choice?) -> TMDBMatch.Match? {
        if let choice {
            switch choice {
            case .none: return nil
            case .work(let type, let id, let season):
                guard id > 0 else { return nil }
                let previous = answer?.match
                let sameWork = previous?.id == id && previous?.mediaType == type
                return TMDBMatch.Match(mediaType: type, id: id, season: season,
                                       numbering: previous?.numbering ?? answer?.numbering ?? .season,
                                       offset: sameWork ? previous?.offset : nil, confidence: 1, unmatched: "")
            }
        }
        guard answer?.status == .matched, let match = answer?.match, match.id > 0 else { return nil }
        return match
    }

    /// A confirmed catalog match, with the source's episode converted to TMDB's season numbering.
    /// A title or an unnumbered episode alone is not enough to safely skip part of a video.
    init?(match: TMDBMatch.Match, details: TMDBMatch.Details?, episodeName: String, duration: Double) {
        guard match.id > 0, duration.isFinite, duration > 0 else { return nil }
        let details = details.flatMap { $0.id == match.id && $0.mediaType == match.mediaType ? $0 : nil }
        if match.mediaType == .movie {
            self.init(tmdbID: match.id, imdbID: details?.imdbID, isMovie: true, duration: duration)
            return
        }
        guard var season = match.season, (0...9999).contains(season),
              let sourceNumber = TMDBMatch.episodeNumber(episodeName), sourceNumber > 0 else { return nil }
        let episode: Int
        switch match.numbering {
        case .season:
            let shifted = sourceNumber.addingReportingOverflow(match.offset ?? 0)
            guard !shifted.overflow else { return nil }
            if let details, details.season?.number == season {
                // The same mapping the episode list shows also handles sources that already use TMDB's numbers.
                if let mapped = details.episodes(for: [episodeName], numbering: .season, offset: match.offset ?? 0).first ?? nil {
                    episode = mapped.number
                } else if (match.offset ?? 0) == 0,
                          sourceNumber > (details.seasons.first { $0.number == season }?.episodeCount ?? details.season?.episodes.count ?? 0),
                          let derived = Self.absoluteSeasonEpisode(sourceNumber, seasons: details.seasons) {
                    // A long series counted on across seasons ("1121_4K", #11599) outruns the matched
                    // season: its number can only be the absolute one, so read the season from the counts.
                    season = derived.season
                    episode = derived.episode
                } else { return nil }
            } else if let details, (match.offset ?? 0) == 0,
                      let count = details.seasons.first(where: { $0.number == season })?.episodeCount,
                      sourceNumber > count,
                      let derived = Self.absoluteSeasonEpisode(sourceNumber, seasons: details.seasons) {
                season = derived.season
                episode = derived.episode
            } else {
                episode = shifted.partialValue
            }
        case .absolute:
            // Never send an absolute episode as S01E<n>. Without every earlier season's count it is ambiguous.
            guard let details, season > 0 else { return nil }
            let counts = Dictionary(details.seasons.map { ($0.number, $0.episodeCount) }, uniquingKeysWith: { first, _ in first })
            var before = 0
            var counted = details.season?.number == season
            if counted {
                for number in 1..<season {
                    guard let count = counts[number], (0...10000).contains(count) else { counted = false; break }
                    before += count
                }
            }
            if counted, details.season?.episodes.contains(where: { $0.number == sourceNumber - before }) == true {
                episode = sourceNumber - before
            } else if let derived = Self.absoluteSeasonEpisode(sourceNumber, seasons: details.seasons) {
                // The matched season isn't the one this absolute number falls in (#11599).
                season = derived.season
                episode = derived.episode
            } else { return nil }
        }
        guard (1...10000).contains(episode) else { return nil }
        self.init(tmdbID: match.id, imdbID: details?.imdbID, season: season, episode: episode, duration: duration)
    }

    /// The season and episode an absolute number falls in, from every numbered season's count.
    /// Nil when a season is missing or uncounted, since the running total is then a guess.
    static func absoluteSeasonEpisode(_ sourceNumber: Int,
                                      seasons: [TMDBMatch.SeasonSummary]) -> (season: Int, episode: Int)? {
        guard sourceNumber > 0 else { return nil }
        let numbered = seasons.filter { $0.number > 0 }.sorted { $0.number < $1.number }
        var before = 0
        for (index, summary) in numbered.enumerated() {
            guard summary.number == index + 1, (1...10000).contains(summary.episodeCount) else { return nil }
            if sourceNumber <= before + summary.episodeCount {
                return (summary.number, sourceNumber - before)
            }
            before += summary.episodeCount
        }
        return nil
    }
}

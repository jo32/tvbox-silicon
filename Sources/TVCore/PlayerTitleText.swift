import Foundation

/// What the player's title shows (#9446, #9621): the video's name, then in smaller gray text the episode's number and
/// title, or the file's name when the episode can't be told from it. Display only: the channel's name, downloads and
/// subtitle matching keep `PlaybackHistoryContext.displayName`.
public struct PlayerTitleText: Hashable, Sendable {
    public var name: String
    public var detail: String

    public init(name: String = "", detail: String = "") { self.name = name; self.detail = detail }

    /// The whole title on one line, as VoiceOver reads it.
    public var whole: String { name + tail }
    /// What follows the name, with the dot between them.
    public var tail: String { name.isEmpty || detail.isEmpty ? detail : " · " + detail }
}

public extension PlaybackHistoryContext {
    /// `linesNamedAfterFirstEpisode`: see `playerTitle(linesNamedAfterFirstEpisode:)`. `label`: the picker's short label
    /// for the episode, worked out from its whole line (`EpisodeLabels.labels`). `episodeTitle`: the episode's title
    /// (`TMDBMatch.Details.episodeTitle`). `keepsFileName`: a file in a cloud folder, whose folder may not name the show.
    func playerTitleText(linesNamedAfterFirstEpisode: Set<String> = [], label: String? = nil, episodeTitle: String? = nil,
                         keepsFileName: Bool = false, language: String? = nil) -> PlayerTitleText {
        let video = displayVideoName.trimmingCharacters(in: .whitespacesAndNewlines)
        let episode = episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !episode.isEmpty else { return PlayerTitleText(name: video) }
        // An independently named video leads alone (#9012).
        if playerTitle(linesNamedAfterFirstEpisode: linesNamedAfterFirstEpisode) == episode { return PlayerTitleText(name: episode) }
        let shown = keepsFileName ? (text: episode, told: false) : EpisodeLabels.playerLabel(episode, inLine: label, language: language)
        guard !video.isEmpty else { return PlayerTitleText(name: shown.text) }
        // The two are the same and would read twice (#2363).
        guard ![episode, shown.text].contains(where: { $0.lowercased() == video.lowercased() }) else { return PlayerTitleText(name: video) }
        // Nor does the video's own file say more than its name: "X · X.mp4 [16.39GB]" (#9524). The size and the picture's
        // quality are in the video tags and Video Info.
        if shown.text == episode, EpisodeLabels.fileTitle(episode).lowercased() == video.lowercased() { return PlayerTitleText(name: video) }
        var detail = shown.text
        if shown.told, let title = episodeTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
           detail.range(of: title, options: .caseInsensitive) == nil { detail += " · " + title }
        return PlayerTitleText(name: video, detail: detail)
    }
}

extension EpisodeLabels {
    /// The episode as the player's title says it, and whether that tells which one it is: its number (with a season past
    /// the first, S2 第5集), else what its line's names tell, else the name as it is.
    static func playerLabel(_ name: String, inLine label: String?, language: String? = nil) -> (text: String, told: Bool) {
        let own = historyLabel(name, language: language)
        if own != name { return (own, true) }
        if let label, label != name, label != clean(name) { return (label, true) }
        return (name, !isFileName(name) && TMDBMatch.episodeNumber(name) != nil)
    }

    /// The season a name states itself (S02E05).
    static func statedSeason(_ name: String) -> Int? { marked(clean(name))?.season }
}

public extension TMDBMatch {
    /// TMDB's stand-in for an episode without a title: 第 5 集, Episode 5.
    static func isPlaceholderTitle(_ name: String) -> Bool {
        name.wholeMatch(of: /(?:第\s*\d+\s*[集话話]|[Ee]pisode\s*\d+|[Ee][Pp]\.?\s*\d+)/) != nil
    }
}

public extension TMDBMatch.Details {
    /// The title of a line's episode at `index`, where TMDB's season lines up with the line. Nil without one, and when
    /// the file or the line says it is of another season than these details are.
    func episodeTitle(at index: Int, of names: [String], line: String, numbering: TMDBMatch.Numbering, offset: Int = 0) -> String? {
        guard let season, names.indices.contains(index) else { return nil }
        if numbering == .season,
           let stated = EpisodeLabels.statedSeason(names[index]) ?? SeasonTitles.parse(line).season, stated != season.number { return nil }
        guard let title = episodes(for: names, numbering: numbering, offset: offset)[index]?.name
            .trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, !TMDBMatch.isPlaceholderTitle(title) else { return nil }
        return title
    }
}

public extension TMDBMatchStore {
    /// The playing episode's title from the match this device keeps for its video, the viewer's own choice included.
    /// Never asks the network: a match kept later, by the video's page or the player's logo, is there next time.
    func episodeTitle(for key: String, at index: Int, of names: [String], line: String) -> String? {
        guard let answer = kept(for: key), let details = answer.details else { return nil }
        switch choice(for: key) {
        case nil: break
        case .some(.none): return nil
        case .work(let type, let id, let season):
            guard details.mediaType == type, details.id == id, season == nil || season == details.season?.number else { return nil }
        }
        let offset = answer.match.flatMap { $0.id == details.id ? $0.offset : nil } ?? 0
        return details.episodeTitle(at: index, of: names, line: line, numbering: answer.match?.numbering ?? answer.numbering, offset: offset)
    }
}

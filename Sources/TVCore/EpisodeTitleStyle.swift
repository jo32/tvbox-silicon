import Foundation

/// What an episode's tile and card lead with (#1981, #1575): TMDB's title for it (封印破除，同命绑定), as they always have,
/// or the source's own file name ("[5.4GB] 某剧.S01E01.2160p.WEB-DL.DV.HDR.60fps.mkv"). A drive line often carries
/// several copies of a show, and only the file name tells the Dolby Vision or 60 fps one from the rest; once TMDB's
/// title takes the first line and the name is cut to a short label (第1集), the viewer has to open episode after episode
/// to find it.
///
/// Display only: history, playback, downloads, favorites and TMDB or danmaku matching keep the source's names and the
/// episodes' ids. One choice for every page, kept on this device like 倒序 and 选集封面.
public enum EpisodeTitleStyle: String, CaseIterable, Sendable {
    /// TMDB's title first, the source's short name under it.
    case summary
    /// The source's file name first, TMDB's title under it.
    case fileName
    /// Short-drama mode: small episode-number chips instead of picture tiles, however many episodes there are.
    /// A long short drama (94 episodes) as picture tiles means scrolling for ages to reach a later episode.
    case compact

    /// Lists longer than this open in compact chips until the viewer picks a style themselves: a short drama's
    /// hundred episodes as picture tiles bury the later ones. The same bound the pending-TMDB tiles already use.
    public static let compactAbove = 60

    /// Whether the episode lists show small chips for `count` episodes. Compact always does; a style the viewer
    /// picked themselves (`chosen`) is theirs at any length; before they ever pick, a long list opens compact.
    public static func showsCompact(style: EpisodeTitleStyle, chosen: Bool, count: Int) -> Bool {
        style == .compact || (!chosen && count > compactAbove)
    }

    /// No dots: a dotted `@AppStorage` key doesn't redraw on iOS 17.
    public static let key = "episodesTitleStyle"
    /// The longest file name a tile is given. The lines cut it again to their width; this only keeps a name that is
    /// really a pasted paragraph from being laid out whole on every redraw.
    public static let maxLength = 160

    /// A stored value read back; anything this version doesn't know (a later version's style, a typo) is `summary`,
    /// which is how every tile looked before the choice existed.
    public static func normalized(_ raw: String?) -> EpisodeTitleStyle {
        raw.flatMap { EpisodeTitleStyle(rawValue: $0.trimmingCharacters(in: .whitespaces)) } ?? .summary
    }

    /// The next style: the episode list's button cycles summary → fileName → compact → summary.
    public var toggled: EpisodeTitleStyle {
        switch self {
        case .summary: .fileName
        case .fileName: .compact
        case .compact: .summary
        }
    }

    /// The two lines of a tile or card.
    public struct Lines: Equatable, Sendable {
        /// The first line, which the tile makes bold.
        public let primary: String
        /// The line under it, when it says something the first doesn't; nil leaves the tile's caption to its file's
        /// details alone.
        public let secondary: String?

        public init(primary: String, secondary: String?) {
            self.primary = primary
            self.secondary = secondary
        }
    }

    /// The lines for one episode.
    /// - `tmdbTitle`: TMDB's title for the episode, nil when it has none worth showing (empty, only the number, or the
    ///   label itself; the tiles already filter those).
    /// - `label`: what the list shows for the episode today, its short label (第1集) or its name without the size tag.
    /// - `source`: the source's own name for it, the file name.
    ///
    /// `summary` is what the tiles did before: TMDB's title, else the label, with the label under TMDB's title.
    /// `fileName` leads with the file name and puts TMDB's title under it; with no file name it falls back to the
    /// label, so a tile never goes blank.
    public static func lines(tmdbTitle: String?, label: String, source: String?, style: EpisodeTitleStyle) -> Lines {
        let title = tmdbTitle.flatMap { $0.isEmpty ? nil : $0 }
        switch style {
        case .summary, .compact:
            return Lines(primary: title ?? label, secondary: title == nil ? nil : label)
        case .fileName:
            let file = fileName(source) ?? label
            let under = title ?? (label == file ? nil : label)
            return Lines(primary: file, secondary: under == file ? nil : under)
        }
    }

    /// The source's name as one line, at most `maxLength` characters: line breaks become spaces, and a longer name
    /// keeps its head and its tail around an ellipsis, since the tail is where the resolution, the HDR and the frame
    /// rate usually stand. Nil for a name that is empty or only spaces.
    public static func fileName(_ source: String?) -> String? {
        guard let source else { return nil }
        // Without the empty pieces: a Windows line break is two characters, and gave two spaces.
        let line = source.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        guard line.count > maxLength else { return line }
        let kept = maxLength - 1
        return String(line.prefix(kept - kept / 2)) + "…" + String(line.suffix(kept / 2))
    }
}

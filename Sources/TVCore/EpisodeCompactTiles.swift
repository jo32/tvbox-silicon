import Foundation

/// The small episode tiles on the watch page and in 选集, when every name is short (第1集, 01, 4K国语).
/// Width is the measured title plus padding; a watched episode also draws a check before the name (#7263),
/// and a three-digit label such as 第100集 then truncated to 第...集 unless that check is counted (#10284).
public enum EpisodeCompactTiles {
    /// At least this wide, as the original 64-point tiles were (#290).
    public static let minimum: CGFloat = 64
    /// 8 points of padding on each side, and a little room for the bold of the episode playing.
    public static let chrome: CGFloat = 20
    /// The `HStack` spacing between `WatchedCheck` and the title.
    public static let watchSpacing: CGFloat = 6

    /// Whether `title` stays on a small tile. A number of any length is short: 第1000集 used to turn a long
    /// series' small tiles into cards (#8610). Names of five characters or fewer (第1集, 01, 4K国语) stay too.
    public static func isShortTitle(_ title: String) -> Bool {
        title.count <= 5 || title.wholeMatch(of: /第\d+[集话話期回]/) != nil
    }

    /// Tile width from the measured title or detail line, and from the watched check.
    /// The check is always reserved, so marking an episode watched does not resize the row.
    public static func width(measuredText: CGFloat, watchMark: CGFloat) -> CGFloat {
        max(minimum, (measuredText + chrome + watchMark + watchSpacing).rounded(.up))
    }
}

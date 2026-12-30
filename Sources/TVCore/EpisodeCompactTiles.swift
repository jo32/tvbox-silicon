import Foundation

/// The small episode tiles on the watch page, when every name is short (第1集, 01, 4K国语).
public enum EpisodeCompactTiles {
    /// Whether `title` stays on a small tile. A number of any length is short: 第1000集 used to turn a long
    /// series' small tiles into cards (#8610). Names of five characters or fewer (第1集, 01, 4K国语) stay too.
    /// Some sources write 第 100 集, with spaces (#10850).
    public static func isShortTitle(_ title: String) -> Bool {
        title.count <= 5 || title.wholeMatch(of: /第\s*\d+\s*[集话話期回]/) != nil
    }

    /// 8 points of padding on each side, and a little room for the bold of the episode playing; at least as wide as the
    /// original tiles (#290).
    public static func width(measuredText: CGFloat) -> CGFloat { max(64, (measuredText + 20).rounded(.up)) }
}

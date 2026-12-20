import Foundation

/// Play Automatically (Settings › Playback): a video's page starts playing as soon as its details are in, so there's
/// no Play to press (#885, #1168, #6671). A video of one episode with Play Automatically; a series too with Play Series
/// Automatically (#6535), at the episode watched last or the first.
///
/// On by default on iPhone and iPad, where it always was; off on the Mac and Apple TV, whose pages never played by
/// themselves before (#6671 brought them the switches).
public enum PageAutoPlay {
    public static let key = "watchPage.autoPlay"
    /// A series plays as its page opens too, not only a video of one episode (#6535). Off unless turned on, so the
    /// page still waits for the line and episode to be chosen (#260) by default.
    public static let seriesKey = "watchPage.autoPlaySeries"

    #if os(iOS)
    public static let standard = true
    #else
    public static let standard = false
    #endif
    public static let seriesStandard = false

    /// Whether a page whose line lists `episodes` starts by itself.
    public static func starts(episodes: Int, autoPlays: Bool, series: Bool) -> Bool {
        autoPlays && (episodes <= 1 || series)
    }

    /// Whether a watch page opened from Continue Watching resumes as it appears. The first appearance always
    /// does — the tap that opened it asked for the video (#4691). Coming back to the page (from the uploader's
    /// page, another tab) resumes only with Play Automatically on: with it off the page waits on its cover for
    /// Play, instead of starting behind the viewer's back (#8137).
    public static func resumes(returning: Bool, autoPlays: Bool) -> Bool {
        !returning || autoPlays
    }

    /// The episode a page starts: where the viewer stopped (the next one once that is finished), else the first of
    /// the line shown, else the first of any line.
    public static func episode(history: PlaybackHistoryEntry?, line: [Episode], all: [Episode]) -> Episode? {
        history?.continuation(in: all) ?? line.first ?? all.first
    }
}

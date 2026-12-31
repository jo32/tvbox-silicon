import Foundation

/// Reading on into the next chapter of a continuously scrolling comic (#10549). The chapter-end view lives in a
/// lazy stack: as pages are decoded and measured it can leave and re-enter the viewport, and SwiftUI cancels the
/// `.task` attached to it. A single cancelled or refused fetch then left the viewer at the end of a chapter with
/// nothing to swipe on to. These rules gate an idempotent request so every page coming into view, the chapter-end
/// view, and prefetching can ask again without piling up fetches, and so a failure is retried with a bounded backoff.
public enum MangaChapterContinuation {
    /// How many pages before a chapter's end the next one is asked for.
    public static let leadPages = 3
    /// Bounded retries: a source that keeps refusing is left to the chapter-end's Try Again.
    public static let maxAttempts = 6
    /// How far ahead of the chapter being read the loaded chapters may reach before another is asked for: none, so
    /// nearing a chapter's end with the next one here doesn't fetch the one after it too. The chapter-end view allows one
    /// more, as it can show before the reading place has moved on to its chapter.
    public static let maxAhead = 0

    /// A request is due when there is a chapter after the last loaded one, reading is near the end (or the
    /// chapter-end view has appeared), no other chapter is opening or loading, the retry budget and its backoff
    /// have elapsed, and the reader is not already chapters ahead of where it is reading.
    public static func shouldRequest(continuous: Bool, positionChapter: Int, positionPage: Int,
                                     pagesInChapter: Int, lastLoaded: Int?, chapterCount: Int,
                                     opening: Bool, loading: Bool, attempt: Int,
                                     now: TimeInterval, retryAfter: TimeInterval,
                                     atEnd: Bool = false) -> Bool {
        guard continuous, !opening, !loading, attempt < maxAttempts, now >= retryAfter,
              let lastLoaded, lastLoaded + 1 < chapterCount,
              lastLoaded - positionChapter <= maxAhead + (atEnd ? 1 : 0) else { return false }
        return atEnd || (pagesInChapter > 0 && positionPage >= pagesInChapter - leadPages)
    }

    /// Backs off between attempts, capped so a slow source doesn't keep waking the reader forever.
    public static func retryDelay(attempt: Int) -> TimeInterval {
        min(8, 0.8 * Double(1 << min(max(0, attempt), 4)))
    }
}

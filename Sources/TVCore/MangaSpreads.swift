import Foundation

/// Pages two at a time when the reader is wider than tall (#1437, #1216), as Apple Books and printed comics show them:
/// a chapter's first page (the cover or title page) stands alone, then pages go in pairs. A page already as wide as a
/// spread stands alone too, and pairing starts again after it, so the pages that belong together stay together.
public enum MangaSpreads {
    /// Each spread's pages in reading order: one page or two. Without `coverAlone` the first page pairs too (#3844): for
    /// chapters with no cover page, whose spreads came out a page off.
    public static func spreads(count: Int, coverAlone: Bool = true, isWide: (Int) -> Bool) -> [[Int]] {
        var spreads: [[Int]] = [], page = 0
        while page < count {
            if (page == 0 && coverAlone) || page + 1 >= count || isWide(page) || isWide(page + 1) {
                spreads.append([page]); page += 1
            } else {
                spreads.append([page, page + 1]); page += 2
            }
        }
        return spreads
    }

    /// A page wider than tall is a spread already.
    public static func isWide(aspect: Double?) -> Bool { (aspect ?? 0) > 1 }

    /// Whether two pages fit side by side: a landscape view. A portrait page beside another takes the height either way,
    /// so two pages are each as large as one would be, and the dark bars beside a lone page go.
    public static func fitsTwo(width: Double, height: Double) -> Bool { height > 0 && width / height >= 1.2 }
}

/// Opening a chapter takes the timer off the old pages without turning automatic reading off.
public enum MangaAutoAdvance {
    public static func interval(enabled: Bool, opening: Bool, pagesPerMinute: Double) -> TimeInterval? {
        enabled && !opening && pagesPerMinute > 0 ? 60 / pagesPerMinute : nil
    }
}

/// Automatic reading mode: a chapter whose first page is far taller than wide is a webtoon strip and reads
/// vertically; an ordinary page (or a spread) turns one screen at a time. No shape, no decision: the reader
/// keeps the mode it already had rather than guessing from a page it could not measure.
public enum MangaAutoLayout: Equatable, Sendable {
    case vertical, paged
    public static func decide(aspect: Double?) -> MangaAutoLayout? {
        guard let aspect, aspect > 0 else { return nil }
        return aspect < 0.5 ? .vertical : .paged
    }
}

/// New chapters of the comics the viewer follows (#1105): the chapter count the source shows now, against the count the
/// viewer last saw, on the comic's page or while reading. Both are kept by comic.
public struct MangaUpdates: Codable, Equatable, Sendable {
    /// Chapters the source listed at the last check.
    public var latest: [String: Int] = [:]
    /// Chapters there were when the viewer last saw the comic's list.
    public var seen: [String: Int] = [:]
    public var checked: Date?
    /// Where the rotating update check resumes among the favorites, so batches beyond the first
    /// forty are reached. Optional so updates saved before rotation still decode.
    public var nextCheck: Int?

    public init() {}

    /// How many chapters came out since the viewer last looked.
    public func newChapters(_ comic: String) -> Int {
        guard let latest = latest[comic], let seen = seen[comic] else { return 0 }
        return max(0, latest - seen)
    }

    /// A check found `count` chapters. The first count of a comic is what the viewer has seen: following a comic doesn't
    /// make all its chapters new.
    public mutating func found(_ count: Int, for comic: String) {
        guard count > 0 else { return }
        latest[comic] = count
        if seen[comic] == nil { seen[comic] = count }
    }

    /// The viewer saw the comic's `count` chapters.
    public mutating func saw(_ count: Int, of comic: String) {
        guard count > 0 else { return }
        seen[comic] = count
        if (latest[comic] ?? 0) < count { latest[comic] = count }
    }

    /// Keeps only the comics still followed.
    public mutating func keep(_ comics: Set<String>) {
        latest = latest.filter { comics.contains($0.key) }
        seen = seen.filter { comics.contains($0.key) }
    }

    /// A profile can change even during a request that fails. Check again before using its answer or asking for more.
    @MainActor public static func check(_ comics: [MangaComic], current: () -> Bool,
                                        chapters: @MainActor (MangaComic) async throws -> Int, found: (MangaComic, Int) -> Void) async -> Int {
        var answered = 0
        for comic in comics {
            guard !Task.isCancelled, current() else { break }
            let count = try? await chapters(comic)
            guard !Task.isCancelled, current() else { break }
            if let count, count > 0 {
                found(comic, count)
                answered += 1
            }
        }
        return answered
    }

    /// Whether it is time to look again: at most every few hours, so sources aren't asked on every visit.
    public func due(now: Date = Date(), every interval: TimeInterval = 6 * 3600) -> Bool {
        guard let checked else { return true }
        return now.timeIntervalSince(checked) >= interval || now < checked
    }
}

import Foundation

/// The order the comic reader's page translation (the reader's Translate button, `MangaPageTranslation`) works in: the
/// page being read first, then the few after it, so a page turned to is already translated, or nearly. Pages scrolled
/// past drop out instead of keeping the page on screen waiting behind them: on the owner's phone (12-20) every page that
/// went by was translated in turn, about 12 s each, while the page being read waited at the back.
public enum MangaTranslationPlan {
    /// A page of the reader: its chapter and its index in that chapter.
    public struct Spot: Hashable, Comparable, Sendable, CustomStringConvertible {
        public let chapter: Int
        public let page: Int
        public init(chapter: Int, page: Int) { self.chapter = chapter; self.page = page }
        public static func < (a: Spot, b: Spot) -> Bool { (a.chapter, a.page) < (b.chapter, b.page) }
        public var description: String { "\(chapter):\(page + 1)" }
    }

    /// Pages read and translated past the last one on screen.
    public static let ahead = 3
    /// Requests the assistant's model works on at once. Its answers are slow to write (a page of 40 lines took 15 to
    /// 30 s on the owner's phone, nearly all of it the model writing), so pages side by side finish in a third of the
    /// time. The device's translation takes one page at a time.
    public static let modelRequests = 3

    /// The page being read: in the vertical reader the topmost page on screen (the last row to appear is the one coming
    /// in at the bottom), in the paged reader the page turned to.
    public static func reading(position: Spot, onScreen: some Collection<Spot>, paged: Bool) -> Spot {
        paged ? position : onScreen.min() ?? position
    }

    /// The pages worth reading and translating now, most urgent first: the page being read, the other pages on screen
    /// after it, then `ahead` more, on into the next loaded chapter. Pages before the one being read are left out:
    /// scrolled past, nobody is waiting for them. `chapters` are the loaded chapters in order, with their page counts.
    public static func wanted(reading: Spot, onScreen: some Collection<Spot>, chapters: [(index: Int, count: Int)],
                              ahead: Int = MangaTranslationPlan.ahead) -> [Spot] {
        var result = [reading]
        for spot in onScreen.sorted() where spot > reading && !result.contains(spot) { result.append(spot) }
        var last = result.max() ?? reading
        for _ in 0..<max(0, ahead) {
            guard let next = after(last, in: chapters) else { break }
            result.append(next)
            last = next
        }
        return result
    }

    /// The page after `spot`: the next in its chapter, else the first of the next loaded chapter that has pages.
    static func after(_ spot: Spot, in chapters: [(index: Int, count: Int)]) -> Spot? {
        guard let at = chapters.firstIndex(where: { $0.index == spot.chapter }) else { return nil }
        if spot.page + 1 < chapters[at].count { return Spot(chapter: spot.chapter, page: spot.page + 1) }
        return chapters[(at + 1)...].first { $0.count > 0 }.map { Spot(chapter: $0.index, page: 0) }
    }

    /// Of `items`, the first whose page comes earliest in `wanted`; nil when none is wanted. Items on the same page keep
    /// their order.
    public static func first<Item>(_ items: some Sequence<Item>, in wanted: [Spot], spot: (Item) -> Spot?) -> Item? {
        var best: (item: Item, rank: Int)?
        for item in items {
            guard let place = spot(item), let rank = wanted.firstIndex(of: place) else { continue }
            if rank < best?.rank ?? .max { best = (item, rank) }
        }
        return best?.item
    }

    /// A page's lines as requests to the assistant's model, as the subtitle engine batches them (at most
    /// `SubtitleAITranslation.batchCues` lines and `batchCharacters` characters): a page longer than one batch goes as
    /// several requests side by side. Its second batch used to be lost: the page counted as done after the first.
    public static func chunks(_ lines: [String]) -> [Range<Int>] {
        chunks(lines, size: SubtitleAITranslation.batchCues, characters: SubtitleAITranslation.batchCharacters)
    }

    static func chunks(_ lines: [String], size: Int, characters: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0, count = 0
        for (index, line) in lines.enumerated() {
            if index > start, index - start == size || count + line.count > characters {
                result.append(start..<index)
                start = index
                count = 0
            }
            count += line.count
        }
        if start < lines.count { result.append(start..<lines.count) }
        return result
    }

    /// A line's box turned back upright: the page picture is also read turned a quarter turn anticlockwise, so a
    /// vertical column of Japanese or Chinese reads left to right as a line; a box found there (fractions from the
    /// turned picture's top left) sits here on the page as shown.
    public static func upright(_ box: CGRect) -> CGRect {
        CGRect(x: 1 - box.maxY, y: box.minX, width: box.height, height: box.width)
    }

    /// Whether two lines are the same words found twice (the upright reading and the turned one): more than half of
    /// the smaller box lies inside the other.
    public static func sameLine(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return false }
        return overlap.width * overlap.height > min(a.width * a.height, b.width * b.height) / 2
    }

    /// What the reader says while it translates: the most urgent page being worked on (counted from 1 in its chapter),
    /// how many other wanted pages aren't done yet, and how many of that page's lines are translated.
    public struct Progress: Equatable, Sendable {
        public var page: Int
        public var waiting: Int
        public var done: Int
        public var total: Int
        public init(page: Int, waiting: Int, done: Int, total: Int) {
            self.page = page; self.waiting = waiting; self.done = done; self.total = total
        }
        /// The share of the page's lines translated, 0 while its words are still being read.
        public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }

    /// The progress to show, or nil when no wanted page is being worked on.
    public static func progress(wanted: [Spot], working: Set<Spot>, settled: Set<Spot>,
                                lines: (Spot) -> (done: Int, total: Int)) -> Progress? {
        guard let current = wanted.first(where: working.contains) else { return nil }
        let waiting = wanted.filter { $0 != current && !settled.contains($0) }.count
        let counts = lines(current)
        return Progress(page: current.page + 1, waiting: waiting, done: counts.done, total: counts.total)
    }
}

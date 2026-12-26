import Foundation

/// The comic bookshelf: one book per comic from everything the viewer keeps (favorites, what they are reading,
/// bookmarks, cached comics), narrowed by the category picked over the shelves.
public enum MangaBookshelf {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case all, favorites, reading, new, bookmarks, cached
        public var id: String { rawValue }
    }

    public struct Entry: Identifiable, Hashable, Sendable {
        public var comic: MangaComic
        public var progress: MangaLibrary.Progress?
        /// Chapters that came out since the viewer last looked: the NEW ribbon.
        public var newChapters = 0
        /// How many chapters the source listed at the last check, for a comic not started yet.
        public var listed: Int?
        /// The chapter bookmarked last.
        public var bookmark: String?
        public var added: Date?
        public var id: String { comic.identity }

        public init(comic: MangaComic, progress: MangaLibrary.Progress? = nil, newChapters: Int = 0, listed: Int? = nil,
                    bookmark: String? = nil, added: Date? = nil) {
            self.comic = comic; self.progress = progress; self.newChapters = newChapters; self.listed = listed
            self.bookmark = bookmark; self.added = added
        }

        /// The chapter being read and how many there are ("7/24"). A comic whose chapters come in groups counts to the
        /// end of the group being read. Nil when the number of chapters isn't known.
        public var count: (read: Int, total: Int)? {
            guard let progress else { return listed.flatMap { $0 > 0 ? (0, $0) : nil } }
            let read = progress.chapterIndex + 1
            let total = progress.chaptersLeft.map { read + max(0, $0) } ?? progress.chapterCount
            return total >= read && progress.chapterCount > 0 ? (read, max(total, read)) : nil
        }
        /// How much of the comic is behind the viewer, 0 to 1, the pages of the chapter in hand counted.
        public var fraction: Double {
            guard let count, count.total > 0, let progress else { return 0 }
            let page = progress.pageCount > 0 ? Double(min(progress.page + 1, progress.pageCount)) / Double(progress.pageCount) : 0
            return min(1, max(0, (Double(count.read - 1) + page) / Double(count.total)))
        }
    }

    public static func entries(category: Category, favorites: [MangaLibrary.Favorite], history: [MangaLibrary.Progress],
                               bookmarks: [MangaLibrary.Bookmark], cached: [MangaComic], updates: MangaUpdates,
                               sort: MangaLibrary.FavoriteSort, showsFavorites: Bool = true, showsHistory: Bool = true) -> [Entry] {
        let progress = Dictionary(history.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saved = Dictionary(favorites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let marked = MangaLibrary.bookmarkedComics(bookmarks)
        let marks = Dictionary(marked.map { ($0.comic.identity, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var entries: [Entry] = []
        func add(_ comic: MangaComic) {
            let id = comic.identity
            guard seen.insert(id).inserted else { return }
            entries.append(Entry(comic: comic, progress: progress[id], newChapters: saved[id] == nil ? 0 : updates.newChapters(id),
                                 listed: updates.latest[id], bookmark: marks[id]?.chapterTitle, added: saved[id]?.added))
        }
        switch category {
        case .all:
            if showsFavorites { favorites.forEach { add($0.comic) } }
            if showsHistory { history.forEach { add($0.comic) } }
            marked.forEach { add($0.comic) }
            cached.forEach(add)
        case .favorites: favorites.forEach { add($0.comic) }
        case .reading: history.forEach { add($0.comic) }
        case .new: favorites.filter { updates.newChapters($0.id) > 0 }.forEach { add($0.comic) }
        case .bookmarks: marked.forEach { add($0.comic) }
        case .cached: cached.forEach(add)
        }
        return sorted(entries, by: sort)
    }

    /// Ties, and comics a sort says nothing about, keep the order they came in.
    static func sorted(_ entries: [Entry], by sort: MangaLibrary.FavoriteSort) -> [Entry] {
        func stable(_ before: (Entry, Entry) -> Bool?) -> [Entry] {
            entries.enumerated().sorted { before($0.element, $1.element) ?? ($0.offset < $1.offset) }.map(\.element)
        }
        /// Later first; a comic without a date after those with one.
        func later(_ one: Date?, _ other: Date?) -> Bool? {
            switch (one, other) {
            case let (a?, b?): a == b ? nil : a > b
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): nil
            }
        }
        switch sort {
        case .updates: return stable { ($0.newChapters > 0) == ($1.newChapters > 0) ? nil : $0.newChapters > 0 }
        case .title:
            return stable {
                switch $0.comic.title.localizedStandardCompare($1.comic.title) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: nil
                }
            }
        case .added: return stable { later($0.added, $1.added) }
        case .recentlyRead: return stable { later($0.progress?.updated, $1.progress?.updated) }
        }
    }

    /// Books standing side by side: which of `widths` share a shelf `room` wide, in order.
    public static func shelves(widths: [Double], room: Double) -> [Range<Int>] {
        var shelves: [Range<Int>] = []
        var start = 0, used = 0.0
        for (index, width) in widths.enumerated() {
            if index > start, used + width > room { shelves.append(start..<index); start = index; used = 0 }
            used += width
        }
        if start < widths.count { shelves.append(start..<widths.count) }
        return shelves
    }

    /// A number from 0 to 1 that is always the same for one comic: its book's thickness and height on the shelf.
    public static func build(_ id: String, salt: UInt64) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 ^ salt
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        hash ^= hash >> 33
        return Double(hash % 1000) / 999
    }

    /// A title down a spine: Chinese, Japanese and Korean stand upright one under another; anything else is turned on
    /// its side by the view (nil here).
    public static func upright(_ title: String, limit: Int) -> String? {
        let letters = title.filter { !$0.isWhitespace }
        let wide = letters.filter { $0.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false }.count
        guard !letters.isEmpty, wide * 2 >= letters.count, limit > 0 else { return nil }
        let turned: [Character: Character] = ["ー": "丨", "—": "丨", "-": "丨", "~": "≀", "～": "≀", "(": "︵", "（": "︵", ")": "︶", "）": "︶", "[": "﹇",
                                              "【": "︻", "]": "﹈", "】": "︼", "「": "﹁", "」": "﹂", "『": "﹃", "』": "﹄", "《": "︽", "》": "︾",
                                              "…": "︙", "，": "︐", ",": "︐", "、": "︑", "。": "︒", "：": "︰", ":": "︰"]
        var shown = Array(letters.prefix(limit)).map { turned[$0] ?? $0 }
        if letters.count > limit { shown[limit - 1] = "︙" }
        return shown.map(String.init).joined(separator: "\n")
    }
}

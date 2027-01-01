import Foundation
import os

/// Where the Novels section keeps its files, and the viewer's bookshelf.
public enum NovelLibrary {
    /// A reader can stay open while iCloud replaces its shelf entry. Only local movement should save over it.
    public struct ReaderProgress {
        private var displayed: (Int, Double)?
        public init() {}

        public mutating func moved(to chapter: Int, position: Double, relayout: Bool = false) -> Bool {
            defer { displayed = (chapter, position) }
            return !relayout && (displayed?.0 != chapter || displayed?.1 != position)
        }
    }

    public static var root: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Novels", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/Novels", directoryHint: .isDirectory)
        #endif
    }
    /// Where a book's offline copy lives: its table of contents and the chapters read or saved (#1816).
    ///
    /// Application Support wherever there is one, so the system never reclaims a saved chapter when space runs low
    /// and a book still reads with no network; it is left out of device backups, since the source can always give
    /// the text again. Apple TV has only Caches. `NovelBooks` keeps the folder under `textLimit` on every system.
    /// Text saved in Caches by earlier versions moves over once.
    static let cache: URL = {
        let caches = URL.cachesDirectory.appending(path: "com.tvbox.yingxia/NovelText", directoryHint: .isDirectory)
        #if os(tvOS)
        return caches
        #else
        var folder = URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/NovelText", directoryHint: .isDirectory)
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path), manager.fileExists(atPath: caches.path) {
            try? manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.moveItem(at: caches, to: folder)
        }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
        #endif
    }()

    /// The space the saved text may take before the books touched longest ago are dropped. A chapter is a few tens of
    /// kilobytes, so this is thousands of chapters.
    static let textLimit: Int64 = 256 * 1024 * 1024

    /// Books imported from a local file use this source key. It is never a real book-source address, so the normal
    /// source path is skipped for them: their chapters and text are already stored on the device.
    public static let localSourceKey = "local-import"

    /// Whether a book was imported from a local file rather than a Legado source.
    public static func isLocal(_ book: NovelBook) -> Bool { book.sourceKey == localSourceKey }

    /// A book on the shelf, and where reading stopped in it.
    public struct ShelfBook: Codable, Hashable, Sendable, Identifiable {
        public var book: NovelBook
        public var added: Date
        public var chapterIndex: Int
        public var chapterTitle: String
        public var chapterCount: Int
        /// How far into the chapter, 0–1.
        public var position: Double
        /// For an audiobook, where in the chapter listening stopped, in seconds (#1130).
        public var seconds: Double?
        public var updated: Date
        /// Places the viewer marked (#1452), in reading order.
        public var bookmarks: [NovelBookmark]
        /// Chapters added since the reader last saw this book; clears once they read up to the latest chapter.
        public var newChapters: Int
        /// The end of the contents when this place was saved. The badge shrinks as the reader
        /// advances, so it cannot tell whether the reader had caught up before the next update.
        private var chapterCountAtRead: Int?
        /// When `newChapters` last grew: until another book is read after that, the book leads the shelf.
        public var newSince: Date?
        /// A cover the reader picked from another source's copy of this book (#2046), in the
        /// source's own cover form (`url,{"headers":…}`); nil reads the book's own cover.
        public private(set) var coverOverride: String?
        /// When the cover was picked or put back, so the later choice wins between devices: with the cover alone, one
        /// put back on this device came back from another.
        public private(set) var coverChosen: Date?
        public mutating func chooseCover(_ cover: String?, at date: Date = Date()) {
            coverOverride = cover?.isEmpty == true ? nil : cover
            coverChosen = date
        }
        private mutating func takeCover(of other: ShelfBook) {
            guard (other.coverChosen ?? .distantPast) > (coverChosen ?? .distantPast) else { return }
            coverOverride = other.coverOverride
            coverChosen = other.coverChosen
        }
        /// One shelf entry per title and author, whichever source it is read from.
        public var id: String { book.match }
        public init(book: NovelBook, added: Date = Date(), chapterIndex: Int = 0, chapterTitle: String = "", chapterCount: Int = 0, position: Double = 0,
                    updated: Date = Date(), bookmarks: [NovelBookmark] = [], newChapters: Int = 0) {
            self.book = book; self.added = added; self.chapterIndex = chapterIndex; self.chapterTitle = chapterTitle
            self.chapterCount = chapterCount; self.position = position; self.updated = updated; self.bookmarks = bookmarks
            self.newChapters = newChapters
        }
        /// Shelves saved before bookmarks have none.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            book = try c.decode(NovelBook.self, forKey: .book)
            added = ((try? c.decodeIfPresent(Date.self, forKey: .added)) ?? nil) ?? Date()
            chapterIndex = ((try? c.decodeIfPresent(Int.self, forKey: .chapterIndex)) ?? nil) ?? 0
            chapterTitle = ((try? c.decodeIfPresent(String.self, forKey: .chapterTitle)) ?? nil) ?? ""
            chapterCount = ((try? c.decodeIfPresent(Int.self, forKey: .chapterCount)) ?? nil) ?? 0
            position = ((try? c.decodeIfPresent(Double.self, forKey: .position)) ?? nil) ?? 0
            seconds = ((try? c.decodeIfPresent(Double.self, forKey: .seconds)) ?? nil)
            updated = ((try? c.decodeIfPresent(Date.self, forKey: .updated)) ?? nil) ?? added
            bookmarks = ((try? c.decodeIfPresent([NovelBookmark].self, forKey: .bookmarks)) ?? nil) ?? []
            newChapters = ((try? c.decodeIfPresent(Int.self, forKey: .newChapters)) ?? nil) ?? 0
            chapterCountAtRead = try? c.decodeIfPresent(Int.self, forKey: .chapterCountAtRead)
            newSince = (try? c.decodeIfPresent(Date.self, forKey: .newSince)) ?? nil
            coverOverride = (try? c.decodeIfPresent(String.self, forKey: .coverOverride)) ?? nil
            coverChosen = (try? c.decodeIfPresent(Date.self, forKey: .coverChosen)) ?? nil
        }
        /// The book as shown: with the picked cover over its source's own (#2046).
        public var displayBook: NovelBook {
            guard let coverOverride, !coverOverride.isEmpty else { return book }
            var shown = book
            shown.cover = coverOverride
            return shown
        }
        public var started: Bool { chapterIndex > 0 || position > 0 || !chapterTitle.isEmpty }
        /// New chapters still ahead of the reading place: never more than the chapters after it, never below 0.
        public static func unreadNew(_ new: Int, count: Int, chapterIndex: Int) -> Int {
            max(0, min(new, count - chapterIndex - 1))
        }
        /// A reader already open during a refresh may still have the old contents. Keep
        /// additions outside that list, and only count readable chapters within it.
        public mutating func read(_ chapter: NovelChapter, of book: NovelBook, count: Int, chapters: [NovelChapter]? = nil) {
            if self.book.id != book.id {
                chapterCount = count
                newChapters = 0
                newSince = nil
            }
            self.book = book
            chapterIndex = chapter.index
            chapterTitle = chapter.title
            chapterCount = max(chapterCount, count)
            chapterCountAtRead = count
            newChapters = Self.unreadNew(newChapters, count: chapterCount, chapterIndex: chapterIndex)
            if newChapters > 0, let chapters, chapters.count == chapterCount {
                newChapters = chapters.dropFirst(chapterIndex + 1).lazy.filter { !$0.isVolume }.prefix(newChapters).count
            }
        }

        /// Saves where reading stopped in a chapter. `updated` — when the place was reached, which orders the shelf
        /// and sync — moves only when the place does: reopening a book, leaving the reader or the app going to the
        /// background saves the same place again, and that must not make the book look read later (#8254).
        /// True when the place moved.
        @discardableResult
        public mutating func record(_ chapter: NovelChapter, of book: NovelBook, count: Int, position: Double, seconds: Double? = nil,
                                    chapters: [NovelChapter]? = nil, at date: Date = Date()) -> Bool {
            let clamped = min(1, max(0, position))
            let moved = self.book.id != book.id || chapterIndex != chapter.index || chapterTitle != chapter.title
                || self.position != clamped || self.seconds != seconds
            read(chapter, of: book, count: count, chapters: chapters)
            self.position = clamped
            self.seconds = seconds
            if moved { updated = date }
            return moved
        }

        /// This copy's bookmarks and chapter updates with the reading place of `recent`, the copy read more recently
        /// (#8254). Two devices that changed the same book — one reading on, one only marking a bookmark or finding
        /// new chapters — keep the later place and lose none of the other changes.
        public func takingPlace(of recent: ShelfBook) -> ShelfBook {
            guard book.id == recent.book.id else {
                // Sync carries no contents. Match the bookmarks when the reader has the new source's chapters.
                var entry = recent
                entry.bookmarks = bookmarks
                entry.takeCover(of: self)
                return entry
            }
            var entry = self
            entry.book = recent.book
            entry.added = min(added, recent.added)
            entry.chapterIndex = recent.chapterIndex
            entry.chapterTitle = recent.chapterTitle
            entry.chapterCount = max(chapterCount, recent.chapterCount)
            entry.position = recent.position
            entry.seconds = recent.seconds
            entry.updated = recent.updated
            entry.chapterCountAtRead = recent.chapterCountAtRead ?? chapterCountAtRead
            entry.newChapters = Self.unreadNew(max(newChapters, recent.newChapters), count: entry.chapterCount,
                                               chapterIndex: entry.chapterIndex)
            entry.newSince = entry.newChapters > 0 ? [newSince, recent.newSince].compactMap { $0 }.max() : nil
            entry.takeCover(of: recent)
            return entry
        }

        /// A fresh table of contents has `count` chapters. One that grew since the last open means new chapters, but
        /// only when a count was known before, so the first open of a book doesn't badge every chapter as new.
        public mutating func found(chapters count: Int, at date: Date = Date()) {
            if started, chapterCountAtRead == nil, chapterCount > 0 {
                chapterCountAtRead = countWhenRead
            }
            let grew = chapterCount > 0 && count > chapterCount
            // A shorter table of contents (another source, chapters merged) can leave fewer chapters ahead.
            newChapters = Self.unreadNew(newChapters + (grew ? count - chapterCount : 0), count: count, chapterIndex: chapterIndex)
            if grew { newSince = date }
            chapterCount = count
        }

        /// Older shelves only knew the badge and when it arrived.
        private var countWhenRead: Int {
            chapterCountAtRead ?? ((newSince ?? .distantFuture) > updated ? chapterCount - newChapters : chapterCount)
        }

        public mutating func found(chapters: [NovelChapter], at date: Date = Date()) {
            // The shelf shows the last readable chapter before reading starts. A rename alone isn't a new chapter (#10655).
            if let title = chapters.last(where: { !$0.isVolume })?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                book.lastChapter = title
            }
            guard !chapters.isEmpty, chapters.count != chapterCount else { return }
            let previous = chapterCount, since = newSince
            found(chapters: chapters.count, at: date)
            if previous > 0, chapters.count > previous {
                let headings = chapters[previous...].count(where: \.isVolume)
                newChapters = max(0, newChapters - headings)
                if headings == chapters.count - previous { newSince = since }
            }
        }

        /// A shelf tap can move past the former last chapter. Continue on the details page
        /// and audiobook playback still resume the exact saved place.
        public func readingStart(in chapters: [NovelChapter], fromShelf: Bool) -> (chapter: Int, position: Double) {
            guard started else { return (chapters.first { !$0.isVolume }?.index ?? 0, 0) }
            let unchanged = chapters.indices.contains(chapterIndex) && !chapters[chapterIndex].isVolume
                && (chapterTitle.isEmpty || NovelChapterMatch.key(chapters[chapterIndex].title) == NovelChapterMatch.key(chapterTitle))
            let index = unchanged ? chapterIndex : NovelChapterMatch.index(title: chapterTitle, index: chapterIndex, in: chapters)
            guard let index else { return (0, 0) }
            let end = countWhenRead
            if fromShelf, !book.isAudio, newChapters > 0, unchanged, index < end, end < chapters.count,
               chapters[(index + 1)..<end].allSatisfy(\.isVolume),
               let first = chapters[end...].first(where: { !$0.isVolume }) {
                return (first.index, 0)
            }
            return (index, position)
        }

        /// Adds a bookmark, keeping them in reading order.
        public mutating func mark(_ bookmark: NovelBookmark) {
            bookmarks.removeAll { $0.id == bookmark.id }
            let at = bookmarks.firstIndex { ($0.chapterIndex, $0.position) > (bookmark.chapterIndex, bookmark.position) } ?? bookmarks.count
            bookmarks.insert(bookmark, at: at)
        }

        public func matchedBookmarks(in chapters: [NovelChapter]) -> [NovelBookmark] {
            bookmarks.map { mark in
                let old = mark.chapterIndex
                if chapters.indices.contains(old), chapters[old].title == mark.chapterTitle, !chapters[old].isVolume { return mark }
                guard let index = NovelChapterMatch.index(title: mark.chapterTitle, index: old, in: chapters, clamp: false) else { return mark }
                var moved = mark
                moved.chapterIndex = index
                moved.chapterTitle = chapters[index].title
                return moved
            }.sorted { ($0.chapterIndex, $0.position) < ($1.chapterIndex, $1.position) }
        }

        /// Reads on from another source's copy (#1450): the place and the bookmarks move to the same chapters there,
        /// found by title, else by number.
        public mutating func follow(_ book: NovelBook, chapters: [NovelChapter]) {
            self.book = book
            if let index = NovelChapterMatch.index(title: chapterTitle, index: chapterIndex, in: chapters) {
                chapterIndex = index; chapterTitle = chapters[index].title
            }
            bookmarks = matchedBookmarks(in: chapters)
            chapterCount = chapters.count
            chapterCountAtRead = chapters.count
            newChapters = 0
            newSince = nil
        }
    }

    /// Moves the shelf's entry for `old` to another source's copy (#1450), the place and bookmarks with it, where it stood.
    /// A shelf entry the new copy already made (reading it records it, and its author can differ) gives way to it.
    /// `old` need only be the same book (#2308, #2315): the entry is found by its exact identity, else by title when
    /// the sources disagree on the author or one leaves it out.
    /// False when `old` isn't on the shelf.
    @discardableResult
    public static func switchSource(_ shelf: inout [ShelfBook], from old: NovelBook, to book: NovelBook, chapters: [NovelChapter]) -> Bool {
        // The old copy by its key, else by its title; not the new copy itself, which a title alone also finds once the
        // switch has been made: then there is nothing left to switch.
        guard let index = shelf.firstIndex(where: { $0.id == old.match })
                ?? looseIndex(shelf, for: old).flatMap({ shelf[$0].id == book.match ? nil : $0 }) else { return false }
        var entry = shelf.remove(at: index)
        entry.follow(book, chapters: chapters)
        shelf.removeAll { $0.id == entry.id }
        shelf.insert(entry, at: min(index, shelf.count))
        return true
    }

    /// The one shelf entry that is the same book spelled differently (#2308). Nil when none is, or when more than one
    /// could be: a title alone, with no author on one side, mustn't put one book's place on another of the same name.
    public static func looseIndex(_ shelf: [ShelfBook], for book: NovelBook) -> Int? {
        let matches = shelf.indices.filter { shelf[$0].book.sameBook(as: book) }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The shelf as it is shown: a book whose new chapters were found after the books beside it were last read goes
    /// before them, and the rest keep their saved order, most recently read first. Once another book is read it goes
    /// first again, or a book without new chapters (an imported file never has any) would stay behind every serial
    /// (#7270). Only the display is reordered, so nothing here touches sync or backup.
    public static func shown(_ shelf: [ShelfBook]) -> [ShelfBook] {
        func since(_ entry: ShelfBook) -> Date? {
            guard entry.newChapters > 0, let date = entry.newSince, date > entry.updated else { return nil }
            return date
        }
        let updated = shelf.compactMap { entry in since(entry).map { (entry: entry, date: $0) } }.sorted { $0.date > $1.date }
        var order: [ShelfBook] = []
        order.reserveCapacity(shelf.count)
        // An index into `updated`, not `removeFirst()`: taking from the front of an array shifts
        // everything after it, so weaving a long shelf's updated books in was quadratic.
        var next = updated.startIndex
        for entry in shelf where since(entry) == nil {
            while next < updated.endIndex, updated[next].date > entry.updated { order.append(updated[next].entry); next += 1 }
            order.append(entry)
        }
        order += updated[next...].map(\.entry)
        return order
    }

    /// The books reading has started in, the one read last first, for Watch Now's row of them (#10787). Unlike `shown`,
    /// a book with new chapters keeps its place until it is read.
    public static func recentlyRead(_ shelf: [ShelfBook]) -> [ShelfBook] {
        shelf.filter(\.started).sorted { $0.updated > $1.updated }
    }

    /// Whether `recentlyRead` would hold anything, for a page that only asks if the row shows:
    /// filtering and sorting the whole shelf to test it for emptiness ran on every redraw.
    public static func hasRecentlyRead(_ shelf: [ShelfBook]) -> Bool {
        shelf.contains(where: \.started)
    }

    /// How the shelf is ordered (#8490): as it always was — recently read first, books with new
    /// chapters woven in — or by title, author or when each was added, for a shelf long enough
    /// that finding a book by its name beats finding it by when it was read.
    public enum ShelfSort: String, CaseIterable, Sendable {
        case recent, title, author, added
    }

    public static func sorted(_ shelf: [ShelfBook], by sort: ShelfSort) -> [ShelfBook] {
        switch sort {
        case .recent:
            return shown(shelf)
        case .title:
            return shelf.sorted { $0.book.name.localizedStandardCompare($1.book.name) == .orderedAscending }
        case .author:
            return shelf.sorted {
                let byAuthor = $0.book.author.localizedStandardCompare($1.book.author)
                return byAuthor == .orderedSame
                    ? $0.book.name.localizedStandardCompare($1.book.name) == .orderedAscending
                    : byAuthor == .orderedAscending
            }
        case .added:
            return shelf.sorted { $0.added > $1.added }
        }
    }

    /// The shelf as saved, without the second entry of a book saved twice under two spellings of its author, which
    /// now count as one (the first, most recent, is kept).
    public static func distinct(_ shelf: [ShelfBook]) -> [ShelfBook] {
        var seen = Set<String>()
        return shelf.filter { seen.insert($0.id).inserted }
    }

    public static func load<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        try? JSONDecoder().decode(type, from: Data(contentsOf: root.appendingPathComponent(name)))
    }
    public static func save<T: Encodable>(_ value: T, as name: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: root.appendingPathComponent(name), options: .atomic) }
    }
}

/// A place the viewer marked in a book: the chapter (its number and title, so it survives a change of source) and how
/// far into it, with the words there to recognise it by.
public struct NovelBookmark: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var chapterIndex: Int
    public var chapterTitle: String
    /// How far into the chapter, 0–1, as the shelf keeps the reading place.
    public var position: Double
    public var excerpt: String
    public var created: Date
    /// What the reader wrote about the place (#7935). Optional, so shelves saved before it load as they are.
    public var note: String?
    public init(id: UUID = UUID(), chapterIndex: Int, chapterTitle: String, position: Double, excerpt: String, created: Date = Date(), note: String? = nil) {
        self.id = id; self.chapterIndex = chapterIndex; self.chapterTitle = chapterTitle
        self.position = min(1, max(0, position)); self.excerpt = excerpt; self.created = created; self.note = note
    }
}

/// Finds a chapter in another source's table of contents: the same title (ignoring spaces and punctuation; the one
/// nearest the old number when several share it), else the same name without its chapter number (sources number the
/// same chapter differently), else the same number.
public enum NovelChapterMatch {
    public static func key(_ title: String) -> String { title.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// A chapter title without its leading number ("第一章 重生" → "重生"), so the same chapter matches when sources
    /// number it differently ("第1章 重生" is the same chapter). A title that is only its number has no name left.
    static func strippedTitle(_ title: String) -> String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("第") else { return key(title) }
        let numerals: Set<Character> = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十", "百", "千", "万", "零", "〇", "两",
                                        "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖", "拾", "佰", "仟"]
        var i = text.index(after: text.startIndex)
        while i < text.endIndex && (text[i].isNumber || numerals.contains(text[i])) { i = text.index(after: i) }
        guard i < text.endIndex, "章节回集话卷篇部幕段".contains(text[i]) else { return key(title) }
        return key(String(text[text.index(after: i)...]))
    }

    /// The number a chapter title states, when it states one at its head: "第123章", "第十二章", "123",
    /// "123 相遇". A number buried in a name ("第2章 2024年") isn't the chapter's.
    static func chapterNumber(_ title: String) -> Int? {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .map { character -> Character in
                guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
                      (0xFF10...0xFF19).contains(scalar.value) else { return character }
                return Character(UnicodeScalar(scalar.value - 0xFF10 + 0x30)!)
            }
        let head = String(text)
        if head.hasPrefix("第") {
            let body = head.dropFirst()
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty {
                let rest = body.dropFirst(digits.count)
                if let mark = rest.first, "章节回集话卷篇部幕段".contains(mark) { return Int(digits) }
                return nil
            }
            let numerals = body.prefix { "一二三四五六七八九十百千万零〇两".contains($0) }
            guard !numerals.isEmpty, let mark = body.dropFirst(numerals.count).first,
                  "章节回集话卷篇部幕段".contains(mark) else { return nil }
            return chineseNumber(String(numerals))
        }
        let digits = head.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 6 else { return nil }
        let rest = head.dropFirst(digits.count)
        // The whole title, or a number set off from its name: "123", "123 相遇", "123.相遇".
        guard rest.isEmpty || rest.first.map({ $0.isWhitespace || ".、:：-—_·".contains($0) }) == true else { return nil }
        return Int(digits)
    }

    /// Chinese numerals as chapter headings write them (第一百零三章); nil for a shape that isn't a number.
    private static func chineseNumber(_ text: String) -> Int? {
        let digits: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
                                        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        let places: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "万": 10000]
        var total = 0, pending: Int?
        for character in text {
            if let digit = digits[character] {
                guard pending == nil || pending == 0 else { return nil }
                pending = digit
            } else if let place = places[character] {
                if place == 10000 {
                    guard total < 100_000 else { return nil }
                    total = (total + (pending ?? 0)) * place
                } else {
                    total += (pending ?? 1) * place
                }
                pending = nil
            } else { return nil }
        }
        let value = total + (pending ?? 0)
        return value > 0 ? value : nil
    }

    public static func index(title: String, index: Int, in chapters: [NovelChapter], clamp: Bool = true) -> Int? {
        let wanted = key(title)
        if !wanted.isEmpty {
            let same = chapters.filter { !$0.isVolume && key($0.title) == wanted }
            if let nearest = same.min(by: { abs($0.index - index) < abs($1.index - index) }) { return nearest.index }
            // The titles differ only in how the chapter is numbered: match by the name after the number, before
            // falling back to the number, which another source's list may not share.
            let rest = strippedTitle(title)
            if !rest.isEmpty {
                let sameName = chapters.filter { !$0.isVolume && strippedTitle($0.title) == rest }
                if let nearest = sameName.min(by: { abs($0.index - index) < abs($1.index - index) }) { return nearest.index }
            }
            // A title that is only its number ("第123章", "123") has no name to match by, and the other
            // source may write that number its own way ("123 相遇"): match the number itself, rather
            // than the old place in the list, which volumes and prologues shift between sources.
            if let number = chapterNumber(title) {
                let sameNumber = chapters.filter { !$0.isVolume && chapterNumber($0.title) == number }
                if let nearest = sameNumber.min(by: { abs($0.index - index) < abs($1.index - index) }) { return nearest.index }
            }
        }
        guard !chapters.isEmpty, clamp || chapters.indices.contains(index) else { return nil }
        let at = min(max(0, index), chapters.count - 1)
        // A volume heading isn't read: the chapter after it.
        return chapters[at...].first { !$0.isVolume }?.index ?? chapters[..<at].last { !$0.isVolume }?.index
    }
}

/// One search result: the same book from every source that listed it, the first source's copy first.
public struct NovelSearchHit: Sendable, Identifiable, Hashable {
    public var books: [NovelBook]
    /// The first book's `match`, worked out once: search looks up every book every source answers with by it.
    public let id: String
    /// The first book's title and author as `match` reads them, for ranking.
    let name: String, author: String
    public var book: NovelBook { books[0] }
    public init(books: [NovelBook]) {
        self.books = books
        name = NovelBook.normalized(books[0].name)
        author = NovelBook.normalizedAuthor(books[0].author)
        // `match`, not name and author alone: an audiobook is another book than the text of the same
        // title, so the two keep separate cards instead of merging into whichever arrived first.
        id = books[0].match
    }
}

/// What a book or comic search matches: the title, or the author (#2974, #10039).
public enum CatalogSearchDimension: String, CaseIterable, Sendable {
    case title, author
}

/// How closely a book or comic search filters the answers a source returns.
public enum CatalogSearchMode: String, CaseIterable, Sendable {
    case fuzzy, exact
}

/// Pure matching policy shared by the book and comic searches and their tests (#10039): the comic search
/// page offers the same Title/Author and Fuzzy/Exact choices as the book one, and a comic's subtitle
/// (often its author) stands where a book's author does.
public struct CatalogSearchMatcher: Sendable {
    private let keyword: String
    private let normalizedKeyword: String
    private let dimension: CatalogSearchDimension
    private let mode: CatalogSearchMode

    public init(keyword: String, dimension: CatalogSearchDimension, mode: CatalogSearchMode) {
        self.init(keyword: keyword, normalizedKeyword: NovelBook.normalized(keyword), dimension: dimension, mode: mode)
    }

    init(keyword: String, normalizedKeyword: String, dimension: CatalogSearchDimension, mode: CatalogSearchMode) {
        self.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        self.normalizedKeyword = normalizedKeyword
        self.dimension = dimension
        self.mode = mode
    }

    public func matches(name: String, author: String) -> Bool {
        switch mode {
        case .fuzzy:
            guard dimension == .author else { return true }
            return NovelBook.normalizedAuthor(author).contains(normalizedKeyword)
        case .exact:
            guard !keyword.isEmpty else { return true }
            let value = dimension == .title ? name : author
            return value.localizedCaseInsensitiveContains(keyword)
        }
    }
}

/// Refresh a few shelf books at a time, sharing the same request with a tap on a book.
@MainActor public final class NovelShelfChecks {
    private var pending: [NovelBook] = []
    private var running: [String: Task<[NovelChapter]?, Never>] = [:]
    private var started: Set<String> = []
    private let fetch: @MainActor (NovelBook) async throws -> [NovelChapter]
    private let receive: @MainActor (NovelBook, [NovelChapter]) -> Void

    public init(fetch: @escaping @MainActor (NovelBook) async throws -> [NovelChapter] = { try await NovelBooks.shared.checkChapters($0) },
                receive: @escaping @MainActor (NovelBook, [NovelChapter]) -> Void) {
        self.fetch = fetch
        self.receive = receive
    }

    /// Check one book behind an opening that did not wait for it, unless already checked or queued.
    public func start(_ book: NovelBook) {
        guard !NovelLibrary.isLocal(book) else { return }
        if let index = pending.firstIndex(where: { $0.id == book.id }) { pending.remove(at: index) }
        check(book)
    }

    public func start(_ shelf: [NovelLibrary.ShelfBook]) {
        // Re-entering while a slow source is running may bring new books or sources.
        if running.isEmpty { started.removeAll() }
        pending = shelf.reversed().map(\.book).filter { !NovelLibrary.isLocal($0) && !started.contains($0.id) }
        fill()
    }

    private func fill() {
        while running.count < 3, let book = pending.popLast() {
            check(book)
        }
    }

    private func check(_ book: NovelBook) {
        guard started.insert(book.id).inserted else { return }
        running[book.id] = Task {
            defer { running[book.id] = nil; fill() }
            guard let chapters = try? await fetch(book), !chapters.isEmpty else { return nil }
            receive(book, chapters)
            return chapters
        }
    }

    /// Asks every book again, even one this visit already checked, and returns once all of them have answered.
    public func restart(_ shelf: [NovelLibrary.ShelfBook]) async {
        let books = shelf.map(\.book).filter { !NovelLibrary.isLocal($0) }
        let again = Set(books.map(\.id))
        started.subtract(again)
        // Books still queued keep their place; the rest go to the back of the queue.
        let queued = Set(pending.map(\.id))
        pending += books.reversed().filter { !queued.contains($0.id) && running[$0.id] == nil }
        fill()
        while !Task.isCancelled, let task = running.values.first {
            _ = await task.value
        }
    }

    public func result(for book: NovelBook) async -> [NovelChapter]? {
        // A tap need not wait for the entire queue ahead of it.
        if let index = pending.firstIndex(where: { $0.id == book.id }) {
            check(pending.remove(at: index))
        }
        return await running[book.id]?.value
    }
}

/// Books from their sources, through NovelRuntime, with tables of contents and chapters kept on disk.
public actor NovelBooks {
    public static let shared = NovelBooks()
    private var reading: [String: Task<NovelContent, Error>] = [:]
    /// Details and refreshed tables of contents already being fetched, by book: switching source on a
    /// shelf book asks for both twice at once (the page reloads, and the shelf migration fetches too).
    private var fetchingDetails: [String: Task<NovelBook, Error>] = [:]
    private var fetchingChapters: [String: Task<[NovelChapter], Error>] = [:]
    /// When each book's folder was last marked touched by reading, so the mark is at most daily.
    private var touched: [String: Date] = [:]

    static func source(_ key: String) async throws -> NovelSource {
        await NovelSources.shared.loaded()
        if let source = NovelSources.shared.source(key) { return source }
        // Its list may be here without its sources: synced from another device, and not downloaded yet (#7294).
        await NovelSources.shared.downloadMissing()
        guard let source = NovelSources.shared.source(key) else {
            throw TVError.unsupported(L10n.text("This book's source is no longer in your book source lists."))
        }
        return source
    }

    // MARK: Search

    /// Searches `sources` a few at a time; each source's answer arrives as it comes. Stops when the stream is dropped.
    /// The width follows the JavaScript lane Global Search uses (default 20, up to 30 in Settings), so a big book
    /// source list no longer crawls at a fixed 16 sources at a time. A source spends its search waiting on its site,
    /// so the extra lanes overlap network time rather than competing for CPU.
    public nonisolated static func search(_ keyword: String, in sources: [NovelSource], concurrency: Int = SearchWidths.width(.javascript))
        -> AsyncStream<(source: NovelSource, result: Result<[NovelBook], Error>)> {
        let width = max(1, concurrency)
        let began = Date()
        return AsyncStream { continuation in
            let task = Task {
                // While the search runs, Cloudflare checks its sources trigger stay out of sight
                // (#8126): they pass silently or that source fails this search, instead of each
                // site's human check coming forward in turn. Book sources answer checks in
                // NovelHTTP now, so the relay has to know a search is running.
                await CloudflareRelay.shared.searchBegan()
                await withTaskGroup(of: (NovelSource, Result<[NovelBook], Error>).self) { group in
                    var queue = sources[...]
                    func next() -> Bool {
                        guard let source = queue.popFirst() else { return false }
                        group.addTask {
                            do { return (source, .success(try await NovelRuntime.shared.search(source, keyword: keyword, page: 1))) }
                            catch { return (source, .failure(error)) }
                        }
                        return true
                    }
                    for _ in 0..<width where next() {}
                    while let (source, result) = await group.next() {
                        if Task.isCancelled { group.cancelAll(); break }
                        continuation.yield((source: source, result: result))
                        _ = next()
                    }
                }
                await CloudflareRelay.shared.searchEnded()
                continuation.finish()
                let seconds = String(format: "%.1f", Date().timeIntervalSince(began))
                Diagnostics.shared.record(.info, "novel.search", "sources=\(sources.count) width=\(width) elapsed=\(seconds)s")
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Adds `found` to `hits`, joining books with the same title and author. Books whose name doesn't contain the
    /// keyword (some sources answer every search with their front page) go after the ones that do. With the author
    /// dimension (#2974), only answers whose author matches are kept, and the rank is by author match instead: a
    /// source's search takes only one keyword, so the client can only filter what the sources return for it.
    public nonisolated static func merge(_ found: [NovelBook], into hits: inout [NovelSearchHit], keyword: String,
                                         dimension: CatalogSearchDimension = .title, mode: CatalogSearchMode = .fuzzy) {
        // This runs on the main thread after every source's answer. Each title is normalized once, not again for every
        // comparison: with a few thousand results from a few hundred sources that took seconds per answer, and the
        // watchdog ended the app (1b60dff9c5c8).
        let wanted = NovelBook.normalized(keyword)
        let matcher = CatalogSearchMatcher(keyword: keyword, normalizedKeyword: wanted, dimension: dimension, mode: mode)
        var position = Dictionary(hits.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for book in found where !book.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !book.url.isEmpty
            && matcher.matches(name: book.name, author: book.author) {
            let hit = NovelSearchHit(books: [book])
            if let index = position[hit.id] {
                if !hits[index].books.contains(where: { $0.sourceKey == book.sourceKey }) { hits[index].books.append(book) }
            } else {
                position[hit.id] = hits.count
                hits.append(hit)
            }
        }
        func rank(_ hit: NovelSearchHit) -> Int {
            switch dimension {
            case .title:
                if hit.name == wanted { return 0 }
                if hit.name.hasPrefix(wanted) { return 1 }
                if hit.name.contains(wanted) || hit.author == wanted { return 2 }
                return 3
            case .author:
                if hit.author == wanted { return 0 }
                if hit.author.hasPrefix(wanted) { return 1 }
                if hit.author.contains(wanted) { return 2 }
                return 3
            }
        }
        // Stable: within a rank, more sources first, then the order they arrived in.
        hits = hits.enumerated().map { (rank: rank($1), offset: $0, hit: $1) }.sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.hit.books.count != b.hit.books.count { return a.hit.books.count > b.hit.books.count }
            return a.offset < b.offset
        }.map(\.hit)
    }

    /// One source searched alone, a page at a time: the explore page's own search field.
    public func search(_ sourceKey: String, keyword: String, page: Int) async throws -> [NovelBook] {
        try await NovelRuntime.shared.search(Self.source(sourceKey), keyword: keyword, page: page)
    }

    // MARK: Explore

    /// The explore lists as last seen (#2121), to show while `exploreKinds` asks the source; nil in incognito.
    public func keptExploreKinds(_ sourceKey: String) async -> [NovelExploreKind]? {
        guard Incognito.remembers(.novels), let source = try? await Self.source(sourceKey) else { return nil }
        return NovelExploreCache.shared.read("kinds\n" + sourceKey, revision: source.revision)
    }
    /// An explore list's first page as last seen, to show while `explore` asks the source; nil in incognito.
    public func keptExplore(_ sourceKey: String, url: String) async -> [NovelBook]? {
        guard Incognito.remembers(.novels), let source = try? await Self.source(sourceKey) else { return nil }
        return NovelExploreCache.shared.read("list\n" + sourceKey + "\n" + url, revision: source.revision)
    }

    public func exploreKinds(_ sourceKey: String) async throws -> [NovelExploreKind] {
        let source = try await Self.source(sourceKey)
        let kinds = try await NovelRuntime.shared.exploreKinds(source)
        if !kinds.isEmpty, Incognito.remembers(.novels) { NovelExploreCache.shared.write(kinds, "kinds\n" + sourceKey, revision: source.revision) }
        return kinds
    }
    public func explore(_ sourceKey: String, url: String, page: Int) async throws -> [NovelBook] {
        let source = try await Self.source(sourceKey)
        let books = try await NovelRuntime.shared.explore(source, url: url, page: page)
        if page == 1, !books.isEmpty, Incognito.remembers(.novels) {
            NovelExploreCache.shared.write(books, "list\n" + sourceKey + "\n" + url, revision: source.revision)
        }
        return books
    }

    // MARK: Local books

    /// Writes a parsed local file into this book's own folder and returns the shelf book. The metadata hash is part
    /// of `id`, so importing the same file twice updates the same copy; importing a changed file makes a new one.
    /// Chapters and text are ordinary JSON, so every reader path (pages, scroll, read-aloud, bookmarks) just works.
    @discardableResult
    public func importLocal(_ parsed: NovelLocalBook.ParsedBook, sourceFile: String) throws -> NovelBook {
        let identity = sourceFile + "|" + parsed.title + "|" + parsed.author
        let url = "local://" + PluginChecksum.sha256(Data(identity.utf8)).prefix(16)
        // OPF language/identifier are kept as book variables: the detail page already shows intro/cover, and
        // overloading intro with metadata would push the book's own description aside.
        var variables: [String: String] = [:]
        if !parsed.language.isEmpty { variables["epub.language"] = parsed.language }
        if !parsed.identifier.isEmpty { variables["epub.identifier"] = parsed.identifier }
        let book = NovelBook(sourceKey: NovelLibrary.localSourceKey, url: url, name: parsed.title, author: parsed.author,
                             kind: parsed.format.rawValue.uppercased(), variables: variables)
        let folder = Self.localFolder(book)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)

        let chapters: [NovelChapter] = parsed.chapters.enumerated().map { index, chapter in
            NovelChapter(index: index, title: chapter.title, url: "local://chapter/\(index)")
        }
        guard let toc = try? JSONEncoder().encode(chapters) else {
            throw TVError.unsupported(L10n.text("The imported book couldn't be saved."))
        }
        try toc.write(to: folder.appendingPathComponent("toc.json"), options: .atomic)
        // The book's own identity beside its text, so a shelf entry whose address no longer hashes to this
        // folder (re-imported under another file name, restored from sync) can still find its copy.
        if let identity = try? JSONEncoder().encode(book) {
            try? identity.write(to: folder.appendingPathComponent("book.json"), options: .atomic)
        }

        // Illustrations live beside the chapter JSON so the reader can draw them offline, and so clearing the
        // network cache never removes them. One folder per book, shared by all its chapters.
        let imageFolder = folder.appendingPathComponent("Images", isDirectory: true)
        if !parsed.images.isEmpty { try? manager.createDirectory(at: imageFolder, withIntermediateDirectories: true) }
        // One picture in memory at a time: read from the book file, written, let go (#6931).
        var written = Set<String>()
        for image in parsed.images where !written.contains(image.file) {
            written.insert(image.file)
            autoreleasepool {
                guard let bytes = parsed.imageData(image) else { return }
                try? bytes.write(to: imageFolder.appendingPathComponent(image.file), options: .atomic)
            }
        }

        for (index, chapter) in parsed.chapters.enumerated() {
            let refs = chapter.images.map {
                NovelContentImage(file: $0.file, source: $0.source, alt: $0.alt)
            }
            let content = NovelContent(title: chapter.title, paragraphs: chapter.paragraphs, images: refs.isEmpty ? nil : refs)
            if let data = try? JSONEncoder().encode(content) {
                try? data.write(to: Self.contentFile(book, chapters[index]), options: .atomic)
            }
        }
        return book
    }

    // MARK: Books

    /// The book's page: intro, cover, the table of contents' address.
    public func details(_ book: NovelBook) async throws -> NovelBook {
        // An imported book carries its own metadata: there is no source to ask.
        guard !NovelLibrary.isLocal(book) else { return book }
        if let running = fetchingDetails[book.id] { return try await running.value }
        let task = Task { try await self.fetchDetails(book) }
        fetchingDetails[book.id] = task
        defer { fetchingDetails[book.id] = nil }
        return try await task.value
    }

    private func fetchDetails(_ book: NovelBook) async throws -> NovelBook {
        let source = try await Self.source(book.sourceKey)
        var filled = try await NovelRuntime.shared.details(source, book: book)
        // Keep what the search found when the page leaves a field out.
        if filled.name.isEmpty { filled.name = book.name }
        if filled.author.isEmpty { filled.author = book.author }
        if filled.cover.isEmpty { filled.cover = book.cover }
        if filled.intro.isEmpty { filled.intro = book.intro }
        if filled.kind.isEmpty { filled.kind = book.kind }
        if filled.lastChapter.isEmpty { filled.lastChapter = book.lastChapter }
        if filled.url.isEmpty { filled.url = book.url }
        filled.sourceKey = book.sourceKey
        return filled
    }

    static func folder(_ book: NovelBook) -> URL {
        if NovelLibrary.isLocal(book) { return Self.localFolder(book) }
        return NovelLibrary.cache.appendingPathComponent(PluginChecksum.sha256(Data(book.id.utf8)), isDirectory: true)
    }

    /// Imported books live outside the trimming cache: their text is the original copy, not a re-fetchable one.
    public static func localFolder(_ book: NovelBook) -> URL {
        let folder = NovelLibrary.root.appendingPathComponent("LocalBooks/" + PluginChecksum.sha256(Data(book.id.utf8)), isDirectory: true)
        // A shelf entry can outlive the address it was imported under: clearing caches, restoring from sync
        // or re-importing under another file name leaves the copy on the device while this folder is empty,
        // and the detail page then reports the book gone. Relink by the identity kept beside the text.
        guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent("toc.json").path),
              let found = relinkedFolder(book, in: NovelLibrary.root.appendingPathComponent("LocalBooks", isDirectory: true))
        else { return folder }
        return found
    }

    /// The one imported copy of `book` under `localBooks`, matched by title and author, or nil when there is
    /// none or more than one: guessing between two copies would open the wrong book.
    static func relinkedFolder(_ book: NovelBook, in localBooks: URL) -> URL? {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: localBooks, includingPropertiesForKeys: nil)) ?? []
        var matches: [URL] = []
        var unclaimed: [URL] = []
        for folder in folders where manager.fileExists(atPath: folder.appendingPathComponent("toc.json").path) {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("book.json")),
                  let kept = try? JSONDecoder().decode(NovelBook.self, from: data) else {
                // Imported before the identity was kept beside the text.
                unclaimed.append(folder)
                continue
            }
            if kept.match == book.match { matches.append(folder) }
        }
        if matches.count == 1 { return matches[0] }
        // A single unclaimed copy is this book's; with several there is no telling them apart.
        guard matches.isEmpty, unclaimed.count == 1 else { return nil }
        if let identity = try? JSONEncoder().encode(book) {
            try? identity.write(to: unclaimed[0].appendingPathComponent("book.json"), options: .atomic)
        }
        return unclaimed[0]
    }

    public func savedChapters(_ book: NovelBook) -> [NovelChapter]? {
        let file = Self.folder(book).appendingPathComponent("toc.json")
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([NovelChapter].self, from: data), !saved.isEmpty else { return nil }
        return saved
    }

    /// The table of contents: the saved copy unless `refresh`, else from the source (and saved).
    public func chapters(_ book: NovelBook, refresh: Bool = false) async throws -> [NovelChapter] {
        // A refresh of a source's book shares one fetch per book (the main-branch dedupe); the shelf check below
        // asks the source live instead (#7894).
        if refresh, !NovelLibrary.isLocal(book) {
            if let running = fetchingChapters[book.id] { return try await running.value }
            let task = Task { try await self.loadChapters(book, refresh: true) }
            fetchingChapters[book.id] = task
            defer { fetchingChapters[book.id] = nil }
            return try await task.value
        }
        return try await loadChapters(book, refresh: refresh)
    }

    private func loadChapters(_ book: NovelBook, refresh: Bool) async throws -> [NovelChapter] {
        // Imported books have no source: refresh still just reads the saved table of contents.
        if !refresh || NovelLibrary.isLocal(book), let saved = savedChapters(book) { return saved }
        if NovelLibrary.isLocal(book) {
            throw TVError.unsupported(L10n.text("This book's text is no longer on this device."))
        }
        do {
            return try await fetchChapters(book, fresh: false)
        } catch {
            // Offline: the saved copy is better than nothing.
            if let saved = savedChapters(book) { return saved }
            throw error
        }
    }

    /// A shelf check needs a live answer. An offline copy can be older than the shelf
    /// synced from another device and must never be reported as a source update.
    public func checkChapters(_ book: NovelBook) async throws -> [NovelChapter] {
        try await fetchChapters(book, fresh: true)
    }

    /// Whether a source's answer has all but lost a long book. Some hand a stand-in to an app that asks a second time: one
    /// entry in place of 7,464, which then took the place of the saved list (#11391). The saved list stays instead.
    static func lostChapters(_ count: Int, saved: Int) -> Bool { saved >= 50 && count * 20 < saved }

    private func fetchChapters(_ book: NovelBook, fresh: Bool) async throws -> [NovelChapter] {
        let file = Self.folder(book).appendingPathComponent("toc.json")
        let source = try await Self.source(book.sourceKey)
        var chapters = try await NovelRuntime.shared.chapters(source, book: book, fresh: fresh)
        for index in chapters.indices { chapters[index].index = index }
        guard !chapters.isEmpty, !Self.lostChapters(chapters.count, saved: savedChapters(book)?.count ?? 0) else {
            throw TVError.unsupported(L10n.text("The source listed no chapters for this book."))
        }
        try? FileManager.default.createDirectory(at: Self.folder(book), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(chapters) { try? data.write(to: file, options: .atomic) }
        return chapters
    }

    private static func contentFile(_ book: NovelBook, _ chapter: NovelChapter) -> URL {
        folder(book).appendingPathComponent("\(chapter.index)-" + PluginChecksum.sha256(Data(chapter.url.utf8)).prefix(12) + ".json")
    }

    public func hasContent(_ book: NovelBook, _ chapter: NovelChapter) -> Bool {
        FileManager.default.fileExists(atPath: Self.contentFile(book, chapter).path)
    }

    /// A chapter's text, saved once read. `chapters` is the table of contents it belongs to (for the next chapter's
    /// address, which some sources' paging needs). When the network answers nothing, a copy already saved (#1816)
    /// is read instead: a downloaded book still turns its pages offline.
    public func content(_ book: NovelBook, chapters: [NovelChapter], index: Int, refresh: Bool = false, pooled: Bool = false) async throws -> NovelContent {
        guard chapters.indices.contains(index) else { throw TVError.unsupported(L10n.text("This chapter is not in the table of contents.")) }
        let chapter = chapters[index]
        let file = Self.contentFile(book, chapter)
        if !refresh, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(NovelContent.self, from: data) {
            touch(book)
            return saved
        }
        if NovelLibrary.isLocal(book) {
            if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(NovelContent.self, from: data) { return saved }
            throw TVError.unsupported(L10n.text("This chapter's text is no longer on this device."))
        }
        let key = file.path
        if let running = reading[key] { return try await running.value }
        let next = chapters[(index + 1)...].first { !$0.isVolume }
        let task = Task { () throws -> NovelContent in
            do {
                let source = try await Self.source(book.sourceKey)
                var content = pooled
                    ? try await NovelRuntime.shared.downloadContent(source, book: book, chapter: chapter, next: next)
                    : try await NovelRuntime.shared.content(source, book: book, chapter: chapter, next: next)
                if content.title.isEmpty { content.title = chapter.title }
                guard !content.paragraphs.isEmpty else { throw TVError.unsupported(L10n.text("The source returned an empty chapter.")) }
                try? FileManager.default.createDirectory(at: Self.folder(book), withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(content) { try? data.write(to: file, options: .atomic) }
                return content
            } catch {
                // Offline: a saved copy is better than nothing, when there is one.
                if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(NovelContent.self, from: data) { return saved }
                throw error
            }
        }
        reading[key] = task
        defer { reading[key] = nil }
        let content = try await task.value
        trimSoon()
        return content
    }

    /// Chapters fetched at once by downloads, however many run: a site is asked no harder for two books than for one.
    static let downloadLanes = 4
    /// Chapters in a row that fail before a download gives up on its source. More than the lanes: the app stopping off
    /// screen fails every chapter under way at once, and that alone must not end the book.
    static let downloadFailures = 5
    private var freeLanes = NovelBooks.downloadLanes
    private var laneWaiters: [CheckedContinuation<Void, Never>] = []
    /// When the next chapter of a paced source may start, by source: the pace is between starts, so the
    /// time a chapter takes counts towards it.
    private var pacedStarts: [String: ContinuousClock.Instant] = [:]

    /// A paced chapter's start: now, or when the previous chapter's interval runs out.
    static func paceStart(after previous: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> ContinuousClock.Instant {
        guard let previous, previous > now else { return now }
        return previous
    }

    /// Books this chapter's start and says how long to wait for it. Booking is one actor step, so chapters
    /// asking together take successive slots instead of all waking at once.
    private func paceWait(sourceKey: String, interval: Duration) -> Duration {
        let now = ContinuousClock.now
        let start = Self.paceStart(after: pacedStarts[sourceKey], now: now)
        pacedStarts[sourceKey] = start + interval
        return now.duration(to: start)
    }
    /// A chapter that waited for a lane after its pace starts later than booked, so the next one is put off with it.
    private func paceStarted(sourceKey: String, interval: Duration) {
        pacedStarts[sourceKey] = max(pacedStarts[sourceKey] ?? .now, .now + interval)
    }

    private func takeLane() async {
        if freeLanes > 0 { freeLanes -= 1; return }
        await withCheckedContinuation { laneWaiters.append($0) }
    }
    private func leaveLane() {
        if laneWaiters.isEmpty { freeLanes += 1 } else { laneWaiters.removeFirst().resume() }
    }

    /// What a download did: chapters saved, chapters it tried and couldn't get, and whether it gave up on the source.
    public struct Download: Equatable, Sendable {
        public var saved = 0, failed = 0, stopped = false
    }
    /// How one chapter of a download ended. `signedIn`: only the reading runtime, which holds the sign-in, got it.
    enum DownloadStep: Sendable { case saved, signedIn, failed, cancelled }

    /// Saves the chapters in `indexes` (skipping the already-on-disk ones) so the book reads with no network (#1816).
    /// A quiet read, like `prefetch`: a chapter that fails does not stop the rest, a run of them does.
    /// Chapters are fetched `downloadLanes` at a time through the pooled runtimes; a source that sets its own pace
    /// (`concurrentRate`) has its chapters start at that pace, as many at once as it allows (`requestOverlap`).
    /// A source that signs in may keep the session in its reading runtime only: a chapter the pool can't get is asked
    /// there, and once that helps the rest go there too.
    /// `progress` is told how many of the chapters it set out to fetch are settled (saved or failed) and how many
    /// there are. Cancelling the caller's task stops it after the chapters under way.
    @discardableResult
    public func downloadChapters(_ book: NovelBook, chapters: [NovelChapter], _ indexes: [Int],
                                 progress: (@MainActor @Sendable (Int, Int) -> Void)? = nil) async -> Download {
        var seen = Set<Int>()
        let wanted = indexes.filter { chapters.indices.contains($0) && !chapters[$0].isVolume && !hasContent(book, chapters[$0]) && seen.insert($0).inserted }
        let source = try? await Self.source(book.sourceKey)
        let pace = source?.requestInterval, signsIn = source?.signsIn == true
        return await Self.download(wanted, lanes: pace == nil ? Self.downloadLanes : source?.requestOverlap ?? 1, progress: progress) { index, reading in
            // The pace is waited out before taking a lane, so a chapter holding its slot does not hold
            // one of the shared lanes away from other books while it waits.
            if let pace {
                let wait = await self.paceWait(sourceKey: book.sourceKey, interval: pace)
                if wait > .zero { try? await Task.sleep(for: wait) }
            }
            await self.takeLane()
            if let pace { await self.paceStarted(sourceKey: book.sourceKey, interval: pace) }
            let step = await self.downloadChapter(book, chapters: chapters, index: index, reading: reading, signsIn: signsIn)
            await self.leaveLane()
            return step
        }
    }

    private func downloadChapter(_ book: NovelBook, chapters: [NovelChapter], index: Int, reading: Bool, signsIn: Bool) async -> DownloadStep {
        guard !Task.isCancelled else { return .cancelled }
        var step = DownloadStep.saved
        var text = try? await content(book, chapters: chapters, index: index, pooled: !reading)
        if text == nil, !reading, signsIn, !Task.isCancelled {
            text = try? await content(book, chapters: chapters, index: index)
            step = .signedIn
        }
        guard let text else { return Task.isCancelled ? .cancelled : .failed }
        if let images = text.images { await NovelLibrary.fetchImages(book, images) }
        return step
    }

    /// The order of a download, apart from what fetches: `fetch` gets a chapter and whether to use the reading runtime.
    static func download(_ wanted: [Int], lanes: Int, progress: (@MainActor @Sendable (Int, Int) -> Void)? = nil,
                         fetch: @escaping @Sendable (Int, Bool) async -> DownloadStep) async -> Download {
        await progress?(0, wanted.count)
        var result = Download(), settled = 0, failuresInARow = 0, reading = false
        await withTaskGroup(of: DownloadStep.self) { group in
            var next = wanted.makeIterator()
            func add() {
                guard !Task.isCancelled, !result.stopped, let index = next.next() else { return }
                group.addTask { [reading] in await fetch(index, reading) }
            }
            for _ in 0..<max(1, lanes) { add() }
            while let step = await group.next() {
                switch step {
                case .saved, .signedIn:
                    result.saved += 1; failuresInARow = 0
                    if step == .signedIn { reading = true }
                case .failed:
                    result.failed += 1; failuresInARow += 1
                    if failuresInARow >= downloadFailures { result.stopped = true }
                case .cancelled: continue
                }
                settled += 1
                await progress?(settled, wanted.count)
                add()
            }
        }
        return result
    }

    /// Which of `chapters` (by position in it) are saved for reading offline, read from one listing
    /// of the book's folder.
    public func savedIndexes(_ book: NovelBook, chapters: [NovelChapter]) -> Set<Int> {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: Self.folder(book).path)) ?? [])
        guard !names.isEmpty else { return [] }
        return Set(chapters.enumerated().filter { !$0.element.isVolume && names.contains(Self.contentFile(book, $0.element).lastPathComponent) }.map(\.offset))
    }

    /// How many of `chapters` are saved for reading offline.
    public func savedCount(_ book: NovelBook, chapters: [NovelChapter]) -> Int {
        savedIndexes(book, chapters: chapters).count
    }

    /// Reads the next few chapters ahead, quietly, so turning to them is instant.
    public func prefetch(_ book: NovelBook, chapters: [NovelChapter], after index: Int, count: Int = 2) async {
        var fetched = 0
        for next in (index + 1)..<min(chapters.count, index + 1 + count * 2) where fetched < count {
            guard !chapters[next].isVolume else { continue }
            fetched += 1
            if hasContent(book, chapters[next]) { continue }
            _ = try? await content(book, chapters: chapters, index: next)
        }
    }

    /// Forgets a book's saved table of contents and chapters.
    public func clear(_ book: NovelBook) {
        try? FileManager.default.removeItem(at: Self.folder(book))
    }

    /// The last count of the default folder and when it was taken. The cache page and Storage Cleanup
    /// both ask within seconds of each other, and a full folder is thousands of chapter files; a count
    /// this fresh is reused. `clearSavedText` forgets it, so the number read back after deleting is
    /// measured. A folder passed in (tests) is always measured.
    private nonisolated static let savedTextCache =
        OSAllocatedUnfairLock<(chapters: Int, bytes: Int64, at: Date)?>(initialState: nil)
    private nonisolated static let savedTextCacheLifetime: TimeInterval = 30

    /// Every saved chapter at once, for the cache page (#4387): how many, and the space the saved text
    /// takes. The storage bar counts this folder as Comics & Books, but the cache page listed only
    /// comics, so the space looked unaccounted for.
    ///
    /// One enumerator pass over the folder. Before, each book's folder was listed three times — once
    /// for the chapter count, then again inside `size(of:)` for the files and their `Images` — and
    /// every file's size was asked for on its own. Chapters are still the `.json` files directly in a
    /// book's folder (`toc.json` aside); bytes are still every file's size, pictures included.
    /// Walks the folder: call it off the main actor.
    public nonisolated static func savedText(in folder: URL? = nil) -> (chapters: Int, bytes: Int64) {
        if folder == nil, let hit = savedTextCache.withLock({ $0 }),
           Date().timeIntervalSince(hit.at) < savedTextCacheLifetime {
            return (hit.chapters, hit.bytes)
        }
        let root = folder ?? NovelLibrary.cache
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var chapters = 0
        var bytes: Int64 = 0
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                    errorHandler: { _, _ in true })
        while let url = walker?.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            bytes += Int64(values.fileSize ?? 0)
            // root/<book>/<chapter>.json — a chapter sits exactly one folder down. By depth, not by path: the walker
            // answers /private/var for a folder asked as /var.
            if walker?.level == 2, url.pathExtension == "json", url.lastPathComponent != "toc.json" {
                chapters += 1
            }
        }
        let found = (chapters: chapters, bytes: bytes)
        if folder == nil { savedTextCache.withLock { $0 = (found.chapters, found.bytes, Date()) } }
        return (chapters, bytes)
    }

    /// Forgets every book's saved table of contents and chapters (#4387). The folder itself stays: it is
    /// created once, marked out of backups, and the next chapter read refills it.
    public nonisolated static func clearSavedText(in folder: URL? = nil) {
        if folder == nil { savedTextCache.withLock { $0 = nil } }
        let root = folder ?? NovelLibrary.cache
        let manager = FileManager.default
        for book in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            try? manager.removeItem(at: book)
        }
    }

    /// Marks a book as read recently (at most once a day per book), so trimming by folder age drops
    /// the books untouched longest — not a downloaded book read offline every day, whose folder
    /// otherwise never changes and was therefore deleted first.
    private func touch(_ book: NovelBook) {
        guard !NovelLibrary.isLocal(book) else { return }
        let folder = Self.folder(book)
        if let last = touched[folder.path], Date().timeIntervalSince(last) < 86_400 { return }
        touched[folder.path] = Date()
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
    }

    // MARK: Space

    private var lastTrim = Date.distantPast

    /// At most every ten minutes, after a chapter is saved: the books touched longest ago give way once the saved
    /// text takes more than `NovelLibrary.textLimit`, so it never grows without bound (#1816).
    private func trimSoon() {
        guard Date().timeIntervalSince(lastTrim) > 600 else { return }
        lastTrim = Date()
        Task.detached(priority: .background) { Self.trim(NovelLibrary.cache, limit: NovelLibrary.textLimit) }
    }

    /// Removes book folders under `root`, the ones changed longest ago first, until the rest fits in 80% of `limit`.
    static func trim(_ root: URL, limit: Int64) {
        let manager = FileManager.default
        guard let books = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var entries = books.map { book in
            (book, (try? book.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast, size(of: book))
        }
        var total = entries.reduce(Int64(0)) { $0 + $1.2 }
        guard total > limit else { return }
        entries.sort { $0.1 < $1.1 }
        for (book, _, size) in entries where total > limit / 10 * 8 {
            try? manager.removeItem(at: book)
            total -= size
        }
    }

    /// The total size of the files in `folder`: a book's chapters, and the pictures in its `Images` folder.
    private static func size(of folder: URL) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let pictures = (try? FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("Images", isDirectory: true),
                                                                      includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return (files + pictures).reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

extension NovelLibrary {
    /// Reads one illustration back for the reader: an imported book's own, or a source illustration already
    /// downloaded into the book's cache folder (#3584). Only files inside this book's own `Images` folder
    /// are accepted, so a crafted content file can't point outside the book's folder.
    public static func imageData(_ book: NovelBook, file: String) -> Data? {
        imageFile(book, file).flatMap { try? Data(contentsOf: $0) }
    }

    private static func imageFile(_ book: NovelBook, _ file: String) -> URL? {
        guard !file.isEmpty, (file as NSString).lastPathComponent == file, !file.hasPrefix(".") else { return nil }
        return NovelBooks.folder(book).appendingPathComponent("Images", isDirectory: true).appendingPathComponent(file)
    }

    /// A source illustration's web address; nil for an imported book's picture, or an address that isn't one.
    static func pictureURL(_ image: NovelContentImage) -> URL? {
        guard let text = image.url else { return nil }
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http", url.host() != nil else { return nil }
        return url
    }

    /// Downloads the source illustrations (#3584) not on this device yet, four at a time, beside the chapter's text,
    /// so they read offline afterwards. One that fails is left out: the chapter shows its caption.
    public static func fetchImages(_ book: NovelBook, _ images: [NovelContentImage], http: HTTPClient = HTTPClient()) async {
        await withTaskGroup(of: Void.self) { group in
            var pending = images.makeIterator()
            func next() {
                guard !Task.isCancelled, let image = pending.next() else { return }
                group.addTask { await fetchImage(book, image, http: http) }
            }
            for _ in 0..<4 { next() }
            while await group.next() != nil { next() }
        }
    }

    public static func fetchImage(_ book: NovelBook, _ image: NovelContentImage, http: HTTPClient = HTTPClient()) async {
        guard !isLocal(book), let url = pictureURL(image), let file = imageFile(book, image.file) else { return }
        await NovelPictureDownloads.shared.fetch(url, headers: image.headers ?? [:], to: file, http: http)
    }

    /// Whether every source illustration in `images` is on this device, or an imported book's.
    public static func hasImages(_ book: NovelBook, _ images: [NovelContentImage]) -> Bool {
        isLocal(book) || images.allSatisfy { image in
            guard pictureURL(image) != nil, let file = imageFile(book, image.file) else { return true }
            return FileManager.default.fileExists(atPath: file.path)
        }
    }
}

/// One download per picture, whoever asks for it; one that failed is left alone for a minute, so scrolling past it
/// doesn't ask its site again and again.
private actor NovelPictureDownloads {
    static let shared = NovelPictureDownloads()
    private static let limit = 20_000_000
    private var running: [URL: Task<Bool, Never>] = [:]
    private var failed: [URL: Date] = [:]

    func fetch(_ url: URL, headers: [String: String], to file: URL, http: HTTPClient) async {
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        if let last = failed[file], Date().timeIntervalSince(last) < 60 { return }
        if let task = running[file] { _ = await task.value; return }
        let task = Task { () -> Bool in
            guard let (data, _) = try? await http.get(url, headers: headers, limit: Self.limit), !data.isEmpty,
                  !PluginDownloads.isWebPage(data) else { return false }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            return (try? data.write(to: file, options: .atomic)) != nil
        }
        running[file] = task
        let saved = await task.value
        running[file] = nil
        failed[file] = saved ? nil : Date()
    }
}

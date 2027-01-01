import Foundation

// MARK: The year on this device
// What the viewer watched, played and read in a year, month by month, for the yearly recap (the website's /y/<id>). The
// histories themselves can't tell it: they keep the newest 200 titles or songs, one line each, without counts. The log
// stays on the device; nothing of it goes out until the viewer shares a recap. Nothing is written in Incognito, and
// removing something from a history removes it here.

/// One year's log: a line per show, film, song and book, with what was done in each month.
public struct YearLog: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case video, song, novel, comic }

    public struct Item: Codable, Equatable, Sendable {
        public var kind: Kind
        public var title: String
        /// A film's or show's year, a song's artists, a book's author.
        public var detail: String?
        public var artwork: URL?
        /// A film's or show's `TMDBMatchStore` key, to find the TMDB work it is.
        public var match: String?
        public var first: Date
        public var last: Date
        /// How much in each month (1-12): new episodes, plays, or new chapters.
        public var months: [Int: Int] = [:]
        /// The episodes or chapters already counted, so going back to one doesn't count it again. Empty for a song.
        public var parts: Set<String> = []
        public var count: Int { months.values.reduce(0, +) }
        /// A show's episodes: the parts with a number. A film's only video has a name (HD, 正片) and none.
        public var episodes: Int { parts.count { Int($0) != nil } }
    }

    public let year: Int
    /// By `key`: one title from two sources is one line.
    public private(set) var items: [String: Item] = [:]
    public init(year: Int) { self.year = year }

    /// `parts` done at `date`; those counted before don't count again. A song has none: every call is a play.
    public mutating func add(_ kind: Kind, key: String, title: String, detail: String? = nil, artwork: URL? = nil,
                             match: String? = nil, parts: some Sequence<String>, at date: Date, calendar: Calendar = .current) {
        guard calendar.component(.year, from: date) == year else { return }
        var item = items[key] ?? Item(kind: kind, title: title, first: date, last: date)
        let new = Set(parts).subtracting(item.parts)
        let added = kind == .song ? 1 : new.count
        if added > 0 { item.months[calendar.component(.month, from: date), default: 0] += added }
        item.parts.formUnion(new)
        item.first = min(item.first, date)
        if date >= item.last { item.title = title; item.last = date }
        item.detail = detail ?? item.detail
        item.artwork = artwork ?? item.artwork
        item.match = match ?? item.match
        items[key] = item
    }

    public mutating func remove(_ keys: Set<String>) { items = items.filter { !keys.contains($0.key) } }
    public mutating func removeAll(_ kind: Kind) { items = items.filter { $0.value.kind != kind } }

    // MARK: For the recap

    /// Several years as one, for a recap that isn't of a year. Its months are of no use.
    public static func merged(_ logs: [YearLog]) -> YearLog {
        let logs = logs.sorted { $0.year < $1.year }
        guard var all = logs.last else { return YearLog(year: 0) }
        for log in logs.dropLast() {
            all.items.merge(log.items) { newer, older in
                var item = newer
                item.first = min(older.first, newer.first)
                item.months.merge(older.months, uniquingKeysWith: +)
                item.parts.formUnion(older.parts)
                item.detail = newer.detail ?? older.detail
                item.artwork = newer.artwork ?? older.artwork
                item.match = newer.match ?? older.match
                return item
            }
        }
        return all
    }

    public struct Summary: Equatable, Sendable {
        public var videos: [Item], songs: [Item], novels: [Item], comics: [Item]
        /// Films and shows watched in each month, January first.
        public var months: [Int]
        public var episodes: Int
        public var plays: Int
        public var chapters: Int
        /// The first and the latest film or show of the year.
        public var first: Item?
        public var last: Item?
    }

    /// The year in numbers: each list with the most of it first, then the latest.
    public var summary: Summary {
        func list(_ kind: Kind) -> [Item] {
            items.values.filter { $0.kind == kind }.sorted { ($0.count, $0.last, $0.title) > ($1.count, $1.last, $1.title) }
        }
        let videos = list(.video), songs = list(.song), novels = list(.novel), comics = list(.comic)
        return Summary(videos: videos, songs: songs, novels: novels, comics: comics,
                       months: (1...12).map { month in videos.count { $0.months[month] != nil } },
                       episodes: videos.reduce(0) { $0 + $1.episodes }, plays: songs.reduce(0) { $0 + $1.count },
                       chapters: (novels + comics).reduce(0) { $0 + $1.count },
                       first: videos.min { $0.first < $1.first }, last: videos.max { $0.last < $1.last })
    }
}

/// The logs on disk, one file a year. The app writes to it from the player, the music player and the readers; at launch
/// `seed` fills in what the histories know from before the log existed, or from the viewer's other devices.
@MainActor public final class YearLogStore {
    public static let shared = YearLogStore(folder: YearLogStore.directory)
    static var directory: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Years", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/Years", directoryHint: .isDirectory)
        #endif
    }
    /// How much of an episode or film counts as watching it.
    static let watchedShare = 0.5
    /// Changes gather this long before they are written.
    static let saveAfter: Duration = .seconds(20)

    /// Whether the open profile's year is kept: only the main profile's, as with audiences.
    public var records: () -> Bool = { true }
    private let folder: URL
    private let calendar: Calendar
    private var logs: [Int: YearLog] = [:]
    private var changed: Set<Int> = []
    private var saving: Task<Void, Never>?
    /// Files are written one after the other, off the main thread.
    private var writing: Task<Void, Never>?

    public init(folder: URL, calendar: Calendar = .current) { self.folder = folder; self.calendar = calendar }

    public func log(_ year: Int) -> YearLog {
        if let log = logs[year] { return log }
        let log = DamagedFile.list(YearLog.self, from: file(year)) ?? YearLog(year: year)
        logs[year] = log
        return log
    }
    private func file(_ year: Int) -> URL { folder.appending(path: "\(year).json") }

    private func change(_ year: Int, _ edit: (inout YearLog) -> Void) {
        let before = log(year)
        // Taken out while it changes, so the edit doesn't copy it.
        var next = before
        edit(&next)
        guard next != before else { return }
        logs[year] = next
        changed.insert(year)
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: Self.saveAfter)
            self?.save()
        }
    }

    /// Writes what changed; also as the app goes to the background.
    public func save() {
        saving?.cancel(); saving = nil
        guard !changed.isEmpty else { return }
        let files = changed.compactMap { year -> (URL, YearLog)? in
            guard let log = logs[year] else { return nil }
            let target = file(year)
            // A damaged year was set aside; don't overwrite the original file with an empty log.
            if log.items.isEmpty, DamagedFile.exists(beside: target) { return nil }
            return (target, log)
        }
        changed = []
        let folder = folder, before = writing
        writing = Task.detached(priority: .utility) {
            await before?.value
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (file, log) in files { if let data = try? JSONEncoder().encode(log) { try? data.write(to: file, options: .atomic) } }
        }
    }
    /// Until everything saved so far is on disk.
    func written() async { await writing?.value }

    // MARK: Writing

    static func key(_ context: PlaybackHistoryContext) -> String { "v:" + TitleMatch.normalize(context.displayVideoName) }

    /// An episode as the log counts it: its number, else its name.
    static func part(_ episode: String) -> String { CatalogDanmakuMatcher.episodeNumber(episode).map(String.init) ?? episode }

    /// A film or episode, from the player's history: once half of it has played.
    public func watched(_ entry: PlaybackHistoryEntry) { watched(entry, parts: []) }

    private func watched(_ entry: PlaybackHistoryEntry, parts earlier: [String]) {
        guard records() else { return }
        var parts = earlier
        if entry.progress >= Self.watchedShare { parts.append(Self.part(entry.context.episodeName)) }
        let context = entry.context, key = Self.key(context), year = calendar.component(.year, from: entry.updatedAt)
        // The player saves its place every few seconds: only a new episode, or another day, is news.
        if parts.isEmpty { return }
        if let item = log(year).items[key], item.parts.isSuperset(of: parts), calendar.isDate(item.last, inSameDayAs: entry.updatedAt) { return }
        change(year) {
            $0.add(.video, key: key, title: context.displayVideoName, detail: context.year, artwork: ReadingCommunity.shareable(context.poster),
                   match: TMDBMatchStore.key(source: context.sourceKey, video: context.videoID), parts: parts, at: entry.updatedAt, calendar: calendar)
        }
    }

    /// A song played, once per play. Never an audiobook's chapter or a podcast.
    public func played(_ track: MusicTrack, at date: Date = Date()) {
        guard records(), track.source == nil else { return }
        change(calendar.component(.year, from: date)) { self.add(track, at: date, to: &$0) }
    }

    private func add(_ track: MusicTrack, at date: Date, to log: inout YearLog) {
        // The artwork of the listener's own server can carry their sign-in.
        log.add(.song, key: MusicCommunity.songKey(track), title: track.title, detail: track.artists.joined(separator: " / "),
                artwork: MusicCommunity.counts(track) ? ReadingCommunity.shareable(track.artwork) : nil, parts: [], at: date, calendar: calendar)
    }

    /// A chapter opened in a novel or comic; `part` names it within the book.
    public func read(_ book: ReadingCommunity.Book, part: String, at date: Date = Date()) { read(book, parts: [part], at: date) }

    private func read(_ book: ReadingCommunity.Book, parts: [String], at date: Date) {
        guard records() else { return }
        let year = calendar.component(.year, from: date)
        if let item = log(year).items[book.key], item.parts.isSuperset(of: parts), calendar.isDate(item.last, inSameDayAs: date) { return }
        change(year) {
            $0.add(book.isNovel ? .novel : .comic, key: book.key, title: book.title, detail: book.author, artwork: book.cover,
                   parts: parts, at: date, calendar: calendar)
        }
    }

    // MARK: Removing

    public func forgetVideos(_ contexts: [PlaybackHistoryContext]) { forget(Set(contexts.map(Self.key))) }
    public func forget(_ book: ReadingCommunity.Book) { forget([book.key]) }
    public func forget(_ track: MusicTrack) { forget([MusicCommunity.songKey(track)]) }
    private func forget(_ keys: Set<String>) {
        guard records(), !keys.isEmpty else { return }
        for year in years { change(year) { $0.remove(keys) } }
    }
    /// The whole of a history was cleared.
    public func forgetAll(_ kind: YearLog.Kind) {
        guard records() else { return }
        for year in years { change(year) { $0.removeAll(kind) } }
    }
    /// Every year with a log.
    public var years: [Int] {
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(saved.compactMap { Int($0.replacingOccurrences(of: ".json", with: "")) } + logs.keys).sorted()
    }

    // MARK: From the histories

    /// What the histories know: titles from before the log, and those the viewer's other devices synced. Each title has
    /// one date there, its latest, so everything it adds counts in that month. Safe to run again: nothing counts twice.
    public func seed(history: [PlaybackHistoryEntry], songs: [MusicHistoryEntry], novels: [NovelLibrary.ShelfBook],
                     comics: [MangaLibrary.Progress], readChapters: MangaLibrary.ReadChapters) {
        guard records() else { return }
        for entry in history {
            var parts = (entry.watchedEpisodes ?? []).map { Self.part($0.components(separatedBy: "\u{1F}").last ?? $0) }
            // A title stopped before half of its current episode, with no episode played to its end kept, added
            // nothing at all: the history knows it was watched, but the recap never showed it (#11646). Its
            // current episode stands for it, as a comic's current chapter does below; `add` counts it once.
            if parts.isEmpty, entry.progress < Self.watchedShare { parts = [Self.part(entry.context.episodeName)] }
            watched(entry, parts: parts)
        }
        for entry in songs {
            guard let track = entry.track, track.source == nil else { continue }
            let year = calendar.component(.year, from: entry.playedAt)
            if log(year).items[MusicCommunity.songKey(track)] == nil { change(year) { add(track, at: entry.playedAt, to: &$0) } }
        }
        for entry in novels where entry.started {
            let book = ReadingCommunity.Book(entry.book), year = calendar.component(.year, from: entry.updated)
            // A book begun this year was read up to its place. Once the log knows it, only the chapter it is at counts:
            // the reader may have skipped there.
            let known = log(year).items[book.key] != nil || calendar.component(.year, from: entry.added) != year
            read(book, parts: (known ? entry.chapterIndex...entry.chapterIndex : 0...max(0, entry.chapterIndex)).map(String.init), at: entry.updated)
        }
        for entry in comics {
            read(ReadingCommunity.Book(entry.comic), parts: Array(readChapters.read[entry.id] ?? []) + [entry.chapterID ?? ""], at: entry.updated)
        }
    }
}

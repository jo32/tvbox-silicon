import CryptoKit
import Foundation
import Network
import Observation

/// A comic's chapter kept for reading without a connection (#3700): its page addresses as the source listed them and
/// each page's bytes as the reader would have received them, fetched through `MangaImages` (the source's onImageLoad
/// request, response and unscrambling hooks).
public struct ComicDownload: Codable, Identifiable, Hashable, Sendable {
    /// The comic's `MangaComic.identity`.
    public let comic: String
    /// The chapter's ID; empty for a one-shot comic.
    public let chapter: String
    public internal(set) var title: String
    /// Where the chapter is in the comic's chapter list.
    public internal(set) var index: Int
    public let created: Date
    public internal(set) var status: DownloadItem.Status = .queued
    public internal(set) var failure: String?
    /// The page addresses; empty until the source was asked.
    public internal(set) var pages: [String] = []
    /// Pages on disk.
    public internal(set) var saved = 0
    /// Bytes on disk once finished.
    public internal(set) var size: Int64 = 0
    public internal(set) var finished: Date?

    public init(comic: String, chapter: String, title: String, index: Int, created: Date = Date()) {
        self.comic = comic; self.chapter = chapter; self.title = title; self.index = index; self.created = created
    }

    public var id: String { Self.id(comic: comic, chapter: chapter) }
    public static func id(comic: String, chapter: String?) -> String { comic + "\n" + (chapter ?? "") }
    /// The chapter as the source names it: nil for a one-shot comic.
    public var chapterID: String? { chapter.isEmpty ? nil : chapter }
    /// 0...1 by pages; 0 until the pages are listed.
    public var fraction: Double {
        if status == .completed { return 1 }
        guard !pages.isEmpty else { return 0 }
        return min(1, Double(saved) / Double(pages.count))
    }
    public var isActive: Bool { status == .downloading || status == .finishing }
    /// Not finished: running, waiting, paused or failed.
    public var isPending: Bool { status != .completed }
}

/// A comic with cached chapters: what its page and the reader need offline, its whole chapter list included so the
/// reader goes on to the next chapter as usual.
public struct ComicDownloadedComic: Codable, Identifiable, Hashable, Sendable {
    public internal(set) var comic: MangaComic
    public internal(set) var chapters: [MangaChapter]
    public internal(set) var added: Date
    public var id: String { comic.identity }
}

extension MangaComic {
    /// `identity` for a comic known by its source and ID.
    public static func identity(source: String, id: String) -> String { source + "@" + id }
}

extension MangaDetails {
    /// A comic's page from what was cached with its chapters, for when its source can't be reached.
    public static func offline(_ comic: MangaComic, chapters: [MangaChapter]) -> MangaDetails { MangaDetails(files: comic, chapters: chapters) }
}

/// Where cached comics are: under the downloads' folder, so the system neither purges them as it does Caches nor
/// backs them up, and the storage summary counts them as downloads.
///
///     Comics/Index.sqlite (the lists, `DownloadIndex`; chapters.json and comics.json before)
///     Comics/<comic>/cover
///     Comics/<comic>/c-<chapter>/0001, 0002, ...
///
/// Folder names are digests: comic and chapter IDs are a source's own strings (URLs, JSON).
public enum ComicDownloadPaths {
    public static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
    public static func comicFolder(_ root: URL, comic: String) -> URL { root.appending(path: digest(comic), directoryHint: .isDirectory) }
    public static func chapterFolder(_ root: URL, comic: String, chapter: String) -> URL {
        comicFolder(root, comic: comic).appending(path: "c-" + digest(chapter), directoryHint: .isDirectory)
    }
    /// The page at `index` (from 0), numbered from 1. No extension: the bytes say what kind of picture they are.
    public static func page(_ folder: URL, _ index: Int) -> URL { folder.appending(path: String(format: "%04d", index + 1)) }
    public static func cover(_ root: URL, comic: String) -> URL { comicFolder(root, comic: comic).appending(path: "cover") }
    static func chapters(_ root: URL) -> URL { root.appending(path: "chapters.json") }
    static func comics(_ root: URL) -> URL { root.appending(path: "comics.json") }

    static func chapterRows() -> DownloadIndex.List<ComicDownload> { .init("chapters", id: \.id) }
    static func comicRows() -> DownloadIndex.List<ComicDownloadedComic> { .init("comics", id: \.id) }

    /// What is cached, as saved: both lists' rows, read together (copied from the JSON files the first time), else
    /// those files. `database` is nil without the index file.
    static func stored(_ root: URL, chapters: DownloadIndex.List<ComicDownload>, comics: DownloadIndex.List<ComicDownloadedComic>)
        -> (database: Database?, chapters: [ComicDownload], comics: [ComicDownloadedComic], chaptersDamaged: Bool, comicsDamaged: Bool) {
        if let database = DownloadIndex.open(root: root), let rows = try? database.write({ db in
            (try chapters.load(db, importing: Self.chapters(root)), try comics.load(db, importing: Self.comics(root)))
        }) {
            return (database, rows.0, rows.1, false, false)
        }
        // A list that can't be decoded is set aside (`DamagedFile`) and reported damaged, so an empty list is
        // not written back over where it lived; a missing file with a set-aside copy beside it counts too.
        func read<Item: Decodable>(_ file: URL, as type: [Item].Type) -> ([Item], Bool) {
            guard let data = try? Data(contentsOf: file) else { return ([], DamagedFile.exists(beside: file)) }
            guard let decoded = try? JSONDecoder().decode(type, from: data) else {
                DamagedFile.setAside(file)
                Diagnostics.shared.record(.warning, "download", "\(file.lastPathComponent) can't be decoded; set aside")
                return ([], true)
            }
            return (decoded, false)
        }
        let items = read(Self.chapters(root), as: [ComicDownload].self)
        let list = read(Self.comics(root), as: [ComicDownloadedComic].self)
        return (nil, items.0, list.0, items.1, list.1)
    }
}

/// What is cached, for the reader's lookups from any thread: `MangaImages` reads a cached page from disk before
/// asking the source, `MangaRuntime` lists a cached chapter's pages and a cached comic's chapters from here. Read from
/// disk on first use, so a cached chapter opens offline before the library has been opened.
public final class ComicDownloadIndex: @unchecked Sendable {
    public static let shared = ComicDownloadIndex(root: ComicDownloadLibrary.defaultRoot)

    public let root: URL
    private let lock = NSLock()
    private var loaded = false
    private var chapters: [String: (pages: [String], complete: Bool)] = [:]
    private var comics: [String: ComicDownloadedComic] = [:]
    /// Covers by source and address, to the comic whose folder holds them.
    private var covers: [String: String] = [:]

    public init(root: URL) { self.root = root }

    func update(_ items: [ComicDownload], _ comics: [ComicDownloadedComic]) {
        lock.withLock {
            loaded = true
            fill(items, comics)
        }
    }

    private func fill(_ items: [ComicDownload], _ list: [ComicDownloadedComic]) {
        chapters = [:]
        // A chapter being updated (#11629) is queued or failed while every page it was cached
        // with is still on disk: it still reads offline until the new list replaces the old.
        for item in items where !item.pages.isEmpty {
            chapters[item.id] = (item.pages, item.status == .completed || item.saved >= item.pages.count)
        }
        comics = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        covers = [:]
        for entry in list where !entry.comic.cover.isEmpty { covers[entry.comic.sourceKey + "\n" + entry.comic.cover] = entry.id }
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        // Nothing cached yet: no folder, and none made for a lookup.
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let stored = ComicDownloadPaths.stored(root, chapters: ComicDownloadPaths.chapterRows(), comics: ComicDownloadPaths.comicRows())
        fill(stored.chapters, stored.comics)
    }

    /// A finished chapter's pages.
    public func pages(comic: String, chapter: String?) -> [String]? {
        lock.withLock {
            ensureLoaded()
            guard let entry = chapters[ComicDownload.id(comic: comic, chapter: chapter)], entry.complete else { return nil }
            return entry.pages
        }
    }

    /// The file of a page saved so far, finished chapter or not.
    public func file(comic: String, chapter: String?, url: String) -> URL? {
        let index: Int? = lock.withLock {
            ensureLoaded()
            return chapters[ComicDownload.id(comic: comic, chapter: chapter)]?.pages.firstIndex(of: url)
        }
        guard let index else { return nil }
        let file = ComicDownloadPaths.page(ComicDownloadPaths.chapterFolder(root, comic: comic, chapter: chapter ?? ""), index)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// A cached comic's cover.
    public func cover(source: String, url: String) -> URL? {
        guard !url.isEmpty, let comic = lock.withLock({ () -> String? in ensureLoaded(); return covers[source + "\n" + url] }) else { return nil }
        let file = ComicDownloadPaths.cover(root, comic: comic)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// A cached comic's page: what was kept of it and its chapter list.
    public func details(comic: String) -> MangaDetails? {
        guard let entry = lock.withLock({ () -> ComicDownloadedComic? in ensureLoaded(); return comics[comic] }) else { return nil }
        return .offline(entry.comic, chapters: entry.chapters)
    }
}

/// How cached chapters are fetched: the app's source runtime, or a test's stand-in.
public struct ComicDownloadFetcher: Sendable {
    /// A chapter's page addresses; `fresh` asks the source again instead of taking the runtime's kept
    /// page list, whose addresses may be the expired ones a relist exists to replace.
    public var pages: @Sendable (MangaComic, String?, Bool) async throws -> [String]
    public var page: @Sendable (MangaComic, String?, String) async throws -> Data
    public var cover: @Sendable (MangaComic) async -> Data?
    /// How long to wait before asking again after a failure (`ComicDownloadRetry.delay`), nil to give up.
    public var retry: @Sendable (Error, Int) -> Duration?

    public init(pages: @escaping @Sendable (MangaComic, String?, Bool) async throws -> [String],
                page: @escaping @Sendable (MangaComic, String?, String) async throws -> Data,
                cover: @escaping @Sendable (MangaComic) async -> Data? = { _ in nil },
                retry: @escaping @Sendable (Error, Int) -> Duration? = { ComicDownloadRetry.delay(after: $0, failures: $1) }) {
        self.pages = pages; self.page = page; self.cover = cover; self.retry = retry
    }

    /// As the reader asks: the source's page list, and each page through `MangaImages` with the source's own request
    /// and hooks. Pages skip the reading cache, which they would only fill twice.
    public static let live = ComicDownloadFetcher(
        pages: { comic, chapter, fresh in
            if fresh { await MangaRuntime.shared.forgetPages(comic.sourceKey, comic: comic.id, chapter: chapter) }
            return try await MangaRuntime.shared.pages(comic.sourceKey, comic: comic.id, chapter: chapter, fresh: fresh)
        },
        page: { comic, chapter, url in
            try await MangaImages.shared.data(source: comic.sourceKey, url: url, kind: .page, comic: comic.id, chapter: chapter, keeps: false)
        },
        cover: { comic in
            guard !comic.cover.isEmpty else { return nil }
            return try? await MangaImages.shared.data(source: comic.sourceKey, url: comic.cover, kind: .cover)
        })
}

/// When a page or page list that failed is asked for again.
public enum ComicDownloadRetry {
    /// Tries in all, the first included.
    public static let attempts = 4

    /// How long to wait after the `failures`-th failure (from 0), or nil to give up: a few seconds for a dropped
    /// connection or a server error, much longer for a site limiting requests (拷贝漫画's 210, 429), never for a
    /// cancellation, no connection at all, or a refusal.
    public static func delay(after error: Error, failures: Int) -> Duration? {
        if error is CancellationError || isOffline(error) || isRefusal(error) { return nil }
        if let error = error as? URLError, error.code == .cancelled { return nil }
        guard failures < attempts - 1 else { return nil }
        let step = min(failures, 2)
        return isRateLimit(error) ? .seconds([15, 30, 60][step]) : .seconds([2, 5, 12][step])
    }

    /// No connection at all: asking again soon won't help.
    public static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// The site refuses the request itself (sign-in, a quota as Komiic's 402, forbidden, gone): asking again won't help.
    public static func isRefusal(_ error: Error) -> Bool {
        if let problem = error as? MangaSiteProblem { return [.regionBlocked, .browserCheck, .signInNeeded, .notFound, .refused].contains(problem.kind) }
        if case .http(let status)? = error as? TVError { return (400..<500).contains(status) && ![408, 429].contains(status) }
        return false
    }

    /// Stops the whole chapter rather than only its page: no connection, or the site refusing access to its pages
    /// (401, 402, 403, 451), which the other pages would only meet too. A missing page (404) lets the rest come.
    public static func stopsChapter(_ error: Error) -> Bool {
        if isOffline(error) { return true }
        if let problem = error as? MangaSiteProblem { return [.regionBlocked, .browserCheck, .signInNeeded].contains(problem.kind) }
        if case .http(let status)? = error as? TVError { return [401, 402, 403, 451].contains(status) }
        return false
    }

    public static func isRateLimit(_ error: Error) -> Bool {
        if let problem = error as? MangaSiteProblem { return problem.kind == .rateLimited }
        if case .http(let status)? = error as? TVError { return status == 210 || status == 429 || status == 503 }
        return false
    }

    /// Runs `operation` until it succeeds or `delay` gives up.
    static func run<T: Sendable>(_ delay: @Sendable (Error, Int) -> Duration?, _ operation: @Sendable () async throws -> T) async throws -> T {
        var failures = 0
        while true {
            try Task.checkCancellation()
            do { return try await operation() } catch {
                guard let wait = delay(error, failures) else { throw error }
                failures += 1
                try await Task.sleep(for: wait)
            }
        }
    }
}

/// Cached comic chapters and the queue that fetches them (#3700): two chapters at a time, four pages of each, page
/// lists one at a time per source (sites count those requests), failed pages tried again after a wait. Pages are
/// written as they arrive, so a chapter stopped by Pause, the app closing or a failure goes on from its next missing
/// page; chapters that were on their way when the app quit start again on the next launch.
@MainActor @Observable public final class ComicDownloadLibrary {
    public static let shared = ComicDownloadLibrary()
    public static let chaptersAtOnce = 2, pagesAtOnce = 4

    public nonisolated static var defaultRoot: URL { DownloadLibrary.defaultRoot.appending(path: "Comics", directoryHint: .isDirectory) }

    public private(set) var items: [ComicDownload] = [] {
        didSet { positions = Dictionary(items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    /// Comics with cached chapters, most recently added first.
    public private(set) var comics: [ComicDownloadedComic] = []
    /// Chapters are waiting because Cache on Wi-Fi Only is on and this device is off Wi-Fi; they go on by
    /// themselves when Wi-Fi is back, as episode downloads do.
    public private(set) var waitingForWifi = false
    public let root: URL
    /// Called each time a chapter starts. The iOS app uses it to keep downloads going in the background.
    @ObservationIgnored public var onStart: (@MainActor () -> Void)?
    /// Words a failure for its chapter's row; the app's says what a comic site's refusal means.
    @ObservationIgnored public var describe: @MainActor (Error) -> String = { $0.localizedDescription }

    @ObservationIgnored let index: ComicDownloadIndex
    @ObservationIgnored private let fetcher: ComicDownloadFetcher
    /// Where the Cache on Wi-Fi Only switch is read from: the same key episode downloads keep it under.
    @ObservationIgnored private let defaults: UserDefaults
    /// A test's stand-in for the network monitor: whether the network is one Wi-Fi Only waits out.
    @ObservationIgnored private let offWifiStandIn: (@Sendable () -> Bool)?
    /// The monitor's last word; unknown counts as off Wi-Fi, so nothing starts on mobile data in the moment
    /// before its first update when Wi-Fi Only is on.
    @ObservationIgnored private var offWifiNow = true
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var defaultsObserver: (any NSObjectProtocol)?
    /// The Wi-Fi Only switch as last seen, so only a change to it reschedules the queue.
    @ObservationIgnored private var wifiOnlySeen = false
    @ObservationIgnored private var positions: [String: Int] = [:]
    @ObservationIgnored private var running: [String: (run: UUID, task: Task<Void, Never>)] = [:]
    /// Pages saved by running chapters, shown once a second rather than on every page.
    @ObservationIgnored private var counts: [String: Int] = [:]
    /// The last page list asked of each source: the next one waits for it.
    @ObservationIgnored private var listing: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var savedAt = Date.distantPast
    /// The chapters' and comics' rows (`DownloadIndex`), saved in one transaction; nil keeps them in their JSON files.
    @ObservationIgnored private var indexFile: Database?
    /// A JSON list that couldn't be decoded at load and was set aside (`DamagedFile`): an empty list is not
    /// written back over where it lived until the library holds something again.
    @ObservationIgnored private var chaptersWereDamaged = false
    @ObservationIgnored private var comicsWereDamaged = false
    @ObservationIgnored private let chapterRows = ComicDownloadPaths.chapterRows()
    @ObservationIgnored private let comicRows = ComicDownloadPaths.comicRows()

    public init(root: URL = ComicDownloadLibrary.defaultRoot, fetcher: ComicDownloadFetcher = .live, index: ComicDownloadIndex? = nil, starts: Bool = true,
                defaults: UserDefaults = .standard, offWifi: (@Sendable () -> Bool)? = nil) {
        self.root = root
        self.fetcher = fetcher
        self.defaults = defaults
        self.offWifiStandIn = offWifi
        self.index = index ?? (root == Self.defaultRoot ? .shared : ComicDownloadIndex(root: root))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var folder = root; try? folder.setResourceValues(values)
        #endif
        load()
        if offWifiStandIn == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                // The networks episode downloads' Wi-Fi Only session refuses: cellular, and a personal
                // hotspot (an "expensive" network); no connection at all waits too, as its
                // waitsForConnectivity does.
                let offWifi = path.status != .satisfied || path.isExpensive || path.usesInterfaceType(.cellular)
                Task { @MainActor in self?.pathChanged(offWifi: offWifi) }
            }
            monitor.start(queue: DispatchQueue(label: "ComicDownloadLibrary", qos: .utility))
            self.monitor = monitor
        }
        // The switch lives in Settings and is written through `DownloadLibrary`; hearing the defaults
        // change is what stops chapters already running when it is turned on off Wi-Fi, and starts the
        // waiting ones when it is turned off.
        // Every write to these defaults posts this (reading positions, other settings), so only a change to
        // the switch itself reschedules.
        wifiOnlySeen = defaults.bool(forKey: "downloadsWifiOnly")
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.wifiOnlyMaybeChanged() }
        }
        if starts { Task { @MainActor in self.schedule() } }
    }

    // MARK: Reading the state

    public func item(id: String) -> ComicDownload? { positions[id].map { items[$0] } }
    public func item(_ comic: MangaComic, chapter: String?) -> ComicDownload? { item(id: ComicDownload.id(comic: comic.identity, chapter: chapter)) }
    public func comic(id: String) -> ComicDownloadedComic? { comics.first { $0.id == id } }
    /// A comic's cached chapters and those on their way, in reading order.
    public func chapters(of comic: String) -> [ComicDownload] { items.filter { $0.comic == comic }.sorted { $0.index < $1.index } }
    public var completed: [ComicDownload] { items.filter { $0.status == .completed } }
    public var pending: [ComicDownload] { items.filter(\.isPending) }
    /// Bytes the finished chapters take.
    public var size: Int64 { completed.reduce(0) { $0 + $1.size } }
    public func size(of comic: String) -> Int64 { items.reduce(0) { $1.comic == comic && $1.status == .completed ? $0 + $1.size : $0 } }
    /// Chapters on their way that are paused, and none running or waiting: Resume All rather than Pause All.
    public var isPaused: Bool {
        pending.contains { $0.status == .paused } && !pending.contains { $0.status == .queued || $0.isActive }
    }
    /// For the downloads' background task: something is running or waiting to.
    public var hasWork: Bool { items.contains { $0.status == .queued || $0.isActive } }

    // MARK: Queue

    /// Chapters queued by the reader itself. They don't start the system's progress for downloads a person started, which
    /// came up at the top of the screen, with a sound at times, on every new chapter (#10683).
    @ObservationIgnored public private(set) var automatic: Set<String> = []

    /// Chapters queued again by Update Cache (#11629): their page list is asked afresh when the
    /// run starts, instead of fetching only the pages missing from the list they were cached
    /// with, so pictures added since are cached too. Kept in memory only: a chapter still
    /// waiting when the app quits goes on as an ordinary queued chapter, and Update Cache can
    /// be asked again.
    @ObservationIgnored private var relisting: Set<String> = []

    /// Queues `chapters` of `comic` that aren't cached or on their way, in reading order; failed and paused ones go on.
    /// `all` is the comic's whole chapter list, kept for reading offline. No chapters, and none in `all`: a one-shot
    /// comic, cached whole.
    /// `automatic`: nobody asked for these just now (Pre-cache Next Chapter); see `automatic`.
    public func download(_ chapters: [MangaChapter], of comic: MangaComic, in all: [MangaChapter], automatic: Bool = false) {
        let identity = comic.identity
        if let at = comics.firstIndex(where: { $0.id == identity }) {
            comics[at].comic = comic
            if !all.isEmpty { comics[at].chapters = all }
        } else {
            comics.insert(ComicDownloadedComic(comic: comic, chapters: all, added: Date()), at: 0)
        }
        // The chapter list may have moved since a chapter was cached (a chapter inserted before
        // it, a rename): keep every cached chapter's place and title current, or the cached list
        // sorts by a stale index and ties with the chapter that took its place.
        for (index, chapter) in all.enumerated() {
            let id = ComicDownload.id(comic: identity, chapter: chapter.id)
            guard let at = positions[id], items[at].index != index || items[at].title != chapter.title else { continue }
            update(id) { $0.index = index; $0.title = chapter.title }
        }
        let wanted: [(id: String, title: String, index: Int)] = all.isEmpty
            ? [("", comic.title, 0)]
            : chapters.map { chapter in (chapter.id, chapter.title, all.firstIndex(of: chapter) ?? all.firstIndex { $0.id == chapter.id } ?? 0) }
                .sorted { $0.index < $1.index }
        for chapter in wanted {
            let id = ComicDownload.id(comic: identity, chapter: chapter.id)
            if automatic { self.automatic.insert(id) } else { self.automatic.remove(id) }
            if let existing = item(id: id) {
                if existing.status == .failed || existing.status == .paused { update(id) { $0.status = .queued; $0.failure = nil } }
                continue
            }
            items.append(ComicDownload(comic: identity, chapter: chapter.id, title: chapter.title, index: chapter.index))
        }
        save(); schedule()
    }

    /// Queues a cached chapter again to pick up what its source (or drive folder) has gained
    /// since it was cached (#11629): the page list is asked afresh, pages the new list moved or
    /// dropped are invalidated as a relist after a failure invalidates them, and the rest are
    /// fetched. Only a finished chapter: one on its way already lists or fetches as it goes.
    public func updateCache(_ id: String) {
        guard let item = item(id: id), item.status == .completed else { return }
        relisting.insert(id)
        automatic.remove(id)
        update(id) { $0.status = .queued; $0.failure = nil }
        save(); schedule()
    }

    /// Puts a failed or paused chapter back in the queue; it goes on from its next missing page.
    public func retry(_ id: String) {
        guard let item = item(id: id), item.status == .failed || item.status == .paused else { return }
        update(id) { $0.status = .queued; $0.failure = nil }
        save(); schedule()
    }

    /// Stops a chapter and keeps it paused, also after a relaunch, until `retry`.
    public func pause(_ id: String) {
        guard let item = item(id: id), item.status == .queued || item.isActive else { return }
        stop(id)
        update(id) { $0.status = .paused }
        save(); schedule()
    }

    public func pauseAll() {
        for item in items where item.status == .queued || item.isActive {
            stop(item.id)
            update(item.id) { $0.status = .paused }
        }
        save(); schedule()
    }

    public func resumeAll() {
        for item in items where item.status == .paused { update(item.id) { $0.status = .queued } }
        save(); schedule()
    }

    public func retryFailed() {
        for item in items where item.status == .failed { update(item.id) { $0.status = .queued; $0.failure = nil } }
        save(); schedule()
    }

    /// Stops running chapters without failing them, for when the app goes to the background: they go on on `wake()`.
    public func suspend() {
        for id in Array(running.keys) { stop(id); update(id) { $0.status = .queued } }
        ticker?.cancel(); ticker = nil
        save()
    }
    public func wake() { schedule() }

    /// Stops and deletes chapters, cached or not; a comic left with none goes too.
    public func remove(_ ids: [String]) {
        relisting.subtract(ids)
        let removing = Set(ids)
        for id in ids {
            stop(id)
            guard let item = item(id: id) else { continue }
            try? FileManager.default.removeItem(at: ComicDownloadPaths.chapterFolder(root, comic: item.comic, chapter: item.chapter))
        }
        items.removeAll { removing.contains($0.id) }
        let kept = Set(items.map(\.comic))
        for entry in comics where !kept.contains(entry.id) {
            try? FileManager.default.removeItem(at: ComicDownloadPaths.comicFolder(root, comic: entry.id))
        }
        comics.removeAll { !kept.contains($0.id) }
        save(); schedule()
    }

    /// Deletes a comic's cached chapters and those on their way.
    public func remove(comic: String) { remove(items.filter { $0.comic == comic }.map(\.id)) }

    /// Deletes every cached comic (Settings › Local Cache).
    public func removeAll() {
        for id in Array(running.keys) { stop(id) }
        relisting = []
        items = []; comics = []
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        save(); schedule()
    }

    /// Forgets finished chapters whose folder is gone (deleted in Finder): they read from the network again.
    public func forgetMissing() {
        let missing = items.filter { item in
            item.status == .completed && !FileManager.default.fileExists(atPath: ComicDownloadPaths.chapterFolder(root, comic: item.comic, chapter: item.chapter).path)
        }
        if !missing.isEmpty { remove(missing.map(\.id)) }
    }

    // MARK: Running

    /// Whether Cache on Wi-Fi Only holds the queue right now.
    private var heldForWifi: Bool { defaults.bool(forKey: "downloadsWifiOnly") && (offWifiStandIn?() ?? offWifiNow) }

    private func wifiOnlyMaybeChanged() {
        let now = defaults.bool(forKey: "downloadsWifiOnly")
        guard now != wifiOnlySeen else { return }
        wifiOnlySeen = now
        schedule()
    }

    private func pathChanged(offWifi: Bool) {
        guard offWifi != offWifiNow else { return }
        offWifiNow = offWifi
        schedule()
    }

    private func schedule() {
        if heldForWifi {
            // Pages come through the reader's own requests (`MangaImages`), whose session is shared, so
            // unlike episode downloads there is no session rule to switch: the queue itself waits.
            // Chapters already running go back to waiting and go on from their next missing page.
            if !running.isEmpty {
                for id in Array(running.keys) { stop(id); update(id) { $0.status = .queued } }
                save()
            }
            let waiting = items.contains { $0.status == .queued }
            if waitingForWifi != waiting { waitingForWifi = waiting }
            ticker?.cancel(); ticker = nil
            return
        }
        if waitingForWifi { waitingForWifi = false }
        for item in items where item.status == .queued {
            guard running.count < Self.chaptersAtOnce else { break }
            start(item.id)
        }
        if running.isEmpty { ticker?.cancel(); ticker = nil }
        else if ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.tick()
                }
            }
        }
    }

    private func start(_ id: String) {
        guard let item = item(id: id) else { return }
        guard let comic = comic(id: item.comic)?.comic else {
            update(id) { $0.status = .failed; $0.failure = L10n.text("The comic source returned nothing.") }
            return
        }
        let run = UUID()
        update(id) { $0.status = .downloading; $0.failure = nil }
        // Below the reader's pages, which share `MangaImages`' slots: a page on screen goes first.
        let task = Task(priority: .utility) { [weak self] in
            do {
                try await self?.transfer(id, run: run, comic: comic, chapter: item.chapterID)
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                guard let self else { return }
                Diagnostics.shared.failure("comics", "cache failed", error)
                let message = describe(error)
                finish(id, run: run) { $0.status = .failed; $0.failure = message }
            }
        }
        running[id] = (run, task)
        onStart?()
    }

    private func isCurrent(_ id: String, _ run: UUID) -> Bool { running[id]?.run == run }

    private func transfer(_ id: String, run: UUID, comic: MangaComic, chapter: String?) async throws {
        let folder = ComicDownloadPaths.chapterFolder(root, comic: comic.identity, chapter: chapter ?? "")
        var pages = item(id: id)?.pages ?? []
        let listed = pages.isEmpty
        if relisting.contains(id), !listed {
            // Update Cache: ask for the page list again before fetching, or pictures added
            // since the chapter was cached could never be cached (#11629). The invalidation is
            // the relist-after-failure one below: files the new list no longer names at their
            // index go before the new list is saved, so the saved list never points at another
            // page's bytes. A list that can't be asked fails the chapter with its old list and
            // files still in place, and Retry tries the whole update again.
            let again = try await list(id, run: run, comic: comic, chapter: chapter, fresh: true)
            guard isCurrent(id, run) else { throw CancellationError() }
            // An empty answer is a source having a bad moment, not a chapter without pages: what is cached stays.
            if again != pages, !again.isEmpty {
                // Pages the new list still has in their place stay: one picture more doesn't fetch the rest again.
                for index in pages.indices where index >= again.count || again[index] != pages[index] {
                    let file = ComicDownloadPaths.page(folder, index)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                }
                pages = again
                let kept = pages.indices.filter { FileManager.default.fileExists(atPath: ComicDownloadPaths.page(folder, $0).path) }.count
                update(id) { $0.pages = again; $0.saved = kept }
                save()
            }
            relisting.remove(id)
        }
        if listed {
            pages = try await list(id, run: run, comic: comic, chapter: chapter, fresh: false)
            guard isCurrent(id, run) else { throw CancellationError() }
            let listedPages = pages
            update(id) { $0.pages = listedPages; $0.saved = 0 }
            save()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try await fetch(id, run: run, comic: comic, chapter: chapter, pages: pages, into: folder)
        } catch where !listed && !(error is CancellationError) {
            guard isCurrent(id, run) else { throw CancellationError() }
            // Addresses listed before a pause or a relaunch may have expired: list the chapter again, once,
            // past the runtime's kept page list, which holds those same addresses.
            let again = try await list(id, run: run, comic: comic, chapter: chapter, fresh: true)
            guard isCurrent(id, run) else { throw CancellationError() }
            // Files the new list no longer names are invalidated before the new list is saved, so the
            // saved list never points at another page's bytes; a deletion that fails fails the chapter
            // with the old list still saved, and Retry tries the whole relist again.
            if again.count != pages.count { try Self.clear(folder) }
            else {
                // Same count is not the same chapter: a page whose address moved (reordered, replaced) leaves
                // the file at its index holding another page, which fetch would keep and mark completed.
                for index in again.indices where again[index] != pages[index] {
                    let file = ComicDownloadPaths.page(folder, index)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                }
            }
            pages = again
            let kept = pages.indices.filter { FileManager.default.fileExists(atPath: ComicDownloadPaths.page(folder, $0).path) }.count
            update(id) { $0.pages = again; $0.saved = kept }
            save()
            try await fetch(id, run: run, comic: comic, chapter: chapter, pages: pages, into: folder)
        }
        guard isCurrent(id, run) else { throw CancellationError() }
        let coverFile = ComicDownloadPaths.cover(root, comic: comic.identity)
        if !FileManager.default.fileExists(atPath: coverFile.path), let cover = await fetcher.cover(comic) {
            guard isCurrent(id, run) else { throw CancellationError() }
            // Staged off the main actor under this run's own name, renamed into place only if this run
            // is still the current one: a stopped run writes no cover for a chapter that was removed,
            // and a cover another chapter landed meanwhile is not overwritten.
            let staged = coverFile.deletingLastPathComponent().appending(path: ".cover-\(run.uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: staged) }
            var stagedCover = false
            do { try await Task.detached { try cover.write(to: staged) }.value; stagedCover = true } catch {}
            guard isCurrent(id, run) else { throw CancellationError() }
            if stagedCover { try? FileManager.default.moveItem(at: staged, to: coverFile) }
        }
        guard isCurrent(id, run) else { throw CancellationError() }
        let size = await Task.detached { DownloadLibrary.allocatedSize(folder) }.value
        guard isCurrent(id, run) else { throw CancellationError() }
        let count = pages.count
        finish(id, run: run) { $0.status = .completed; $0.saved = count; $0.size = size; $0.finished = Date() }
    }

    /// The chapter's pages from its source, after the source's previous list finished. Saving the list is
    /// the caller's: a relist invalidates the files the new list moved before the new list is saved.
    private func list(_ id: String, run: UUID, comic: MangaComic, chapter: String?, fresh: Bool) async throws -> [String] {
        let previous = listing[comic.sourceKey], fetcher = fetcher
        let work = Task { () async throws -> [String] in
            await previous?.value
            return try await ComicDownloadRetry.run(fetcher.retry) { try await fetcher.pages(comic, chapter, fresh) }
        }
        listing[comic.sourceKey] = Task { _ = try? await work.value }
        let pages = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        guard isCurrent(id, run) else { throw CancellationError() }
        return pages
    }

    /// The pages not on disk yet, `pagesAtOnce` at a time. A page that fails after its retries fails the chapter once
    /// the others are in, so Retry has only it left to fetch; without a connection the chapter stops at once.
    /// Each page is staged by its child task, off the main actor, in this run's own folder beside the
    /// chapter's; only this loop renames a staged page into the chapter, after checking the run is
    /// still current, with no suspension between the check and the rename. stop() only cancels, and a
    /// fetch that answers anyway (or after remove + re-download recreated the folder) stages into the
    /// old run's folder and is discarded with it, never landing in a newer run's chapter.
    private func fetch(_ id: String, run: UUID, comic: MangaComic, chapter: String?, pages: [String], into folder: URL) async throws {
        guard isCurrent(id, run) else { throw CancellationError() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let missing = pages.indices.filter { !FileManager.default.fileExists(atPath: ComicDownloadPaths.page(folder, $0).path) }
        counts[id] = pages.count - missing.count
        guard !missing.isEmpty else { return }
        let staging = folder.deletingLastPathComponent().appending(path: ".staging-\(run.uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let fetcher = fetcher
        var failure: Error?
        try await withThrowingTaskGroup(of: (Int, Result<URL, Error>).self) { group in
            var next = missing.makeIterator()
            func add(_ index: Int) {
                let url = pages[index], staged = staging.appending(path: String(format: "%04d", index + 1))
                group.addTask {
                    do {
                        let data = try await ComicDownloadRetry.run(fetcher.retry) { try await fetcher.page(comic, chapter, url) }
                        try data.write(to: staged)
                        return (index, .success(staged))
                    } catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<Self.pagesAtOnce { if let index = next.next() { add(index) } }
            while let (index, result) = try await group.next() {
                guard isCurrent(id, run) else { throw CancellationError() }
                switch result {
                case .success(let staged):
                    do {
                        try FileManager.default.moveItem(at: staged, to: ComicDownloadPaths.page(folder, index))
                        counts[id, default: 0] += 1
                    } catch { failure = failure ?? error }
                case .failure(let error):
                    if error is CancellationError || ComicDownloadRetry.stopsChapter(error) { throw error }
                    failure = failure ?? error
                }
                if let index = next.next() { add(index) }
            }
        }
        if let failure { throw failure }
    }

    private nonisolated static func clear(_ folder: URL) throws {
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func finish(_ id: String, run: UUID, _ change: (inout ComicDownload) -> Void) {
        guard isCurrent(id, run) else { return }
        tick()
        running[id] = nil
        counts[id] = nil
        update(id, change)
        save(); schedule()
    }

    private func stop(_ id: String) {
        running[id]?.task.cancel()
        running[id] = nil
        counts[id] = nil
    }

    private func tick() {
        for (id, count) in counts where item(id: id)?.saved != count { update(id) { $0.saved = count } }
        if Date().timeIntervalSince(savedAt) > 5 { save() }
    }

    private func update(_ id: String, _ change: (inout ComicDownload) -> Void) {
        guard let at = positions[id] else { return }
        change(&items[at])
    }

    // MARK: Persistence

    private func load() {
        let saved = ComicDownloadPaths.stored(root, chapters: chapterRows, comics: comicRows)
        indexFile = saved.database
        chaptersWereDamaged = saved.chaptersDamaged
        comicsWereDamaged = saved.comicsDamaged
        let stored = saved.chapters, list = saved.comics
        let manager = FileManager.default
        items = stored.compactMap { item in
            var item = item
            let folder = ComicDownloadPaths.chapterFolder(root, comic: item.comic, chapter: item.chapter)
            if item.status == .completed {
                // Deleted in Finder, or cleared by tvOS to free space.
                guard manager.fileExists(atPath: folder.path) else { return nil }
            } else {
                if item.isActive { item.status = .queued }
                item.saved = item.pages.indices.filter { manager.fileExists(atPath: ComicDownloadPaths.page(folder, $0).path) }.count
            }
            return item
        }
        let kept = Set(items.map(\.comic))
        comics = list.filter { kept.contains($0.id) }
        index.update(items, comics)
    }

    /// The chapters and comics that changed since the last save, as rows in one transaction; without the index file,
    /// both lists as JSON.
    private func save() {
        savedAt = Date()
        index.update(items, comics)
        if let database = DownloadIndex.current(&indexFile, root: root, lists: [chapterRows, comicRows]) {
            return DownloadIndex.write([chapterRows.changes(items), comicRows.changes(comics)], to: database)
        }
        let encoder = JSONEncoder()
        // The folder itself may have been deleted in Finder.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if !chaptersWereDamaged || !items.isEmpty, let data = try? encoder.encode(items) {
            try? data.write(to: ComicDownloadPaths.chapters(root), options: .atomic)
            if !items.isEmpty { chaptersWereDamaged = false }
        }
        if !comicsWereDamaged || !comics.isEmpty, let data = try? encoder.encode(comics) {
            try? data.write(to: ComicDownloadPaths.comics(root), options: .atomic)
            if !comics.isEmpty { comicsWereDamaged = false }
        }
    }
}

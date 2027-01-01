import Foundation
import Observation

/// Where a download came from: enough to resolve the episode again when its links expire.
public struct DownloadSource: Codable, Hashable, Sendable {
    public let siteKey: String
    public let siteName: String
    public let sourceKey: String?
    public let videoID: String
    public let episodeID: String
    public let episodeName: String
    public let address: String
    public let flag: String
    public let detailID: String?
    public init(site: Site, videoID: String, episode: Episode) {
        siteKey = site.key; siteName = site.name; sourceKey = site.sourceKey; self.videoID = videoID
        episodeID = episode.id; episodeName = episode.name; address = episode.address; flag = episode.flag; detailID = episode.videoID
    }
    public var episode: Episode { Episode(id: episodeID, name: episodeName, address: address, flag: flag, videoID: detailID) }
    /// The same episode, on the same source and line.
    public var key: String { [siteKey, videoID, flag, episodeID].joined(separator: "\u{1F}") }
}

extension DownloadItem {
    /// The history entry the episode has when it streams from its source, so playing the saved copy records the
    /// same progress and the same Continue Watching (#960). If the source left the subscription, an offline-only
    /// context keeps the cached episode resumable without asking it to seek online.
    public func historyContext(in subscription: Subscription?) -> PlaybackHistoryContext? {
        if let subscription, let site = subscription.sites.first(where: { $0.key == source.siteKey }) {
            var context = PlaybackHistoryContext(origin: site.origin(or: subscription.origin), sourceKey: site.sourceKey, sourceName: site.name,
                                                 videoID: source.videoID, videoName: title, poster: poster,
                                                 episodeID: source.episodeID, episodeName: source.episodeName, episodeFlag: source.flag)
            context.posterHeaders = posterHeaders.isEmpty ? nil : posterHeaders
            context.officialPage = OfficialVideoPage.validated(source.address)
            return context
        }
        return offlineHistoryContext
    }

    /// A stable, local-only history identity for a download whose source no longer exists.
    public var offlineHistoryContext: PlaybackHistoryContext {
        // ASCII letters and digits only, in the path: a key with ":" or brackets made a host URL(string:) refuses, and the
        // force unwrap stopped the app.
        let encoded = source.siteKey.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) ?? ""
        let origin = URL(string: "tvbox-offline://download/" + encoded) ?? URL(string: "tvbox-offline://download")!
        var context = PlaybackHistoryContext(origin: origin, sourceKey: source.sourceKey ?? source.siteKey,
                                             sourceName: source.siteName, videoID: source.videoID, videoName: title,
                                             poster: poster, episodeID: source.episodeID,
                                             episodeName: source.episodeName, episodeFlag: source.flag)
        context.posterHeaders = posterHeaders.isEmpty ? nil : posterHeaders
        // The episode's official page is saved with the download, as online: danmaku matching asks it
        // directly, and a source leaving the subscription does not unname the page (#5663).
        context.officialPage = OfficialVideoPage.validated(source.address)
        return context
    }

    /// Whether this cached file is the exact source episode named by a history entry, even if its source is no longer
    /// in the subscription and the entry therefore cannot be resolved through a current `Site`.
    public func matchesHistory(_ context: PlaybackHistoryContext) -> Bool {
        (source.sourceKey ?? source.siteKey) == context.sourceKey
            && source.videoID == context.videoID
            && source.episodeID == context.episodeID
            && source.flag == context.episodeFlag
    }
}

/// Device-local viewing progress; a completed episode starts over when opened again.
public struct DownloadWatchProgress: Codable, Hashable, Sendable {
    public let position: Double
    public let duration: Double
    public let updatedAt: Date
    public init(position: Double, duration: Double, updatedAt: Date) {
        self.position = position; self.duration = duration; self.updatedAt = updatedAt
    }
    public var completed: Bool { duration > 0 && position >= duration - 1 }
    public var resumePosition: Double? { !completed && position >= 1 ? position : nil }
}

public struct DownloadItem: Codable, Identifiable, Hashable, Sendable {
    /// The title and episode as the player and the progress show them, the same name only once (#2363).
    public var displayName: String { PlaybackHistoryContext.displayName(video: title, episode: episode) }
    public enum Status: String, Codable, Sendable {
        /// Waiting for a free slot in the queue.
        case queued
        case downloading
        /// Joining or writing the final file.
        case finishing
        case paused, completed, failed
    }
    public enum Kind: String, Codable, Sendable { case file, hls, dash }
    public let id: String
    public let title: String
    public let episode: String
    public let poster: URL?
    public let posterHeaders: [String: String]
    public let source: DownloadSource
    public let created: Date
    public internal(set) var status: Status = .queued
    public internal(set) var failure: String?
    public internal(set) var kind: Kind?
    /// Quality label ("1080P") when the source names one.
    public internal(set) var quality: String?
    public internal(set) var received: Int64 = 0
    /// Total bytes: exact for files, estimated from finished segments for HLS.
    public internal(set) var expected: Int64?
    public internal(set) var completedParts = 0
    public internal(set) var totalParts = 0
    /// The playable file, relative to the download's folder.
    public internal(set) var media: String?
    /// Bytes on disk once finished.
    public internal(set) var size: Int64 = 0
    public internal(set) var finished: Date?
    public internal(set) var cid: String?
    /// The source's comment feed for this episode, carried from the transfer plan so cached
    /// playback can show the same comments the stream had (#4819).
    public internal(set) var danmakuFeed: String?
    public internal(set) var duration: Double?
    /// Whether it can play before it is whole (`TransferPlan.streams`); nil until its link has been looked at.
    public internal(set) var streams: Bool?
    /// The source's own name for the quality it began with (#6438), asked for again when its link is renewed: another
    /// quality is another file, and the download would start over.
    public internal(set) var choice: String?

    /// Shared download files can be watched by different local profiles. Older indexes have no checkpoints.
    public internal(set) var watchProgress: [String: DownloadWatchProgress]?

    /// 0...1, by bytes where the total is known, else by pieces.
    public var fraction: Double {
        if status == .completed { return 1 }
        if kind != .hls, let expected, expected > 0 { return min(1, Double(received) / Double(expected)) }
        return totalParts > 0 ? Double(completedParts) / Double(totalParts) : 0
    }
    public var isActive: Bool { status == .downloading || status == .finishing }
    /// Not finished: running, waiting, paused or failed.
    public var isPending: Bool { status != .completed }
    /// Not finished, and it can play meanwhile (#1264): what is on the device plays from there, the rest from the
    /// source as it is needed.
    public var playsWhileCaching: Bool { isPending && streams == true }

    /// One show's episodes in episode order, by name without what drive sources put around it: a size tag first
    /// ("[2.3GB]Show.S09E16.mkv" sorted before "[2.9GB]Show.S09E15.mkv", so 14 played on into 16, #1022), the share's tag
    /// and the file extension. Each name is cleaned once.
    public static func inEpisodeOrder(_ items: [DownloadItem]) -> [DownloadItem] {
        items.map { (key: EpisodeLabels.clean($0.episode), item: $0) }.sorted { a, b in
            let order = a.key.localizedStandardCompare(b.key)
            if order != .orderedSame { return order == .orderedAscending }
            return a.item.episode.localizedStandardCompare(b.item.episode) == .orderedAscending
        }.map(\.item)
    }

    /// Whether two saved copies are the same episode from different lines: the cleaned name
    /// `inEpisodeOrder` sorts by, so copies of one episode already sit together.
    func isSameEpisode(as other: DownloadItem) -> Bool {
        EpisodeLabels.clean(episode) == EpisodeLabels.clean(other.episode)
    }

    /// How many episodes `items` hold, the same episode saved from different lines counting once
    /// (#10864): what a show's badge and summary say, where `items.count` would count copies.
    public static func episodeCount(in items: [DownloadItem]) -> Int {
        Set(items.map { EpisodeLabels.clean($0.episode) }).count
    }

    /// What a cached show's Play goes on with (#4484), as Continue does on a video's page: the episode watched last, or
    /// once that one is finished, the one saved after it. Nil when none has been watched, or the last one watched is
    /// finished and was the last saved, so Play starts from the first. `episodes` are in episode order; `progress` is
    /// where each was left (`Store.cachedProgress`, the newer of its own and its online history).
    public static func continuation(in episodes: [DownloadItem], progress: (DownloadItem) -> DownloadWatchProgress?) -> DownloadItem? {
        let watched = episodes.indices.compactMap { index in progress(episodes[index]).map { (index: index, progress: $0) } }
        guard let last = watched.max(by: { $0.progress.updatedAt < $1.progress.updatedAt }) else { return nil }
        if !last.progress.completed { return episodes[last.index] }
        // The same episode saved from another line is not the next episode (#10864): skip its copies,
        // and keep the finished episode's line for the next one when it was saved from there too.
        let finished = episodes[last.index]
        guard let next = episodes[(last.index + 1)...].firstIndex(where: { !$0.isSameEpisode(as: finished) }) else { return nil }
        let copies = episodes[next...].prefix { $0.isSameEpisode(as: episodes[next]) }
        return copies.first { $0.source.flag == finished.source.flag } ?? episodes[next]
    }
}

/// Downloaded episodes and the queue that fetches them. A fixed number of downloads run at once
/// (`simultaneous`); the rest wait in order. Progress survives pausing, quitting and expired links:
/// each download keeps its finished pieces on disk and resolves the episode again when needed.
@MainActor @Observable public final class DownloadLibrary {
    /// The app's library loads its index after launch (`Store` wakes it), not while the first frame is being made:
    /// reading the index and checking every finished download against the disk held up launch, as the music and
    /// comic libraries' indexes did before their wakes were deferred. Anything that needs the items sooner loads
    /// them then (`loadIfNeeded`), so no caller sees a list that is only not read yet as an empty one.
    public static let shared = DownloadLibrary(deferLoad: true)
    /// Addresses of downloaded episodes for the player: `tvbox-download://<id>`.
    nonisolated public static let scheme = "tvbox-download"

    public private(set) var items: [DownloadItem] = [] {
        didSet {
            if updatingProgress {
                let pending = items.filter(\.isPending)
                if pending != pendingItems { pendingItems = pending }
            } else {
                syncBuckets()
            }
        }
    }
    /// Downloads still running, waiting, paused or failed.
    public private(set) var pendingItems: [DownloadItem] = []
    /// Finished downloads on this device. Updated only when completed downloads actually change, so progress ticks
    /// don't invalidate views showing cached videos.
    public private(set) var completedItems: [DownloadItem] = []
    /// Whether the library has no downloads at all, so views don't observe progress ticks just to check emptiness.
    public private(set) var isEmpty = true
    /// Bytes per second for each running download, smoothed over a few seconds.
    public private(set) var rates: [String: Double] = [:]
    /// Disk use, refreshed by `measure()`.
    public private(set) var usage = Usage()
    public struct Usage: Sendable, Equatable {
        public var downloads: Int64 = 0
        public var available: Int64?
        public var capacity: Int64?
    }
    /// How many downloads run at once, 1 to 4.
    public var simultaneous: Int {
        didSet {
            // @Observable runs didSet again for an assignment made inside it, so only assign when clamping.
            let clamped = min(max(simultaneous, 1), 4)
            guard clamped == simultaneous else { simultaneous = clamped; return }
            defaults.set(simultaneous, forKey: "downloadsSimultaneous")
            schedule()
        }
    }
    /// The ages Offline Cache can keep a finished download before deleting it by itself (#5875); 0 keeps them all.
    /// A hundred episodes of a season fill a phone, and taking them off was one row at a time.
    public var autoDeleteDays: Int {
        didSet {
            guard autoDeleteDays != oldValue else { return }
            defaults.set(max(0, autoDeleteDays), forKey: Self.autoDeleteKey)
            pruneOld()
        }
    }
    /// UserDefaults key for `autoDeleteDays`.
    public static let autoDeleteKey = "downloadsAutoDeleteDays"
    /// The ages the setting offers, in days.
    public static let autoDeleteAges = [7, 14, 30, 60]
    /// Cache on Wi-Fi only: off Wi-Fi, downloads wait for Wi-Fi instead of spending mobile data (#2746).
    public var wifiOnly: Bool {
        didSet {
            guard wifiOnly != oldValue else { return }
            defaults.set(wifiOnly, forKey: "downloadsWifiOnly")
            // A session's network rule is fixed when it is made, so each rule has a session of its own. Running
            // downloads start again on the new one from where they were, as after `suspend()`. Neither session is
            // ever invalidated: a running transfer makes a request for each piece on the session it was given, and
            // a task made on an invalidated session raises an exception.
            let ids = Array(running.keys)
            for id in ids { stop(id); update(id) { $0.status = .queued } }
            if !ids.isEmpty { save() }
            schedule()
        }
    }
    /// UserDefaults key for caching the next episode once a cached one is half watched (#2492). Off unless chosen.
    public static let cachesNextKey = "downloadsNextEpisode"
    /// Half the episode, the same for a short one as for an hour: started and dropped, it asks for nothing more.
    public static func nextIsDue(position: Double, duration: Double) -> Bool {
        position.isFinite && duration.isFinite && duration > 0 && position / duration >= 0.5
    }
    /// Resolves an episode to its current media address; set by the app, which knows the sources.
    @ObservationIgnored public var resolver: (@MainActor @Sendable (DownloadItem) async throws -> Channel)?
    /// Failures of offline subtitle backfill, backed off so an unavailable source isn't retried on every play.
    @ObservationIgnored private var subtitleFailures: [String: Date] = [:]
    /// Called after download rows are deleted, so cached-only history can be cleaned too.
    @ObservationIgnored public var onRemove: (@MainActor ([DownloadItem]) -> Void)?
    /// Called each time a download starts running. The iOS app uses it to keep downloads going in the background.
    @ObservationIgnored public var onStart: (@MainActor () -> Void)?
    /// While it is on, watching a download leaves its resume position as it was (#3021).
    @ObservationIgnored public var incognito = Incognito.shared

    public let root: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let anyNetwork: URLSession
    @ObservationIgnored private let wifiNetwork: URLSession
    /// What new transfers fetch with: the Wi-Fi Only one waits for Wi-Fi rather than use mobile data.
    private var session: URLSession { wifiOnly ? wifiNetwork : anyNetwork }
    @ObservationIgnored private var running: [String: (run: UUID, task: Task<Void, Never>, meter: DownloadMeter)] = [:]
    @ObservationIgnored private var samples: [String: (date: Date, bytes: Int64)] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var savedAt = Date.distantPast
    /// The list's rows (`DownloadIndex`); nil keeps it in `downloads.json`.
    @ObservationIgnored private var indexFile: Database?
    @ObservationIgnored private let indexRows = DownloadIndex.List<DownloadItem>("downloads", id: \.id)
    @ObservationIgnored private var indexByID: [String: Int] = [:]
    /// The JSON list couldn't be decoded at load and was set aside (`DamagedFile`): an empty list is not written
    /// back over where it lived until the library holds something again.
    @ObservationIgnored private var indexWasDamaged = false
    @ObservationIgnored private var indexBySource: [SourceKey: Int] = [:]
    @ObservationIgnored private var updatingProgress = false
    /// The index has been read. Until then `items` is not empty, it is unread, and nothing may save over it.
    @ObservationIgnored private var loaded = false

    private struct SourceKey: Hashable {
        let siteKey: String
        let videoID: String
        let flag: String
        let episodeID: String
        init(_ source: DownloadSource) {
            siteKey = source.siteKey; videoID = source.videoID; flag = source.flag; episodeID = source.episodeID
        }
    }

    private static func makeSession(wifiOnly: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = max(8, CloudDevice.maxConnections + 2)
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        // With waitsForConnectivity, a cellular ban holds the transfer until Wi-Fi appears instead of
        // failing it; without the ban the session behaves exactly as before. A personal hotspot is mobile
        // data too (an "expensive" network).
        configuration.allowsCellularAccess = !wifiOnly
        configuration.allowsExpensiveNetworkAccess = !wifiOnly
        configuration.waitsForConnectivity = wifiOnly
        return URLSession(configuration: configuration)
    }

    public init(root: URL = DownloadLibrary.defaultRoot, defaults: UserDefaults = .standard, deferLoad: Bool = false) {
        self.root = root; self.defaults = defaults
        wifiOnly = defaults.bool(forKey: "downloadsWifiOnly")
        anyNetwork = Self.makeSession(wifiOnly: false)
        wifiNetwork = Self.makeSession(wifiOnly: true)
        let stored = defaults.integer(forKey: "downloadsSimultaneous")
        simultaneous = stored > 0 ? min(stored, 4) : 2
        autoDeleteDays = max(0, defaults.integer(forKey: Self.autoDeleteKey))
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var folder = root; try? folder.setResourceValues(values)
        #endif
        if deferLoad { return }
        loadIfNeeded()
    }

    /// Reads the index once, sweeps what was left over, and starts what was waiting. The shared library does this
    /// just after launch (`wake`); a caller that needs the items before that does it here, synchronously, rather
    /// than act on an unread list. Saving is refused until this has run, so an early setting change cannot write
    /// an empty list over the index.
    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        load()
        deleteLeftovers()
        // Downloads that were running when the app quit wait for the app to set `resolver`.
        Task { @MainActor in self.schedule() }
    }

    /// tvOS gives apps no lasting storage besides Caches, which the system may clear when space runs low.
    public nonisolated static var defaultRoot: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "Downloads")
        #elseif os(macOS)
        URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Yingxia").appending(path: "Downloads")
        #else
        URL.applicationSupportDirectory.appending(path: "Downloads")
        #endif
    }

    // MARK: Queue

    /// Adds an episode to the queue. Already downloaded or queued episodes are left as they are;
    /// a failed one is retried. Returns the episode's download.
    @discardableResult
    public func download(_ source: DownloadSource, title: String, poster: URL?, posterHeaders: [String: String] = [:]) -> DownloadItem {
        loadIfNeeded()
        if let existing = item(for: source) {
            if existing.status == .failed || existing.status == .paused { resume(existing.id) }
            return existing
        }
        let item = DownloadItem(id: UUID().uuidString.lowercased(), title: title, episode: source.episodeName, poster: poster.flatMap(PosterResource.storable),
                                posterHeaders: posterHeaders, source: source, created: Date())
        items.append(item)
        save()
        schedule()
        return item
    }

    public func item(for source: DownloadSource) -> DownloadItem? {
        loadIfNeeded()
        let current = items
        guard let index = indexBySource[SourceKey(source)], current.indices.contains(index) else { return nil }
        return current[index]
    }
    public func item(id: String) -> DownloadItem? {
        loadIfNeeded()
        let current = items
        guard let index = indexByID[id], current.indices.contains(index) else { return nil }
        return current[index]
    }
    public func completedItem(for context: PlaybackHistoryContext) -> DownloadItem? {
        loadIfNeeded()
        return items.first { $0.status == .completed && $0.matchesHistory(context) }
    }

    public func recordPlayback(id: String, profile: String, position: Double, duration: Double, now: Date = Date()) {
        loadIfNeeded()
        guard incognito.remembers, position.isFinite, position >= 1, duration.isFinite, duration >= 0,
              let index = indexByID[id], items.indices.contains(index), items[index].status == .completed else { return }
        let position = duration > 0 ? min(position, duration) : position
        var checkpoints = items[index].watchProgress ?? [:]
        if let previous = checkpoints[profile], abs(previous.position - position) < 0.25, previous.duration == duration { return }
        checkpoints[profile] = DownloadWatchProgress(position: position, duration: duration, updatedAt: now)
        items[index].watchProgress = checkpoints
        save()
    }

    public func pause(_ id: String) {
        guard let item = item(id: id), item.isPending, item.status != .failed else { return }
        stop(id)
        update(id) { $0.status = .paused }
        save(); schedule()
    }

    /// Puts a paused or failed download back in the queue.
    public func resume(_ id: String) {
        guard let item = item(id: id), item.status == .paused || item.status == .failed else { return }
        update(id) { $0.status = .queued; $0.failure = nil }
        save(); schedule()
    }

    /// Moves a waiting download to the front of the queue.
    public func prioritize(_ id: String) {
        loadIfNeeded()
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == .queued,
              let first = items.firstIndex(where: { $0.status == .queued }), first < index else { return }
        items.insert(items.remove(at: index), at: first)
        save()
    }

    public func remove(_ ids: [String]) {
        loadIfNeeded()
        let removed = items.filter { ids.contains($0.id) }
        var leaving: [URL] = []
        var stopped: [(id: String, task: Task<Void, Never>)] = []
        for id in ids {
            if let task = running[id]?.task { stopped.append((id, task)) }
            stop(id)
            if let folder = setAside(folder(id)) { leaving.append(folder) }
        }
        items.removeAll { ids.contains($0.id) }
        if !removed.isEmpty { onRemove?(removed) }
        save(); schedule()
        let deleting = Self.delete(leaving)
        Task {
            await deleting?.value
            // A cancelled transfer may still be writing to its folder when setAside runs (#11055):
            // wait for it to finish unwinding, then remove anything it recreated.
            var trailing: [URL] = []
            for (id, task) in stopped {
                await task.value
                if indexByID[id] == nil, let folder = setAside(folder(id)) { trailing.append(folder) }
            }
            await Self.delete(trailing)?.value
            await measure()
        }
    }

    /// Moves a download's folder out of the way at once, for `delete` to empty off the main thread: an HLS episode is
    /// thousands of small files, and deleting a few shows' held the screen until iOS ended the app.
    private func setAside(_ folder: URL) -> URL? {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return nil }
        let target = leftovers.appending(path: UUID().uuidString)
        do {
            try files.createDirectory(at: leftovers, withIntermediateDirectories: true)
            try files.moveItem(at: folder, to: target)
            return target
        } catch {
            try? files.removeItem(at: folder)
            return nil
        }
    }
    /// Deleted downloads whose files are still going. What the app was closed on goes at the next launch.
    private var leftovers: URL { root.appending(path: "Removed") }
    private func deleteLeftovers() {
        if root == Self.defaultRoot { Task.detached(priority: .utility) { await CENCFiles.shared.clearEarlier() } }
        var stale = (try? FileManager.default.contentsOfDirectory(at: leftovers, includingPropertiesForKeys: nil)) ?? []
        // Sweep orphaned download folders outside the index (e.g. from a cancelled transfer or a crash, #11055).
        // Only with an index that could be read: without one, every download would look orphaned. A set-aside
        // damaged list counts as unread too: its downloads are the ones that would look orphaned.
        if indexFile != nil, !DamagedFile.exists(beside: index), !DamagedFile.exists(beside: index, stem: "downloads-rows") {
            let known = Set(items.map(\.id))
            let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for url in entries where UUID(uuidString: url.lastPathComponent) != nil && !known.contains(url.lastPathComponent) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, let moved = setAside(url) {
                    stale.append(moved)
                }
            }
        }
        Self.delete(stale)
    }
    @discardableResult
    private nonisolated static func delete(_ folders: [URL]) -> Task<Void, Never>? {
        guard !folders.isEmpty else { return nil }
        return Task.detached(priority: .utility) {
            for folder in folders {
                Transfer.discardCopies(of: folder)
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    public func pauseAll() {
        loadIfNeeded()
        for item in items where item.status == .queued || item.isActive { stop(item.id); update(item.id) { $0.status = .paused } }
        save()
    }

    public func resumeAll() {
        loadIfNeeded()
        for item in items where item.status == .paused || item.status == .failed { update(item.id) { $0.status = .queued; $0.failure = nil } }
        save(); schedule()
    }

    /// Stops running downloads without pausing them, for when the app goes to the background:
    /// they continue from where they were on `wake()`.
    public func suspend() {
        loadIfNeeded()
        for id in running.keys { stop(id); update(id) { $0.status = .queued } }
        save()
    }
    public func wake() {
        loadIfNeeded()
        pruneOldOnceADay()
        schedule()
    }

    /// Deletes the finished downloads kept longer than `autoDeleteDays` since they finished, through the same
    /// `remove` a row's Delete uses. The age counts from finishing, not from queueing: one that waited or was
    /// paused for most of that time and has only just finished is not deleted at once. A download finished
    /// before that time was kept counts from when it was queued. A download still running, paused or failed
    /// is left alone: it is work in hand, not a cache. Returns how many went, for the tests and for the note
    /// a page may show.
    @discardableResult
    public func pruneOld(now: Date = Date()) -> Int {
        loadIfNeeded()
        let days = autoDeleteDays
        guard days > 0 else { return 0 }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        let ids = items.filter { $0.status == .completed && ($0.finished ?? $0.created) < cutoff }.map(\.id)
        guard !ids.isEmpty else { return 0 }
        remove(ids)
        return ids.count
    }

    /// The same sweep, at most once a day: `wake()` runs every time the app comes back, and walking the list on each
    /// return to delete nothing would spend the viewer's battery on nothing.
    private func pruneOldOnceADay(now: Date = Date()) {
        guard autoDeleteDays > 0 else { return }
        if let last = defaults.object(forKey: Self.lastPruneKey) as? Date, now.timeIntervalSince(last) < 86_400 { return }
        defaults.set(now, forKey: Self.lastPruneKey)
        pruneOld(now: now)
    }
    /// UserDefaults key for the day of the last automatic sweep.
    private static let lastPruneKey = "downloadsLastPrune"

    /// Starts waiting downloads, oldest first, while fewer than `simultaneous` run.
    private func schedule() {
        guard loaded, resolver != nil else { return }
        for item in items where item.status == .queued {
            guard running.count < simultaneous else { break }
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
        let run = UUID(), meter = DownloadMeter()
        update(id) { $0.status = .downloading; $0.failure = nil }
        let folder = folder(id)
        let transfer = Transfer(folder: folder, meter: meter, session: session, resolve: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.resolve(id)
        }, note: { [weak self] note in
            await self?.apply(note, to: id, run: run)
        })
        let task = Task { [weak self] in
            do {
                let media = try await transfer.run()
                let size = Self.allocatedSize(folder)
                self?.finish(id, run: run) { $0.status = .completed; $0.media = media; $0.size = size; $0.finished = Date(); $0.received = size }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                Diagnostics.shared.failure("download", "failed id=\(id)", error)
                self?.finish(id, run: run) { $0.status = .failed; $0.failure = error.localizedDescription }
            }
        }
        running[id] = (run, task, meter)
        onStart?()
    }

    /// The quality to fetch `item` in: what it began with, the source's first for one begun before this was kept, and
    /// for a new one what playback would pick without asking (#6438), or the source's first when it would ask.
    public func quality(for item: DownloadItem, in plan: PlaybackPlan) -> PlaybackChoice? {
        let item = self.item(id: item.id) ?? item
        if item.choice != nil || item.kind != nil {
            return plan.choices.first { $0.name == item.choice } ?? plan.choices.first
        }
        let picked = RememberedQuality.automaticChoice(in: plan, for: item.source.siteKey, defaults: defaults) ?? plan.choices.first
        update(item.id) { $0.choice = picked?.name }; save()
        return picked
    }

    private func resolve(_ id: String) async throws -> Channel {
        guard let resolver, let item = item(id: id) else { throw CancellationError() }
        return try await resolver(item)
    }

    private func apply(_ note: TransferNote, to id: String, run: UUID) {
        guard running[id]?.run == run else { return }
        switch note {
        case .prepared(let plan):
            update(id) {
                $0.kind = DownloadItem.Kind(rawValue: plan.kind.rawValue)
                $0.quality = plan.label; $0.cid = plan.cid; $0.danmakuFeed = plan.danmakuFeed; $0.duration = plan.duration
                $0.expected = plan.expected
                $0.streams = plan.streams
            }
            tick()
        case .finishing:
            update(id) { $0.status = .finishing }
        }
    }

    private func finish(_ id: String, run: UUID, _ change: (inout DownloadItem) -> Void) {
        guard running[id]?.run == run else { return }
        tick()
        running[id] = nil; samples[id] = nil; rates[id] = nil
        update(id, change)
        save(); schedule()
        Task { await measure() }
    }

    private func stop(_ id: String) {
        running[id]?.task.cancel()
        running[id] = nil; samples[id] = nil; rates[id] = nil
    }

    /// Copies running downloads' counters into their items and works out speeds.
    private func tick() {
        let now = Date()
        var updated = items
        var changed = false
        for (id, entry) in running {
            let value = entry.meter.snapshot
            if let index = indexByID[id], updated.indices.contains(index) {
                var item = updated[index]
                item.received = value.received; item.completedParts = value.parts; item.totalParts = value.total
                if item.kind == .hls, value.parts > 0, value.total > 0 {
                    item.expected = Int64(Double(value.received) / Double(value.parts) * Double(value.total))
                } else if let expected = value.expected { item.expected = expected }
                if item != updated[index] {
                    updated[index] = item
                    changed = true
                }
            }
            if let last = samples[id], now.timeIntervalSince(last.date) > 0.5 {
                let rate = max(0, Double(value.received - last.bytes) / now.timeIntervalSince(last.date))
                rates[id] = rates[id].map { $0 * 0.6 + rate * 0.4 } ?? rate
            }
            samples[id] = (now, value.received)
        }
        if changed {
            updatingProgress = true
            defer { updatingProgress = false }
            items = updated
        }
        if now.timeIntervalSince(savedAt) > 5 { save() }
    }

    private func update(_ id: String, _ change: (inout DownloadItem) -> Void) {
        guard let index = indexByID[id], items.indices.contains(index) else { return }
        change(&items[index])
    }

    private func syncBuckets() {
        var byID: [String: Int] = [:]
        var bySource: [SourceKey: Int] = [:]
        byID.reserveCapacity(items.count)
        bySource.reserveCapacity(items.count)
        var pending: [DownloadItem] = []
        var completed: [DownloadItem] = []
        for (index, item) in items.enumerated() {
            if byID[item.id] == nil { byID[item.id] = index }
            let key = SourceKey(item.source)
            if bySource[key] == nil { bySource[key] = index }
            if item.isPending { pending.append(item) } else { completed.append(item) }
        }
        indexByID = byID
        indexBySource = bySource
        let empty = items.isEmpty
        if empty != isEmpty { isEmpty = empty }
        if pending != pendingItems { pendingItems = pending }
        if completed != completedItems { completedItems = completed }
    }

    // MARK: Playback

    /// Finished episodes of the show a download belongs to, including the same episode saved from different lines.
    public func completedEpisodes(inShowOf url: URL) -> [DownloadItem] {
        loadIfNeeded()
        guard url.scheme == Self.scheme, let id = url.host(), let current = item(id: id) else { return [] }
        return DownloadItem.inEpisodeOrder(completedItems.filter {
            $0.status == .completed && $0.source.siteKey == current.source.siteKey && $0.source.videoID == current.source.videoID
        })
    }

    /// The finished download `offset` places from the one `url` plays, among its show's saved episodes in the
    /// order Downloads lists them: what the player's Previous and Next reach, and what plays on after it.
    public func neighbor(of url: URL, offset: Int) -> DownloadItem? {
        loadIfNeeded()
        let show = completedEpisodes(inShowOf: url)
        guard offset != 0, let id = url.host(), let index = show.firstIndex(where: { $0.id == id }) else { return nil }
        // Step by episode, not by saved copy (#10864): the same episode from another line is not the
        // next episode. Copies of one episode sit together; the target keeps the current line when saved.
        let current = show[index], step = offset > 0 ? 1 : -1
        var remaining = abs(offset), place = index
        while remaining > 0 {
            let leaving = show[place]
            var next = place + step
            while show.indices.contains(next), show[next].isSameEpisode(as: leaving) { next += step }
            guard show.indices.contains(next) else { return nil }
            place = next; remaining -= 1
            if remaining == 0 {
                var copies = [show[place]]
                var other = place + step
                while show.indices.contains(other), show[other].isSameEpisode(as: show[place]) { copies.append(show[other]); other += step }
                other = place - step
                while show.indices.contains(other), show[other].isSameEpisode(as: show[place]) { copies.append(show[other]); other -= step }
                return copies.first { $0.source.flag == current.source.flag } ?? show[place]
            }
        }
        return nil
    }

    /// What the player opens for a finished download: under the episode's history entry when there is one
    /// (`DownloadItem.historyContext(in:)`), so it records progress and opens where it stopped.
    public func channel(for item: DownloadItem, context: PlaybackHistoryContext? = nil, resumePosition: Double? = nil) -> Channel {
        Channel(name: item.displayName, group: L10n.text("Offline Cache"), url: URL(string: "\(Self.scheme)://\(item.id)")!,
                skipScope: context?.id, historyContext: context, resumePosition: resumePosition,
                subtitles: savedSubtitles(for: item.id))
    }

    /// The source subtitles saved beside `id`, as local files the subtitle player reads directly (#10484).
    public func savedSubtitles(for id: String) -> [ExternalSubtitle] {
        let folder = folder(id)
        guard let data = try? Data(contentsOf: folder.appending(path: "plan.json")),
              let plan = try? JSONDecoder().decode(TransferPlan.self, from: data) else { return [] }
        return (plan.subtitles ?? []).compactMap { saved in
            let url = folder.appending(path: saved.file)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return ExternalSubtitle(name: saved.name, url: url, language: saved.language, format: saved.format)
        }
    }

    /// For a video cached before subtitles were kept, resolve its source once and fetch only the matching
    /// subtitles into its folder — the media itself is never fetched again. Failures stay quiet and back off
    /// for ten minutes, so offline playback or a vanished source is unaffected.
    public func fetchSubtitlesIfNeeded(for url: URL) async -> [ExternalSubtitle] {
        guard url.scheme == Self.scheme, let id = url.host(), let item = item(id: id), item.status == .completed,
              savedSubtitles(for: id).isEmpty else { return [] }
        let file = folder(id).appending(path: "plan.json")
        var plan = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(TransferPlan.self, from: $0) }
            ?? TransferPlan(kind: .file, headers: [:])
        // Asked already, and the source had none: it isn't opened again on every play.
        guard plan.subtitles == nil else { return [] }
        if let failed = subtitleFailures[id], Date().timeIntervalSince(failed) < 600 { return [] }
        guard let resolver else { return [] }
        let folder = folder(id)
        do {
            let channel = try await resolver(item)
            let saved = await Task.detached { await Transfer.saveSubtitles(from: channel, in: folder) }.value
            // The source offered some and none came: asked again later, not taken for a source without any.
            guard !saved.isEmpty || channel.subtitles.isEmpty else { subtitleFailures[id] = Date(); return [] }
            plan.subtitles = saved
            try? JSONEncoder().encode(plan).write(to: file, options: .atomic)
            subtitleFailures[id] = nil
            return savedSubtitles(for: id)
        } catch {
            subtitleFailures[id] = Date()
            Diagnostics.shared.record(.info, "download", "subtitle backfill failed id=\(id) \(error.localizedDescription)")
            return []
        }
    }

    /// The file (or, for HLS, the loopback address) that plays a `tvbox-download://` address. An HDR MKV saved
    /// before downloads became MP4s is rewrapped first, which `progress` follows (0...1). An unfinished download
    /// that `playsWhileCaching` plays from the loopback server (`DownloadStream`).
    public func playbackAddress(for url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard url.scheme == Self.scheme, let id = url.host(), let item = item(id: id) else {
            throw TVError.unsupported(L10n.text("This cached video is no longer on this device."))
        }
        if item.status != .completed {
            // Still being fetched (#1264): the loopback server reads what is here and fetches the rest as it plays.
            guard let address = try await DownloadStream.address(in: folder(id), root: root) else {
                throw TVError.unsupported(L10n.text("This video can play once it has finished caching."))
            }
            Diagnostics.shared.record(.info, "download", "playing while caching id=\(id) kind=\(item.kind?.rawValue ?? "-") done=\(Int(item.fraction * 100))%")
            return address
        }
        guard var media = item.media else { throw TVError.unsupported(L10n.text("This cached video is no longer on this device.")) }
        var file = folder(id).appending(path: media)
        guard FileManager.default.fileExists(atPath: file.path) else {
            // Deleted or moved away in Finder: stop listing it as downloaded.
            remove([id])
            throw TVError.unsupported(L10n.text("This cached video is no longer on this device."))
        }
        if let named = Self.renamed(media, in: folder(id)) {
            media = named
            file = folder(id).appending(path: media)
            update(id) { $0.media = named }
            save()
        }
        if Remux.handles(name: media) {
            let rewrapped = await Self.rewrap(media, in: folder(id), progress: progress)
            try Task.checkCancellation()
            if rewrapped != media {
                media = rewrapped
                file = folder(id).appending(path: media)
                let size = Self.allocatedSize(folder(id))
                update(id) { $0.media = rewrapped; $0.size = size }
                save()
            }
        }
        if let cid = item.cid { DanmakuSource.register(url, bilibiliCID: cid, duration: item.duration) }
        // The source's comment feed, re-registered under the cached address: source feeds are
        // registered under the stream address at play time, so the player never consulted them
        // for a `tvbox-download://` address (#4819).
        if let feed = item.danmakuFeed { DanmakuSource.register(url, feed: feed, duration: item.duration) }
        if media.hasSuffix(".m3u8") { return try await LocalMediaServer.shared.address(of: file, root: root) }
        return file
    }

    // MARK: Storage

    /// A finished download's playable file, for showing it in Finder.
    public func file(for item: DownloadItem) -> URL? {
        guard item.status == .completed, let media = item.media else { return nil }
        return folder(item.id).appending(path: media)
    }

    /// Forgets finished downloads whose file is gone: deleted or moved away in Finder, or cleared by
    /// tvOS to free space. They would otherwise stay listed and fail to play.
    public func forgetMissing() {
        loadIfNeeded()
        let missing = items.filter { $0.status == .completed && !hasMedia($0) }.map(\.id)
        if !missing.isEmpty { remove(missing) }
    }

    /// Measures the downloads on disk and the space left on the device.
    public func measure() async {
        loadIfNeeded()
        let root = root
        let snapshot = items.map { (id: $0.id, completed: $0.status == .completed, media: $0.media) }
        let measured = await Task.detached {
            var missing: [String] = []
            var sizes: [String: Int64] = [:]
            var total: Int64 = 0
            for entry in snapshot {
                let dir = root.appending(path: entry.id)
                if entry.completed {
                    guard let media = entry.media, FileManager.default.fileExists(atPath: dir.appending(path: media).path) else {
                        missing.append(entry.id)
                        continue
                    }
                }
                let size = Self.allocatedSize(dir)
                sizes[entry.id] = size
                total += size
            }
            let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey])
            let usage = Usage(downloads: total, available: Self.availableCapacity(at: root),
                              capacity: values?.volumeTotalCapacity.map(Int64.init))
            return (missing: missing, sizes: sizes, usage: usage)
        }.value
        if !measured.missing.isEmpty { remove(measured.missing) }
        var updated = items
        var changed = false
        for index in updated.indices where updated[index].status == .completed {
            if let size = measured.sizes[updated[index].id], updated[index].size != size {
                updated[index].size = size
                changed = true
            }
        }
        if changed { items = updated }
        usage = measured.usage
    }

    nonisolated static func availableCapacity(at url: URL) -> Int64? {
        var url = url
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 { url.deleteLastPathComponent() }
        #if os(tvOS)
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init)
        #else
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
        #endif
    }

    /// Gives a disc image or an MKV its own name when it was saved as an MP4, as builds before #5179 did with one whose
    /// address had no name: AVPlayer was handed it, and could never open it (#10557). Nil when the name is right.
    nonisolated static func renamed(_ media: String, in folder: URL) -> String? {
        guard media == "media.mp4", let file = try? FileHandle(forReadingFrom: folder.appending(path: media)) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: DiscImage.headLength) else { return nil }
        let kind = Transfer.fileExtension(folder.appending(path: media), mime: "", head: head)
        guard ["iso", "mkv"].contains(kind) else { return nil }
        let name = "media." + kind
        do { try FileManager.default.moveItem(at: folder.appending(path: media), to: folder.appending(path: name)) } catch { return nil }
        Diagnostics.shared.record(.info, "download", "a cached \(kind) was named mp4: renamed")
        return name
    }

    /// Keeps a downloaded HDR MKV as an MP4 that AVPlayer opens itself (see `Rewrap`) and returns the playable
    /// file's name. The MKV stays when no MP4 is needed, there is no room for one, or writing it fails.
    nonisolated static func rewrap(_ name: String, in folder: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> String {
        guard Remux.handles(name: name) else { return name }
        let source = folder.appending(path: name), target = folder.appending(path: rewrappedName)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let began = Date()
        do {
            if let free = availableCapacity(at: folder), size + (64 << 20) > free {
                // Probed first: an SDR file needs no room.
                guard try await Rewrap.needed(source) else { return name }
                Diagnostics.shared.record(.warning, "download", "rewrap skipped size=\(size) free=\(free)")
                return name
            }
            guard let selection = try await Rewrap.run(source, to: target, progress: progress) else { return name }
            try FileManager.default.removeItem(at: source)
            Diagnostics.shared.record(.info, "download", "rewrap mp4 streams=\(selection.streams.map(\.codec)) dropped=\(selection.dropped.map(\.codec)) size=\(size) s=\(Int(Date().timeIntervalSince(began)))")
            return rewrappedName
        } catch {
            try? FileManager.default.removeItem(at: target)
            if !(error is CancellationError) { Diagnostics.shared.failure("download", "rewrap", error) }
            return name
        }
    }
    /// The MP4 a downloaded MKV becomes.
    nonisolated static let rewrappedName = "media.mp4"

    nonisolated static func allocatedSize(_ folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }

    // MARK: Persistence

    private func folder(_ id: String) -> URL { root.appending(path: id) }
    /// The list as build 82 and earlier kept it: read once into `DownloadIndex`, and saved again when that can't be opened.
    private var index: URL { root.appending(path: "downloads.json") }
    private func hasMedia(_ item: DownloadItem) -> Bool {
        guard let media = item.media else { return false }
        return FileManager.default.fileExists(atPath: folder(item.id).appending(path: media).path)
    }

    private func load() {
        let stored: [DownloadItem]
        if let database = DownloadIndex.open(root: root), let rows = try? database.write({ try indexRows.load($0, importing: index) }) {
            indexFile = database
            stored = rows
        } else {
            guard let data = try? Data(contentsOf: index) else {
                // Set aside as damaged on the way here (the import above), or an earlier launch: the empty list
                // is not the truth, and is not written back over the place the list lived.
                indexWasDamaged = DamagedFile.exists(beside: index)
                return
            }
            guard let decoded = try? JSONDecoder().decode([DownloadItem].self, from: data) else {
                DamagedFile.setAside(index)
                indexWasDamaged = true
                Diagnostics.shared.record(.warning, "download", "downloads list can't be decoded; set aside")
                return
            }
            stored = decoded
        }
        items = stored.compactMap { item in
            var item = item
            if item.status == .completed {
                // tvOS may have cleared the folder to free space, or the file was moved away.
                guard hasMedia(item) else { return nil }
            } else if item.isActive {
                item.status = .queued
            }
            return item
        }
    }

    /// The items that changed since the last save, as rows; without the index file, the whole list as JSON.
    private func save() {
        // An unread index is not an empty one: never write over it.
        guard loaded else { return }
        savedAt = Date()
        if let database = DownloadIndex.current(&indexFile, root: root, lists: [indexRows]) {
            return DownloadIndex.write([indexRows.changes(items)], to: database)
        }
        guard !indexWasDamaged || !items.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(items) else { return }
        // The folder itself may have been deleted in Finder.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: index, options: .atomic)
        if !items.isEmpty { indexWasDamaged = false }
    }
}

import Foundation
import Observation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Where the comic section keeps its files, and the viewer's shelf: favorites and reading history.
public enum MangaLibrary {
    public static var root: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/Manga", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/Manga", directoryHint: .isDirectory)
        #endif
    }

    /// Where reading stopped in one comic.
    public struct Progress: Codable, Hashable, Sendable, Identifiable {
        public var comic: MangaComic
        public var chapterID: String?
        public var chapterTitle: String
        public var chapterIndex: Int
        public var chapterCount: Int
        public var page: Int
        public var pageCount: Int
        /// Which half of a split spread was showing ("left"/"right"); nil for a whole page, and for
        /// progress saved before halves were kept.
        public var part: String?
        /// Chapters after the one being read, in its own group (`MangaDetails.groupEnds`). Nil where the groups weren't
        /// known, and for progress saved before it was kept: `chapterCount` counts every group.
        public var chaptersLeft: Int?
        public var updated: Date
        public var id: String { comic.identity }
        /// For the cover's corner badge (#10023): the chapter in hand isn't counted, and an unknown or finished list
        /// leaves none.
        public var remainingChapters: Int { max(0, chaptersLeft ?? 0) }
        /// The chapters after `index` in its group; nil when `groupEnds` doesn't reach it.
        public static func chaptersLeft(after index: Int, groupEnds: [Int]) -> Int? {
            guard index >= 0, let end = groupEnds.first(where: { $0 > index }) else { return nil }
            return end - index - 1
        }
        public init(comic: MangaComic, chapterID: String?, chapterTitle: String, chapterIndex: Int, chapterCount: Int, page: Int, pageCount: Int, part: String? = nil, chaptersLeft: Int? = nil, updated: Date = Date()) {
            self.comic = comic; self.chapterID = chapterID; self.chapterTitle = chapterTitle; self.chapterIndex = chapterIndex
            self.chapterCount = chapterCount; self.page = page; self.pageCount = pageCount; self.part = part; self.chaptersLeft = chaptersLeft; self.updated = updated
        }
    }

    public struct Favorite: Codable, Hashable, Sendable, Identifiable {
        public var comic: MangaComic
        public var added: Date
        public var id: String { comic.identity }
        public init(comic: MangaComic, added: Date = Date()) { self.comic = comic; self.added = added }
    }

    /// How Favorites are ordered (#4720), as the novel bookshelf sorts: updates first (the order
    /// the page has always shown, passed in), by title, by when each was added, or by when each
    /// was last read (#6857, as the bookshelf's Recently Read).
    public enum FavoriteSort: String, CaseIterable, Sendable {
        case updates, title, added, recentlyRead
    }
    /// `lastRead`: when each comic was last read, by identity (`Progress.updated`); a favorite
    /// never read, or fallen out of the history, sorts after the read ones, newest added first.
    public static func sorted(_ favorites: [Favorite], by sort: FavoriteSort,
                              lastRead: [String: Date] = [:]) -> [Favorite] {
        switch sort {
        case .updates: favorites
        case .title: favorites.sorted { $0.comic.title.localizedStandardCompare($1.comic.title) == .orderedAscending }
        case .added: favorites.sorted { $0.added > $1.added }
        case .recentlyRead:
            favorites.sorted {
                switch (lastRead[$0.id], lastRead[$1.id]) {
                case let (a?, b?): a != b ? a > b : $0.added > $1.added
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): $0.added > $1.added
                }
            }
        }
    }

    /// A favorite moved to the same comic on another source, as when its source dies: the favorite
    /// keeps its place and the day it was added, and its reading position follows by chapter number
    /// (the new source's chapter at the same index, clamped to its list). Nil — nothing changed —
    /// when the old favorite is gone or the new comic is already a favorite, so a move never merges
    /// two entries or drops one. A position the new comic already has is left as it is, and the old
    /// one stays beside it rather than being overwritten.
    public static func migrated(favorites: [Favorite], history: [Progress], from old: String,
                                to comic: MangaComic, chapters: [MangaChapter],
                                groupEnds: [Int] = []) -> (favorites: [Favorite], history: [Progress])? {
        guard old != comic.identity, favorites.contains(where: { $0.id == old }),
              !favorites.contains(where: { $0.id == comic.identity }) else { return nil }
        let moved = favorites.map { $0.id == old ? Favorite(comic: comic, added: $0.added) : $0 }
        guard !history.contains(where: { $0.id == comic.identity }) else { return (moved, history) }
        let carried = history.map { progress -> Progress in
            guard progress.id == old else { return progress }
            var next = progress
            next.comic = comic
            if !chapters.isEmpty {
                let index = min(max(progress.chapterIndex, 0), chapters.count - 1)
                next.chapterIndex = index
                next.chapterID = chapters[index].id
                next.chapterTitle = chapters[index].title
                next.chapterCount = chapters.count
                next.chaptersLeft = Progress.chaptersLeft(after: index, groupEnds: groupEnds)
            } else {
                next.chapterID = nil
                next.chaptersLeft = nil
            }
            next.part = nil
            return next
        }
        return (moved, carried)
    }

    /// One chapter of a comic kept to come back to (#3721).
    public struct Bookmark: Codable, Hashable, Sendable, Identifiable {
        public var comic: MangaComic
        public var chapterID: String
        public var chapterTitle: String
        /// Where the chapter was in the list, for a source whose chapter IDs changed since.
        public var chapterIndex: Int
        public var added: Date
        public var id: String { comic.identity + "\n" + chapterID }
        public init(comic: MangaComic, chapterID: String, chapterTitle: String, chapterIndex: Int, added: Date = Date()) {
            self.comic = comic; self.chapterID = chapterID; self.chapterTitle = chapterTitle; self.chapterIndex = chapterIndex; self.added = added
        }
    }

    /// Adds `bookmark` first, or takes it away if its chapter was bookmarked. Says whether it is bookmarked now.
    @discardableResult public static func toggle(_ bookmark: Bookmark, in bookmarks: inout [Bookmark]) -> Bool {
        if bookmarks.contains(where: { $0.id == bookmark.id }) { bookmarks.removeAll { $0.id == bookmark.id }; return false }
        bookmarks.insert(bookmark, at: 0)
        return true
    }

    /// The comics with bookmarks, each once with its latest bookmark, the latest first: the Comics page's shelf.
    public static func bookmarkedComics(_ bookmarks: [Bookmark]) -> [Bookmark] {
        var seen = Set<String>()
        return bookmarks.sorted { $0.added > $1.added }.filter { seen.insert($0.comic.identity).inserted }
    }

    /// Chapters the viewer has finished, by comic: read to the end of a chapter, or marked by hand. The progress
    /// only keeps one position, so earlier chapters need a set of their own to show as read.
    public struct ReadChapters: Codable, Equatable, Sendable {
        /// Finished chapter IDs, by comic identity.
        public var read: [String: Set<String>] = [:]
        public init() {}
        public func isRead(_ chapter: String, of comic: String) -> Bool { read[comic]?.contains(chapter) ?? false }
        public mutating func mark(_ chapter: String, of comic: String) { read[comic, default: []].insert(chapter) }
        /// Mark as Read Up to Here (#3720): `chapter` and every chapter before it in `order` (reading order). Says
        /// whether any mark was new.
        @discardableResult public mutating func mark(upTo chapter: String, in order: [String], of comic: String) -> Bool {
            guard let end = order.firstIndex(of: chapter) else { return false }
            let marks = Set(order[...end].filter { !$0.isEmpty })
            let before = read[comic] ?? []
            guard !marks.isSubset(of: before) else { return false }
            read[comic] = before.union(marks)
            return true
        }
        public mutating func unmark(_ chapter: String, of comic: String) {
            read[comic]?.remove(chapter)
            if read[comic]?.isEmpty == true { read[comic] = nil }
        }
        /// Drop a comic's marks, as when it leaves the history. Says whether anything went.
        @discardableResult public mutating func forget(_ comic: String) -> Bool { read.removeValue(forKey: comic) != nil }
        /// Keep only these comics' marks, so the file doesn't outgrow the history. Says whether anything went.
        @discardableResult public mutating func keep(only comics: Set<String>) -> Bool {
            let before = read.count
            read = read.filter { comics.contains($0.key) }
            return read.count != before
        }
    }

    public static func load<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        try? JSONDecoder().decode(type, from: Data(contentsOf: root.appendingPathComponent(name)))
    }
    public static func save<T: Encodable>(_ value: T, as name: String) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: root.appendingPathComponent(name), options: .atomic) }
    }
}

/// Covers and pages: requests the way each source asks (onImageLoad / onThumbnailLoad), its response and
/// unscrambling hooks, then a disk cache, so a chapter opens again at once and pages read offline.
public actor MangaImages {
    public static let shared = MangaImages()
    public enum Kind: Sendable { case page, cover }

    typealias Thumbnail = (url: String, headers: [String: String], needsConfig: Bool)
    private let headers: @Sendable (String, [String]) async -> [String: Thumbnail]
    private let lane: MangaSearchLane

    init(lane: MangaSearchLane = .shared,
         headers: @escaping @Sendable (String, [String]) async -> [String: Thumbnail] = { await MangaRuntime.shared.thumbnailRequests($0, urls: $1) }) {
        self.lane = lane
        self.headers = headers
    }

    private let work = MangaImageWork()
    private var thumbnailRequests: [String: Thumbnail] = [:]
    private var prepareChains: [String: (UUID, Task<Bool, Never>)] = [:]
    /// Batches a list has promised to prepare for a source, so a visible cover can wait for its batch
    /// instead of fetching (and caching a placeholder) before the source rewrites its address.
    private let preparations = MangaCoverPreparations()
    private var thumbnailOrder: [String] = []
    private var thumbnailBytes = 0
    /// Bumped whenever kept cover headers are dropped (another profile opens, a
    /// Komga account changes): a `prepareCovers` still waiting for its answer then
    /// discards it instead of keeping headers asked for under the old profile or
    /// account.
    private(set) var thumbnailGeneration = 0
    /// The reading cache: one file per image, named by its key's hash, indexed by size and last use (`MangaImageIndex`).
    static var folder: URL { URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MangaImages", directoryHint: .isDirectory) }

    private static func name(_ key: String) -> String { PluginChecksum.sha256(Data(key.utf8)) }
    private static func file(_ key: String) -> URL { folder.appendingPathComponent(name(key)) }

    /// A cover's kept request, named by profile as well as source and address: the
    /// headers may carry a profile's own account (a Komga server's), and another
    /// profile asking for the same cover must not be handed them.
    private func thumbnailKey(source: String, url: String) -> String {
        thumbnailKey(source: source, url: url,
                     scope: MangaSources.profileScope(root: MangaSources.shared.root))
    }

    private func thumbnailKey(source: String, url: String, scope: String) -> String {
        scope + "\n" + source + "\n" + url
    }

    /// Drops every kept cover request, and any still being asked for: their headers
    /// may carry the account of the profile or sign-in that asked, which is no
    /// longer the one reading.
    public func forgetThumbnailRequests() {
        thumbnailGeneration += 1
        thumbnailRequests.removeAll()
        thumbnailOrder.removeAll()
        thumbnailBytes = 0
    }

    /// A list is about to show a source's covers and will prepare their headers as one batch: promised
    /// synchronously, before the titles publish, so a cover that appears at once waits for that batch
    /// (see `data`) rather than racing it. The caller finishes the promise when its batch ends, however
    /// it ends, or the covers waiting on it would wait for good.
    public nonisolated func expectCoverPreparation(source: String, urls: [String]) -> UUID { preparations.begin(source, urls: urls) }
    public nonisolated func finishCoverPreparation(source: String, token: UUID) { preparations.finish(source, token) }

    /// Covers on a list: asks the source for their request headers in one call. One prepare per source at a
    /// time: a cover asking for its own URL waits for the batch already running instead of asking the
    /// source twice at once. True when a requested cover now has headers (or another address) to load
    /// with. Cancelling the caller cancels its place in the chain: a search replaced by another does not
    /// leave its batches asking sources nobody is looking at any more.
    @discardableResult
    public func prepareCovers(source: String, urls: [String], generation: Int = 0,
                              width: Int = SearchWidths.width(.javascript)) async -> Bool {
        let previous = prepareChains[source]?.1
        let token = UUID()
        let task = Task {
            _ = await previous?.value
            guard await lane.acquire(generation: generation, width: width) else { return false }
            let prepared = await performPrepareCovers(source: source, urls: urls)
            await lane.release()
            return prepared
        }
        prepareChains[source] = (token, task)
        let useful = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if prepareChains[source]?.0 == token { prepareChains[source] = nil }
        return useful
    }

    private func performPrepareCovers(source: String, urls: [String]) async -> Bool {
        // The profile and generation that asked: if either changes while the source
        // answers, the headers belong to whoever asked before and are discarded,
        // never filed under the profile or account now open.
        let scope = MangaSources.profileScope(root: MangaSources.shared.root)
        let generation = thumbnailGeneration
        var seen = Set<String>()
        let missing = urls.filter { !$0.isEmpty && thumbnailRequests[thumbnailKey(source: source, url: $0, scope: scope)] == nil && seen.insert($0).inserted }
        if !missing.isEmpty, !Task.isCancelled {
            let answers = await headers(source, missing)
            guard !Task.isCancelled, generation == thumbnailGeneration,
                  scope == MangaSources.profileScope(root: MangaSources.shared.root) else { return false }
            // Only a cover the source answered for is remembered, an answered "no headers needed"
            // included. One it did not answer for (the ask failed, or was cancelled) stays unknown, so
            // the next list asks again instead of trusting an empty success for good.
            for url in missing {
                guard let value = answers[url], URL(string: value.url) != nil else { continue }
                let key = thumbnailKey(source: source, url: url, scope: scope)
                if let previous = thumbnailRequests.removeValue(forKey: key) {
                    thumbnailBytes -= Self.thumbnailCost(key, previous)
                    thumbnailOrder.removeAll { $0 == key }
                }
                let cost = Self.thumbnailCost(key, value)
                guard cost <= 2 << 20 else { continue }
                while thumbnailOrder.count >= 512 || thumbnailBytes > (2 << 20) - cost {
                    guard !thumbnailOrder.isEmpty else { break }
                    let oldest = thumbnailOrder.removeFirst()
                    if let removed = thumbnailRequests.removeValue(forKey: oldest) { thumbnailBytes -= Self.thumbnailCost(oldest, removed) }
                }
                thumbnailRequests[key] = value; thumbnailOrder.append(key); thumbnailBytes += cost
            }
        }
        return urls.contains { url in
            guard let thumbnail = thumbnailRequests[thumbnailKey(source: source, url: url, scope: scope)] else { return false }
            return !thumbnail.headers.isEmpty || thumbnail.url != url || thumbnail.needsConfig
        }
    }

    private static func thumbnailCost(_ key: String, _ value: Thumbnail) -> Int {
        value.headers.reduce(key.utf8.count + value.url.utf8.count + 128) { $0 + $1.key.utf8.count + $1.value.utf8.count + 64 }
    }

    public func cached(source: String, url: String) -> Data? {
        if let saved = Self.saved(source: source, url: url, kind: .cover, comic: nil, chapter: nil) { return saved }
        let request = MangaImageRequest(source: source, url: url, page: false, comic: nil, chapter: nil)
        return Self.cachedData(request)
    }

    /// A page of a chapter cached for reading offline (#3700), or a cached comic's cover: read from its file before the
    /// reading cache or the source.
    private static func saved(source: String, url: String, kind: Kind, comic: String?, chapter: String?) -> Data? {
        let index = ComicDownloadIndex.shared
        let file = kind == .page ? comic.flatMap { index.file(comic: MangaComic.identity(source: source, id: $0), chapter: chapter, url: url) }
            : index.cover(source: source, url: url)
        return file.flatMap { try? Data(contentsOf: $0) }
    }

    private static func cachedData(_ request: MangaImageRequest) -> Data? {
        let name = Self.name(request.key), path = folder.appendingPathComponent(name)
        guard let size = try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= request.maximumBytes,
              let data = try? Data(contentsOf: path) else { return nil }
        // Read again: the trim keeps it longer.
        MangaImageIndex.shared.used(name, bytes: size)
        return data
    }

    /// `keeps` false: not written to the reading cache (a page fetched to be cached for offline reading is kept there).
    /// A visible cover's first uncached request waits for its source's header
    /// preparation — the batch its list promised, or its own ask when no list did (favorites, history) —
    /// so it is never fetched, and never cached as a placeholder, before the source rewrites its address.
    /// A cover already cached, on disk or from a download, never waits.
    public func data(source: String, url: String, kind: Kind, comic: String? = nil, chapter: String? = nil, keeps: Bool = true) async throws -> Data {
        try Task.checkCancellation()
        if let saved = Self.saved(source: source, url: url, kind: kind, comic: comic, chapter: chapter) { return saved }
        let request = MangaImageRequest(source: source, url: url, page: kind == .page, comic: comic, chapter: chapter,
                                        extensionPage: kind == .page && MangaSources.shared.installed(source)?.isTachiyomi == true)
        // A comic of Cloud Files reads its pages from the archive or folder, and keeps them here unless they are on
        // this device already.
        if ComicFiles.handles(source) || MangaSources.shared.installed(source)?.isFile == true, ComicFiles.isLocal(url) {
            return try await work.data(key: request.key, page: request.page) { try await ComicFiles.data(url) }
        }
        if let cached = Self.cachedData(request) { try Task.checkCancellation(); return cached }
        var thumbnail: Thumbnail?
        if kind == .cover, !ComicFiles.handles(source) {
            thumbnail = try await coverRequest(source: source, url: url)
        }
        do {
            return try await fetch(request, source: source, url: url, kind: kind, comic: comic, chapter: chapter, keeps: keeps, thumbnail: thumbnail)
        } catch {
            // A page that didn't come is in the diagnostic log, by host and status (#5308).
            if kind == .page { MangaImageFailures.shared.fetchFailed(source: source, url: url, error: error) }
            throw error
        }
    }

    /// A failed rewrite must never fetch a placeholder into either cover cache.
    func coverRequest(source: String, url: String) async throws -> Thumbnail {
        let key = thumbnailKey(source: source, url: url)
        if let thumbnail = thumbnailRequests[key] { return thumbnail }
        let promised = await preparations.wait(source, url: url)
        try Task.checkCancellation()
        if !promised { await prepareCovers(source: source, urls: [url]) }
        try Task.checkCancellation()
        guard let thumbnail = thumbnailRequests[key] else { throw URLError(.badServerResponse) }
        return thumbnail
    }

    private func fetch(_ request: MangaImageRequest, source: String, url: String, kind: Kind, comic: String?, chapter: String?, keeps: Bool,
                       thumbnail: Thumbnail?) async throws -> Data {
        try await work.data(key: request.key, page: request.page) {
            let file = Self.file(request.key)
            if let data = Self.cachedData(request) { return data }
            let data = ComicFiles.handles(source) || MangaSources.shared.installed(source)?.isFile == true ? try await ComicFiles.data(url)
                : try await Self.download(source: source, url: url, kind: kind, comic: comic, chapter: chapter,
                                          thumbnail: thumbnail, maximumBytes: request.maximumBytes)
            try Task.checkCancellation()
            if keeps {
                try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
                if (try? data.write(to: file, options: .atomic)) != nil { MangaImageIndex.shared.stored(Self.name(request.key), bytes: data.count) }
            }
            return data
        }
    }

    private static func download(source: String, url: String, kind: Kind, comic: String?, chapter: String?,
                                 thumbnail: Thumbnail?, maximumBytes: Int) async throws -> Data {
        let runtime = MangaRuntime.shared
        // Only a page asks the source how to load it: a cover never needs its runtime started,
        // unless its onThumbnailLoad config carries callbacks (below).
        let info = kind == .page ? try? await runtime.info(source) : nil
        var config: MangaRuntime.ImageConfig?
        var request: MangaHTTP.Request
        if kind == .page, info?.hasImageConfig == true {
            config = try await runtime.imageConfig(source, kind: "image", url: url, comic: comic, chapter: chapter)
            request = config!.request
        } else if kind == .cover, thumbnail?.needsConfig == true {
            // The prepared address and headers are not the whole config: onResponse may decrypt
            // the bytes, modifyImage unscramble them, onLoadFailed retry elsewhere. Ask again and
            // run it whole, exactly as a page does, instead of fetching the raw bytes and
            // silently leaving the cover blank. A cover without callbacks keeps the fast path.
            config = try await runtime.imageConfig(source, kind: "thumbnail", url: url, comic: nil, chapter: nil)
            request = config!.request
        } else if let thumbnail, let target = URL(string: thumbnail.url) {
            request = MangaHTTP.Request(url: target, headers: thumbnail.headers)
        } else {
            guard let target = URL(string: url) ?? url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else {
                throw TVError.unsupported(L10n.text("The page address is invalid."))
            }
            // A Python spider's page loads with the header its `playerContent` answer
            // carried for this image; a cover, and every other source's page, as before.
            let headers = kind == .page && MangaSources.shared.installed(source)?.isPython == true
                ? ComicPythonSource.headers(forPage: url) : [:]
            request = MangaHTTP.Request(url: target, headers: headers)
        }
        // A Komga cover or page loads with its server account alone: no cookies
        // from the sources' jar are sent, and none the server sets are kept there.
        if MangaSources.shared.installed(source)?.isKomga == true {
            request.isolatedCookies = true
            for key in request.headers.keys where key.lowercased() == "cookie" {
                request.headers.removeValue(forKey: key)
            }
        }
        defer { if let config { Task { await runtime.release(source, config: config.id) } } }
        // One attempt whole: the fetch, then the config's onResponse/modifyImage, then
        // the is-it-a-picture check. A challenge page answered 200 fails only that last
        // check, after decryption had its chance, so the retry decision waits for it.
        func attempt(_ config: MangaRuntime.ImageConfig?, _ request: MangaHTTP.Request) async throws -> Data {
            var (data, response) = try await MangaHTTP.data(request, maximumBytes: maximumBytes)
            guard (200..<300).contains(response.statusCode) else { throw TVError.http(response.statusCode) }
            try Task.checkCancellation()
            if let config, config.onResponse { data = try await runtime.transformResponse(source, config: config.id, data: data) }
            if let address = config?.extensionPage {
                data = try await TachiyomiPage.handled(data, key: source, url: address, type: response.value(forHTTPHeaderField: "Content-Type"))
            }
            guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            try Task.checkCancellation()
            if let config, config.modifyImage, let image = Self.decode(data) {
                let modified = try await runtime.modify(source, config: config.id, image: image)
                if let encoded = Self.encode(modified) { data = encoded }
            }
            guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            try Task.checkCancellation()
            guard CGImageSourceCreateWithData(data as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else {
                throw MangaNotAnImage()
            }
            return data
        }
        do {
            return try await attempt(config, request)
        } catch {
            // #8812 asked onLoadFailed only for a non-2xx answer. A DNS or timeout
            // failure throws before any status exists, and a 200 challenge page throws
            // MangaNotAnImage above; both are the load failing, so both ask — once.
            // The retry config takes over whole, its request (method and body included)
            // and its onResponse/modifyImage, not the failed config's flags, and no
            // header of the failed request is carried to the retry's address. Its own
            // failure propagates: never a second ask, so a config that always answers
            // another config cannot loop. Cancellation and the size bound are not
            // load failures to retry past.
            guard Self.retryable(error), let failed = config, failed.onLoadFailed,
                  var retry = await runtime.retryConfig(source, config: failed.id) else { throw error }
            retry.request.isolatedCookies = request.isolatedCookies
            config = retry
            return try await attempt(retry, retry.request)
        }
    }

    /// The load failures `onLoadFailed` is asked about: a refusal status, bytes that
    /// are not a picture, and the network never answering at all.
    static func retryable(_ error: Error) -> Bool {
        if error is MangaNotAnImage { return true }
        if case TVError.http(_) = error { return true }
        guard let problem = error as? URLError else { return false }
        return [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost,
                .notConnectedToInternet, .timedOut, .secureConnectionFailed, .badServerResponse].contains(problem.code)
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func encode(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Least recently read files first until the cache is under its limit (`MangaImageIndex`).
    nonisolated static func trim() { MangaImageIndex.shared.trim() }

    /// Every file of the reading cache, and its index (Clear local cache, #4985).
    public nonisolated static func clearCache() { MangaImageIndex.shared.clear() }
    public nonisolated static func cacheSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// The image scaled to `width` pixels wide (never up), for display; tall strips keep their full length.
    public nonisolated static func bitmap(_ data: Data, width: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let longest = max(pixelWidth, pixelHeight)
        let scale = pixelWidth > 0 ? min(1, Double(width) / pixelWidth) : 1
        let maximum = longest > 0 ? max(64, longest * scale) : Double(width) * 3
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maximum, 16000),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

/// The cover-header batches lists have promised, by source: a visible cover waits here for its list's
/// batch before its first uncached request. Synchronous to promise and to finish, because the promise
/// must be in place before the titles publish and the covers appear; only the waiting is async.
private final class MangaCoverPreparations: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [String: [UUID: Set<String>]] = [:]
    private var waiters: [String: [UUID: (url: String, continuation: CheckedContinuation<Bool, Never>)]] = [:]

    func begin(_ source: String, urls: [String]) -> UUID {
        let token = UUID()
        lock.lock(); pending[source, default: [:]][token] = Set(urls); lock.unlock()
        return token
    }

    func finish(_ source: String, _ token: UUID) {
        lock.lock()
        pending[source]?.removeValue(forKey: token)
        if pending[source]?.isEmpty != false { pending[source] = nil }
        let promised = Set((pending[source] ?? [:]).values.flatMap { $0 })
        var resumed: [CheckedContinuation<Bool, Never>] = []
        for (id, waiter) in waiters[source] ?? [:] where !promised.contains(waiter.url) {
            waiters[source]?.removeValue(forKey: id)
            resumed.append(waiter.continuation)
        }
        if waiters[source]?.isEmpty != false { waiters[source] = nil }
        lock.unlock()
        for waiter in resumed { waiter.resume(returning: true) }
    }

    /// True when a batch covering this cover was promised (and has now ended, however it ended); false
    /// when none was, so the cover asks for its own headers instead. A cancelled waiter stops waiting:
    /// the cover it belonged to is gone, and its caller checks cancellation next.
    func wait(_ source: String, url: String) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.lock()
                let promised = (pending[source] ?? [:]).values.contains { $0.contains(url) }
                if !promised {
                    lock.unlock(); continuation.resume(returning: false)
                } else if Task.isCancelled {
                    lock.unlock(); continuation.resume(returning: true)
                } else {
                    waiters[source, default: [:]][id] = (url, continuation); lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let waiter = waiters[source]?.removeValue(forKey: id)
            lock.unlock()
            waiter?.continuation.resume(returning: true)
        }
    }
}

/// The all-sources comic search's width, shared by every generation of it. A new word used to either run
/// beside the old word's full lane (twice the runtimes the width exists to bound, #8116) or wait for the
/// slowest old source to drain; instead both generations queue here for the same places, the latest
/// generation first, so each place an old source frees serves the new word at once. Cancelling while
/// queued removes the ask before it starts; an ask already running keeps its place until it answers or
/// honours cancellation, which is what bounds the total.
public actor MangaSearchLane {
    public static let shared = MangaSearchLane()

    private struct Waiter {
        let id: UUID
        let generation: Int
        let continuation: CheckedContinuation<Bool, Never>
    }
    private var capacity = 1
    private var highestGeneration = Int.min
    private var running = 0
    private var waiters: [Waiter] = []
    var waiting: Int { waiters.count }

    /// Takes a place, waiting behind any newer generation already queued. False when cancelled while
    /// waiting (or before starting), in which case no place was taken and none is owed back.
    public func acquire(generation: Int, width: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        // The latest generation's width is the lane's: an older ask arriving late must not widen or
        // narrow the lane back to the setting its own search started under. An idle lane forgets the
        // count, so a fresh page (its generation starts over) still picks up a changed width setting.
        if running == 0, waiters.isEmpty { highestGeneration = Int.min }
        if generation >= highestGeneration {
            highestGeneration = generation
            capacity = max(1, width)
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiters.append(Waiter(id: id, generation: generation, continuation: continuation))
                promote()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    public func release() {
        running -= 1
        promote()
    }

    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
        promote()
    }

    /// Fills every free place from the queue, latest generation first and first-come within it.
    private func promote() {
        while running < capacity, !waiters.isEmpty {
            var index = 0
            for candidate in waiters.indices where waiters[candidate].generation > waiters[index].generation {
                index = candidate
            }
            let waiter = waiters.remove(at: index)
            running += 1
            waiter.continuation.resume(returning: true)
        }
    }
}

/// Keep a whole Explore page or none of it. A cursor only makes sense alongside the
/// grid and shelves it came with. The most recent request owns each page until it ends.
@MainActor @Observable
public final class MangaGridKept {
    public static let shared = MangaGridKept()
    public struct State {
        public let comics: [MangaComic]
        public let next: MangaCursor?
        public let finished: Bool
        public let shelves: [MangaShelf]
        fileprivate var storedAt = Date()
        fileprivate var items: Int { comics.count + shelves.reduce(0) { $0 + $1.comics.count } }

        public init(comics: [MangaComic] = [], next: MangaCursor? = nil, finished: Bool = true, shelves: [MangaShelf]) {
            self.comics = comics
            self.next = next
            self.finished = finished
            self.shelves = shelves
        }
    }

    private static let itemBudget = 2_000
    private static let entryBudget = 24
    private static let ttl: TimeInterval = 10 * 60
    private var entries: [String: State] = [:]
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var latest: [String: UUID] = [:]
    private var generations: [String: Int] = [:]
    public private(set) var profileGeneration = 0

    public func generation(_ source: String) -> Int { generations[source, default: 0] }

    public func invalidate(_ source: String) {
        generations[source, default: 0] += 1
        for id in order where id.hasPrefix(source + "|") { drop(id) }
        latest = latest.filter { !$0.key.hasPrefix(source + "|") }
    }

    public func invalidate() {
        profileGeneration += 1
        entries.removeAll()
        order.removeAll()
        latest.removeAll()
    }

    public func begin(_ id: String, request: UUID) { latest[id] = request }
    public func current(_ id: String, request: UUID) -> Bool { latest[id] == request }
    public func end(_ id: String, request: UUID) {
        if current(id, request: request) { latest[id] = nil }
    }

    public func state(for id: String) -> State? {
        guard let state = entries[id], !expired(state) else { return nil }
        return state
    }

    private func expired(_ entry: State) -> Bool { Date().timeIntervalSince(entry.storedAt) >= Self.ttl }

    private func drop(_ id: String) {
        entries[id] = nil
        order.removeAll { $0 == id }
    }

    public func keep(_ entry: State, for id: String, request: UUID) {
        guard current(id, request: request) else { return }
        guard !Self.carriesProxy(entry.comics), !Self.carriesProxy(entry.next),
              !entry.shelves.contains(where: Self.carriesProxy) else { drop(id); return }
        // Over the whole budget on its own: not retained, rather than evicting everything
        // else for one page (the page on screen keeps its own state either way).
        guard entry.items <= Self.itemBudget else { drop(id); return }
        var entry = entry
        entry.storedAt = Date()
        entries[id] = entry
        order.removeAll { $0 == id }
        order.append(id)
        // Prune expired, then evict whole entries oldest first until both budgets hold.
        for key in order where entries[key].map(expired) == true { drop(key) }
        while order.count > Self.entryBudget || order.reduce(0, { $0 + (entries[$1]?.items ?? 0) }) > Self.itemBudget {
            drop(order[0])
        }
    }

    /// A loopback proxy address in a comic's id or cover, or in the cursor that pages on.
    private static func carriesProxy(_ shelf: MangaShelf) -> Bool {
        if carriesProxy(shelf.comics) { return true }
        switch shelf.viewMore {
        case .category(let name, let param): return carriesProxy(name) || carriesProxy(param ?? "")
        case .search(let keyword): return carriesProxy(keyword)
        case nil: return false
        }
    }
    private static func carriesProxy(_ comics: [MangaComic]) -> Bool {
        comics.contains { carriesProxy($0.id) || carriesProxy($0.cover) }
    }
    private static func carriesProxy(_ cursor: MangaCursor?) -> Bool {
        if case .token(let token) = cursor { return carriesProxy(token) }
        return false
    }
    private static func carriesProxy(_ url: String) -> Bool {
        url.contains("/py-proxy") || url.contains("://127.0.0.1") || url.contains("://localhost") || url.contains("://[::1]")
    }
}

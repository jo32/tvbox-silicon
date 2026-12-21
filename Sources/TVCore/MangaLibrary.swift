import Foundation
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
        public var updated: Date
        public var id: String { comic.identity }
        public init(comic: MangaComic, chapterID: String?, chapterTitle: String, chapterIndex: Int, chapterCount: Int, page: Int, pageCount: Int, part: String? = nil, updated: Date = Date()) {
            self.comic = comic; self.chapterID = chapterID; self.chapterTitle = chapterTitle; self.chapterIndex = chapterIndex
            self.chapterCount = chapterCount; self.page = page; self.pageCount = pageCount; self.part = part; self.updated = updated
        }
    }

    public struct Favorite: Codable, Hashable, Sendable, Identifiable {
        public var comic: MangaComic
        public var added: Date
        public var id: String { comic.identity }
        public init(comic: MangaComic, added: Date = Date()) { self.comic = comic; self.added = added }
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

    private let work = MangaImageWork()
    private var thumbnailRequests: [String: (url: String, headers: [String: String])] = [:]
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

    /// Covers on a list: asks the source for their request headers in one call.
    public func prepareCovers(source: String, urls: [String]) async {
        // The profile and generation that asked: if either changes while the source
        // answers, the headers belong to whoever asked before and are discarded,
        // never filed under the profile or account now open.
        let scope = MangaSources.profileScope(root: MangaSources.shared.root)
        let generation = thumbnailGeneration
        let missing = urls.filter { thumbnailRequests[thumbnailKey(source: source, url: $0, scope: scope)] == nil && !$0.isEmpty }
        guard !missing.isEmpty else { return }
        let answers = await MangaRuntime.shared.thumbnailRequests(source, urls: missing)
        guard generation == thumbnailGeneration,
              scope == MangaSources.profileScope(root: MangaSources.shared.root) else { return }
        for url in missing {
            let key = thumbnailKey(source: source, url: url, scope: scope), value = answers[url] ?? (url, [:])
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

    private static func thumbnailCost(_ key: String, _ value: (url: String, headers: [String: String])) -> Int {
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
    public func data(source: String, url: String, kind: Kind, comic: String? = nil, chapter: String? = nil, keeps: Bool = true) async throws -> Data {
        try Task.checkCancellation()
        if let saved = Self.saved(source: source, url: url, kind: kind, comic: comic, chapter: chapter) { return saved }
        let request = MangaImageRequest(source: source, url: url, page: kind == .page, comic: comic, chapter: chapter)
        // A comic of Cloud Files reads its pages from the archive or folder, and keeps them here unless they are on
        // this device already.
        if ComicFiles.handles(source), ComicFiles.isLocal(url) {
            return try await work.data(key: request.key, page: request.page) { try await ComicFiles.data(url) }
        }
        if let cached = Self.cachedData(request) { try Task.checkCancellation(); return cached }
        let thumbnail = kind == .cover ? thumbnailRequests[thumbnailKey(source: source, url: url)] : nil
        do {
            return try await fetch(request, source: source, url: url, kind: kind, comic: comic, chapter: chapter, keeps: keeps, thumbnail: thumbnail)
        } catch {
            // A page that didn't come is in the diagnostic log, by host and status (#5308).
            if kind == .page { MangaImageFailures.shared.fetchFailed(source: source, url: url, error: error) }
            throw error
        }
    }

    private func fetch(_ request: MangaImageRequest, source: String, url: String, kind: Kind, comic: String?, chapter: String?, keeps: Bool,
                       thumbnail: (url: String, headers: [String: String])?) async throws -> Data {
        try await work.data(key: request.key, page: request.page) {
            let file = Self.file(request.key)
            if let data = Self.cachedData(request) { return data }
            let data = ComicFiles.handles(source) ? try await ComicFiles.data(url)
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
                                 thumbnail: (url: String, headers: [String: String])?, maximumBytes: Int) async throws -> Data {
        let runtime = MangaRuntime.shared
        // Only a page asks the source how to load it: a cover never needs its runtime started.
        let info = kind == .page ? try? await runtime.info(source) : nil
        var config: MangaRuntime.ImageConfig?
        var request: MangaHTTP.Request
        if kind == .page, info?.hasImageConfig == true {
            config = try await runtime.imageConfig(source, kind: "image", url: url, comic: comic, chapter: chapter)
            request = config!.request
        } else if let thumbnail, let target = URL(string: thumbnail.url) {
            request = MangaHTTP.Request(url: target, headers: thumbnail.headers)
        } else {
            guard let target = URL(string: url) ?? url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) else {
                throw TVError.unsupported(L10n.text("The page address is invalid."))
            }
            request = MangaHTTP.Request(url: target)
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
        var (data, response) = try await MangaHTTP.data(request, maximumBytes: maximumBytes)
        if !(200..<300).contains(response.statusCode), let config, config.onLoadFailed, let retry = await runtime.retryRequest(source, config: config.id) {
            (data, response) = try await MangaHTTP.data(retry, maximumBytes: maximumBytes)
        }
        guard (200..<300).contains(response.statusCode) else { throw TVError.http(response.statusCode) }
        try Task.checkCancellation()
        if let config, config.onResponse { data = try await runtime.transformResponse(source, config: config.id, data: data) }
        guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
        try Task.checkCancellation()
        if let config, config.modifyImage, let image = decode(data) {
            let modified = try await runtime.modify(source, config: config.id, image: image)
            if let encoded = encode(modified) { data = encoded }
        }
        guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
        try Task.checkCancellation()
        guard CGImageSourceCreateWithData(data as CFData, nil).map({ CGImageSourceGetCount($0) > 0 }) == true else {
            throw MangaNotAnImage()
        }
        return data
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

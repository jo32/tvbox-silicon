import CoreGraphics
import Foundation

/// A badge pack: image badges over the seek bar in place of the plain tags, as UZN and Rex show them. A pack is a
/// JSON file of `groups` and `filters`; each filter is a regular expression and a picture, and a video gets the
/// picture of every filter its names and tags match ("2160p", "DV", "Atmos", a source's name). Its address is kept
/// in user defaults; empty shows the plain tags.
public struct BadgePack: Sendable {
    public struct Badge: Hashable, Sendable {
        public let id: String
        public let name: String
        public let image: URL
    }

    public static let addressKey = "player.tags.badgePack"
    /// The pack used until one is chosen; an empty address turns packs off. Its file and pictures come through the
    /// metadata relay (MetadataProxy), as its host doesn't load on networks in China.
    public static let defaultAddress = "https://streambridge-studio-markers.vercel.app/badges-noframe.json"
    /// More than this crowds the seek bar; the pack's first ones win.
    public static let limit = 8

    private struct Filter: @unchecked Sendable {  // NSRegularExpression is immutable and safe across threads
        let badge: Badge
        let pattern: NSRegularExpression
    }
    private let filters: [Filter]

    public var count: Int { filters.count }

    /// Every picture of the pack, once each, in the pack's order.
    var pictures: [URL] {
        var seen = Set<URL>()
        return filters.map(\.badge.image).filter { seen.insert($0).inserted }
    }

    /// Reads a pack: its enabled filters with a picture, in the order of their groups, then of the file. A filter
    /// whose expression doesn't compile is left out.
    public init(data: Data) throws {
        struct File: Decodable {
            struct Group: Decodable { let id: String }
            struct Filter: Decodable {
                let id: String?
                let name: String?
                let pattern: String?
                let imageURL: String?
                let groupId: String?
                let isEnabled: Enabled?
            }
            /// `true`, or "True" as some packs write it.
            struct Enabled: Decodable {
                let on: Bool
                init(from decoder: Decoder) throws {
                    let value = try decoder.singleValueContainer()
                    if let flag = try? value.decode(Bool.self) { on = flag } else { on = (try? value.decode(String.self))?.lowercased() != "false" }
                }
            }
            let groups: [Group]?
            let filters: [Filter]
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        let order = Dictionary((file.groups ?? []).enumerated().map { ($1.id, $0) }) { first, _ in first }
        let sorted = file.filters.enumerated().sorted { a, b in
            let ga = a.element.groupId.flatMap { order[$0] } ?? Int.max, gb = b.element.groupId.flatMap { order[$0] } ?? Int.max
            return ga != gb ? ga < gb : a.offset < b.offset
        }
        // SVG pictures are left out: Image I/O can't decode them, so their badges drew as empty slots in place of the
        // tags, and a pack of SVGs alone left the bar blank (#6250). With none left, the pack isn't read and the plain
        // tags show.
        filters = sorted.compactMap { _, filter in
            guard filter.isEnabled?.on ?? true, let source = filter.pattern, !source.isEmpty,
                  let address = filter.imageURL, let image = URL(string: address), image.scheme?.hasPrefix("http") == true,
                  image.pathExtension.lowercased() != "svg",
                  let pattern = try? NSRegularExpression(pattern: source) else { return nil }
            return Filter(badge: Badge(id: filter.id ?? address, name: filter.name ?? "", image: image), pattern: pattern)
        }
    }

    /// The badges for a video described by `text`: its names and the player's tags (`text(episode:...)`).
    /// `picture` without its transparent margins, so badges drawn at one height show their pictures at one height:
    /// packs pad their pictures unevenly (streambridge's 96-pixel pictures fill 51% to 85% of their height).
    public static func ink(_ picture: CGImage) -> CGImage {
        let width = picture.width, height = picture.height
        guard let pixels = pixels(picture) else { return picture }
        // Faint pixels (a soft glow's edge) don't count; rows run from the top, as `cropping(to:)` measures.
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where pixels[(row + x) * 4 + 3] > 24 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top, right - left + 1 < width || bottom - top + 1 < height else { return picture }
        return picture.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) ?? picture
    }

    /// How far a trimmed picture's thin tips reach above and below the band that gives it its height, as shares of
    /// that band: its outer rows under 6% as wide as its widest row, such as the points of HDR10's star or the
    /// descenders of "Hulu Japan". Drawn with that band at the row's height, such a badge looks as tall as the others,
    /// its tips standing into the tile's padding; drawn whole, its letters were a sixth shorter. None when a tip would
    /// reach further than `limit`: it would leave the tile.
    public static func tips(_ picture: CGImage, limit: Double) -> (top: Double, bottom: Double) {
        let width = picture.width, height = picture.height
        guard let pixels = pixels(picture) else { return (0, 0) }
        let rows = (0..<height).map { y in (0..<width).count { x in pixels[(y * width + x) * 4 + 3] > 24 } }
        guard let widest = rows.max(), widest > 0, let first = rows.firstIndex(where: { $0 > 0 }),
              let last = rows.lastIndex(where: { $0 > 0 }) else { return (0, 0) }
        let thin = Double(widest) * 0.06
        var top = first, bottom = last
        while top < bottom, Double(rows[top]) < thin { top += 1 }
        while bottom > top, Double(rows[bottom]) < thin { bottom -= 1 }
        let band = Double(bottom - top + 1)
        let above = Double(top - first) / band, below = Double(last - bottom) / band
        return above <= limit && below <= limit ? (above, below) : (0, 0)
    }

    /// `picture` drawn as premultiplied RGBA, rows from the top; nil when it is empty, too big, or can't be drawn.
    private static func pixels(_ picture: CGImage) -> [UInt8]? {
        let width = picture.width, height = picture.height
        guard width > 0, height > 0, width * height <= 4_000_000 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    public func badges(for text: String) -> [Badge] {
        guard !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var found: [Badge] = []
        var images = Set<URL>()
        for filter in filters where filter.pattern.firstMatch(in: text, range: range) != nil {
            guard images.insert(filter.badge.image).inserted else { continue }
            found.append(filter.badge)
            if found.count == Self.limit { break }
        }
        return found
    }

    /// What a pack's filters are matched against: the episode's name, its line's name, the file's name and the
    /// player's own tags ("H265", "4K", "24FPS") with the sound's format ("E-AC-3 5.1"), written as one release name
    /// ("03.4K.mp4.HW.HDR10.H265"): packs write their patterns for file names, so `^(?!.*1080p).*?2160p` doesn't look
    /// past a line break, and HDR10 has to follow a dot, a dash or a bracket.
    public static func text(episode: String?, line: String?, address: URL?, tags: [String], sound: String?) -> String {
        var file = address?.lastPathComponent ?? ""
        if file == "/" { file = "" }
        return ([episode, line, file] + tags.map(Optional.some) + [sound])
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: ".")
    }
}

/// Badge packs saved under Caches, by address: fetched once a run (at launch, and when Settings changes the address)
/// and read back from the saved copy for each match. Only the badges found are kept in memory, not the pack: its
/// compiled expressions take about 13 MB for one of 700 badges, and reading it back takes a few tens of milliseconds.
public actor BadgePacks {
    public static let shared = BadgePacks()
    private var fetching: [URL: Task<Bool, Never>] = [:]
    /// Packs this run has tried to fetch: matches read the saved copy, not the network again.
    private var tried: Set<URL> = []
    /// The badges found for a pack's address and a video's text, the last `kept`.
    private var found: [String: [BadgePack.Badge]] = [:]
    private var order: [String] = []
    private let kept = 32

    /// The address in Settings, or nil when packs are off.
    public static var address: URL? {
        let text = (UserDefaults.standard.string(forKey: BadgePack.addressKey) ?? BadgePack.defaultAddress)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    /// At launch: fetches and saves the pack in Settings, off the main thread, so the player finds it ready.
    public static func refreshAtLaunch() {
        // Only the badges look shows a pack (#6001); the address is kept for the other looks, not fetched.
        guard PlaybackTagStyle.load().look == .badges, let address else { return }
        Task.detached(priority: .utility) { await shared.refresh(address) }
    }

    /// Fetches the pack at `address` (through the metadata relay for the hosts it relays) and saves it when it is a
    /// pack. True when it saved one; when it fails, the copy saved before stays.
    @discardableResult public func refresh(_ address: URL) async -> Bool {
        if let task = fetching[address] { return await task.value }
        tried.insert(address)
        let task = Task.detached(priority: .utility) { () -> Bool in
            guard let data = await BadgeDownload.data(address),
                  let pack = try? BadgePack(data: data), pack.count > 0 else { return false }
            let saved = BadgePacks.file(for: address)
            try? FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
            BadgePackDownloads.update(address, data: data)
            return (try? data.write(to: saved, options: .atomic)) != nil
        }
        fetching[address] = task
        let saved = await task.value
        fetching[address] = nil
        if saved {
            let prefix = address.absoluteString + "\n"
            order.removeAll { $0.hasPrefix(prefix) }
            found = found.filter { !$0.key.hasPrefix(prefix) }
        }
        return saved
    }

    /// The saved pack at `address`, fetched first when this run hasn't tried; nil when there is none or it isn't a
    /// pack. Not kept: it is for one use.
    public func pack(_ address: URL) async -> BadgePack? {
        if !tried.contains(address) { await refresh(address) }
        return await saved(address)
    }

    /// The pack saved at `address`, without fetching: nil when none is saved or it isn't a pack. For showing what
    /// is already here while a refresh runs (#8073).
    public func saved(_ address: URL) async -> BadgePack? {
        let file = Self.file(for: address)
        return await Task.detached(priority: .utility) {
            // A downloaded pack outlives the cache (#6240).
            ((try? Data(contentsOf: file)) ?? BadgePackDownloads.packData(address)).flatMap { try? BadgePack(data: $0) }
        }.value
    }

    /// The badges of the pack at `address` for `text` (`BadgePack.text`); nil when there is no pack.
    public func badges(_ address: URL, for text: String) async -> [BadgePack.Badge]? {
        let key = address.absoluteString + "\n" + text
        if let badges = found[key] { return badges }
        guard let pack = await pack(address) else { return nil }
        let badges = await Task.detached(priority: .utility) { pack.badges(for: text) }.value
        if found.updateValue(badges, forKey: key) == nil {
            order.append(key)
            if order.count > kept { found.removeValue(forKey: order.removeFirst()) }
        }
        return badges
    }

    static func file(for address: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let name = address.absoluteString.unicodeScalars.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1.value)) &* 1_099_511_628_211 }
        return caches.appendingPathComponent("BadgePacks", isDirectory: true).appendingPathComponent(String(name, radix: 16) + ".json")
    }
}

/// A pack or one of its pictures from the metadata relay, and from its own host once the relay fails, refuses or takes
/// too long, as covers load (`MetadataProxy.first`). A relay that stalled held each picture back for its whole 20 s, and
/// one that refused left it out for good: the row stayed on the plain tags however often it was refreshed (#10219).
enum BadgeDownload {
    private static let pace = MetadataProxy.Pace()

    static func data(_ url: URL, session: URLSession = .shared) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let direct = request, relayed = MetadataProxy.route(request)
        guard relayed.url != direct.url else { return try? await load(direct, session: session, relay: false) }
        return try? await MetadataProxy.first(pace: pace) { try await load(relayed, session: session, relay: true) }
            host: { try await load(direct, session: session, relay: false) }
    }

    private static func load(_ request: URLRequest, session: URLSession, relay: Bool) async throws -> Data {
        let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 32_000_000)
        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode), !relay || http.value(forHTTPHeaderField: MetadataProxy.mark) != nil
            else { throw URLError(.badServerResponse) }
        }
        return data
    }
}

/// Badge pictures saved under Caches, by their exact address (#10032, #8079). The pack itself was already saved,
/// but its pictures lived only in memory caches shared with artwork: every launch downloaded them again, and they
/// arrived one by one over the seek bar, changing the row's width as each landed. A saved picture is read back
/// first; Refresh Badge Pack forgets it (`forget`), so a changed picture is fetched again. The store is bounded:
/// pictures over `largest` are shown but not saved, and only the `kept` most recently used stay.
public enum BadgePictures {
    static let kept = 256
    static let largest = 2 * 1024 * 1024

    private static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BadgePacks", isDirectory: true)
            .appendingPathComponent("pictures", isDirectory: true)
    }

    /// The picture at `url`: the saved copy when there is one, else fetched through the metadata relay (as the
    /// pack is) and saved for the next launch. Nil when it doesn't load.
    public static func data(for url: URL) async -> Data? {
        if let kept = BadgePackDownloads.picture(url) { return kept }
        return await data(for: url, in: directory)
    }

    /// Drops the saved picture at `url`, so the next row that draws it fetches it again.
    public static func forget(_ url: URL) {
        forget(url, in: directory)
        BadgePackDownloads.forget(url)
    }

    /// For a whole-pack download, which shouldn't push the other pictures out of this cache.
    static func uncached(_ url: URL) async -> Data? {
        if let kept = BadgePackDownloads.picture(url) ?? saved(for: url, in: directory) { return kept }
        return await BadgeDownload.data(url)
    }

    static func data(for url: URL, in directory: URL) async -> Data? {
        if let saved = saved(for: url, in: directory) { return saved }
        guard let data = await BadgeDownload.data(url), !data.isEmpty else { return nil }
        save(data, for: url, in: directory)
        return data
    }

    static func saved(for url: URL, in directory: URL) -> Data? {
        let file = file(for: url, in: directory)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        guard data.count <= largest else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // Used now, so pruning keeps the pictures still being shown.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    @discardableResult static func save(_ data: Data, for url: URL, in directory: URL) -> Bool {
        guard !data.isEmpty, data.count <= largest else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? data.write(to: file(for: url, in: directory), options: .atomic)) != nil else { return false }
        prune(directory)
        return true
    }

    static func forget(_ url: URL, in directory: URL) {
        try? FileManager.default.removeItem(at: file(for: url, in: directory))
    }

    static func file(for url: URL, in directory: URL) -> URL {
        let name = url.absoluteString.unicodeScalars.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1.value)) &* 1_099_511_628_211 }
        return directory.appendingPathComponent(String(name, radix: 16) + ".picture")
    }

    static func prune(_ directory: URL, keeping: Int = kept) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let dated = files.compactMap { file -> (URL, Date)? in
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let date = values.contentModificationDate else { return nil }
            return (file, date)
        }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(keeping) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

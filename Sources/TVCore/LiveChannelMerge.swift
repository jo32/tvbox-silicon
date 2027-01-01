import Foundation

/// A channel's name as merging reads it (#5947, #5516, #3219, #2585): CCTV-1, CCTV1, "CCTV-1 综合" and "CCTV1 HD" are
/// one channel; CCTV-5 and CCTV-5+, or CCTV-4K and CCTV-4, are not. Case, width, script, spaces and punctuation are
/// set aside, and so are notes in brackets and picture words at the end (HD, 4K, 高清, 1080P…).
public enum LiveChannelName {
    // Made once: a literal inside `key` is parsed again on every call, and the Live TV list asks for each row it draws.
    nonisolated(unsafe) private static let brackets = /[\[\(【（「『<《][^\]\)】）」』>》]*[\]\)】）」』>》]/
    // The digit boundary: CCTV123 is not CCTV-12 with a stray 3, so a third digit ends the CCTV reading
    // and the name keys as itself instead of merging into CCTV12's lines.
    nonisolated(unsafe) private static let cctv = /^\s*CCTV[\s\-_]*([0-9]{1,2})(?![0-9])\s*(\+|PLUS|K)?/
    nonisolated(unsafe) private static let picture = /(?:[\s\-_.·|]*(?:HD|FHD|UHD|SD|4K|8K|HEVC|H265|H264|1080[PI]?|720P|576[PI]?|2160P|超高清|高清|超清|标清|蓝光|频道|直播|台))+\s*$/

    public static func key(_ name: String) -> String {
        var text = name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name
        text = NovelScript.simplified.convert(text).uppercased()
        // Notes in brackets: "CCTV-1【高清】", "湖南卫视(备用)".
        text = text.replacing(brackets, with: " ")
        // CCTV channels by number: what follows the number names the channel (综合, 财经) or its picture.
        if let match = text.firstMatch(of: cctv) {
            let number = String(match.1)
            switch match.2.map(String.init) {
            case "K"?: return "CCTV" + number + "K"
            case "+"?, "PLUS"?: return "CCTV" + number + "+"
            default: return "CCTV" + number
            }
        }
        // Picture words at the end, as many as there are: "凤凰卫视 HD", "湖南卫视1080P高清".
        var stripped = text.replacing(picture, with: "")
        stripped = stripped.filter { $0.isLetter || $0.isNumber || $0 == "+" }
        if !stripped.isEmpty { return stripped }
        // A name that was all picture words ("4K") stays itself.
        let whole = text.filter { $0.isLetter || $0.isNumber || $0 == "+" }
        return whole.isEmpty ? name : whole
    }

    /// The picture words a name can carry, the exact ones first: what a line's name says, never a measure of its stream.
    static let qualities = ["8K", "2160P", "4K", "1080P", "1080I", "720P", "576P", "576I", "FHD", "UHD", "超高清", "蓝光", "超清", "高清", "HD", "标清", "SD"]

    /// The picture a channel's name gives (#7618), in brackets or not: "CCTV1 HD" is HD, "湖南卫视【1080P】" 1080P; nil
    /// when it says nothing.
    public static func quality(_ name: String) -> String? { qualityIndex(name).map { qualities[Int($0)] } }

    static func qualityIndex(_ name: String) -> UInt8? {
        var text = name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name
        text = NovelScript.simplified.convert(text).uppercased()
        func latin(_ character: Character) -> Bool { character.isASCII && character.isLetter }
        func digit(_ character: Character) -> Bool { character.isASCII && character.isNumber }
        let found = qualities.firstIndex { word in
            guard word.first?.isASCII == true else { return text.contains(word) }
            // A word of its own: the 4K of CCTV-4K counts, the HD of FHD or the 80P of 1080P doesn't.
            var from = text.startIndex
            while let range = text.range(of: word, range: from..<text.endIndex) {
                let before: Character? = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
                let after: Character? = range.upperBound < text.endIndex ? text[range.upperBound] : nil
                let starts = before.map { word.first!.isNumber ? !digit($0) : !latin($0) } ?? true
                if starts, after.map({ !latin($0) && !digit($0) }) ?? true { return true }
                from = range.upperBound
            }
            return false
        }
        return found.map { UInt8($0) }
    }
}

/// The other lines of each channel in the viewer's other playlists, for Merge Channels Across Playlists: with it on, a
/// channel plays with its own lines first and then every line the other playlists list under the same name
/// (`LiveChannelName`), and the player moves to the next when one fails, as it does for a playlist's own lines (#679).
/// Kept small (memory first): only names that two or more playlists share, each line as its address and three small
/// numbers (its playlist, its picture, and its request headers, kept once per distinct set), never the playlists' channel lists;
/// playlists are read one at a time and let go as soon as they are indexed, and the index is bounded
/// (`perChannel`, `total`).
public final class LiveLineIndex: @unchecked Sendable {
    public static let shared = LiveLineIndex()
    /// Settings › Live TV › Merge Channels Across Playlists, off unless chosen.
    public static let enabledKey = "live.mergePlaylists"
    public static var isOn: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    public struct Entry: Hashable, Sendable {
        let url: String
        /// Its request headers, in `Built.headers`.
        let headers: Int32
        /// The playlist (`LiveSource.id`) that lists it, in `Built.sources`.
        let source: Int32
        /// The picture its name there gives, in `LiveChannelName.qualities`: merging sets that word aside (#7618).
        let quality: UInt8?
    }

    struct Built: Sendable {
        var entries: [String: [Entry]] = [:]
        var headers: [[String: String]] = []
        var sources: [String] = []
    }

    let perChannel: Int
    let total: Int
    let lifetime: TimeInterval
    private let lock = NSLock()
    private var built = Built()
    private var indexed: [String] = []
    private var builtAt: Date?
    private var building: Task<Void, Never>?
    private var buildingFor: [String] = []

    public init(perChannel: Int = 16, total: Int = 40_000, lifetime: TimeInterval = 1800) {
        self.perChannel = perChannel; self.total = total; self.lifetime = lifetime
    }

    /// How many lines are kept, for measuring.
    public var count: Int { lock.withLock { built.entries.values.reduce(0) { $0 + $1.count } } }

    /// Builds the index of `sources` (the viewer's shown playlists; live platforms are left out) in the background,
    /// unless it is fresh for them or being built. `load` reads a playlist's channels, one playlist at a time.
    public func refresh(_ sources: [LiveSource], now: Date = Date(),
                        load: @escaping @Sendable (LiveSource) async throws -> [Channel]) {
        let playlists = sources.filter { $0.platform == nil }
        let ids = playlists.map(\.id)
        lock.lock()
        defer { lock.unlock() }
        if buildingFor == ids, building != nil { return }
        if indexed == ids, let builtAt, now.timeIntervalSince(builtAt) < lifetime { return }
        building?.cancel()
        // Fewer than two playlists: nothing to merge, and nothing is read.
        guard playlists.count > 1 else {
            built = Built(); indexed = ids; builtAt = now; building = nil; buildingFor = []
            return
        }
        buildingFor = ids
        building = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let result = await Self.build(playlists, perChannel: self.perChannel, total: self.total, load: load)
            guard !Task.isCancelled else { return }
            self.lock.withLock {
                self.built = result; self.indexed = ids; self.builtAt = Date(); self.building = nil; self.buildingFor = []
            }
        }
    }

    /// Lets the index go (the switch was turned off).
    public func clear() {
        lock.withLock { building?.cancel(); building = nil; buildingFor = []; built = Built(); indexed = []; builtAt = nil }
    }

    static func build(_ playlists: [LiveSource], perChannel: Int, total: Int,
                      load: @Sendable (LiveSource) async throws -> [Channel]) async -> Built {
        var result = Built(sources: playlists.map(\.id))
        var headerIndex: [[String: String]: Int32] = [:]
        var keys: [String: String] = [:]
        var pictures: [String: UInt8?] = [:]
        var kept = 0
        // One playlist at a time, in the order they are listed: a channel's merged lines come in that order, and only
        // one playlist's channels are held at once.
        for (index, source) in playlists.enumerated() where kept < total {
            if Task.isCancelled { break }
            guard let channels = try? await load(source) else { continue }
            keys.removeAll(keepingCapacity: true)
            pictures.removeAll(keepingCapacity: true)
            for channel in channels where kept < total {
                let key = keys[channel.name] ?? LiveChannelName.key(channel.name)
                keys[channel.name] = key
                let quality = pictures[channel.name] ?? LiveChannelName.qualityIndex(channel.name)
                pictures[channel.name] = .some(quality)
                var list = result.entries[key] ?? []
                for line in channel.lineValues where list.count < perChannel && kept < total {
                    let url = line.url.absoluteString
                    guard !list.contains(where: { $0.url == url }) else { continue }
                    let headers: Int32
                    if let known = headerIndex[line.headers] { headers = known } else {
                        headers = Int32(result.headers.count)
                        result.headers.append(line.headers); headerIndex[line.headers] = headers
                    }
                    list.append(Entry(url: url, headers: headers, source: Int32(index), quality: quality)); kept += 1
                }
                result.entries[key] = list
            }
        }
        // A name only one playlist lists has nothing to merge.
        result.entries = result.entries.filter { _, list in list.contains { $0.source != list[0].source } }
        return result
    }

    /// The lines to try for `channel`, in order: its own (`Channel.lines`), then, with `merging`, the other playlists'
    /// lines of the same name. `hidden` lines (Check Lines found them dead) are left out, but never all of them: a
    /// channel whose every line is hidden keeps them all.
    public func lines(for channel: Channel, merging: Bool, hidden: Set<String>) -> [Channel] {
        guard merging else { return Self.lines(own: channel, others: [], hidden: hidden) }
        let others: [Other] = lock.withLock {
            (built.entries[LiveChannelName.key(channel.name)] ?? []).map {
                Other(url: $0.url, headers: built.headers[Int($0.headers)], source: built.sources[Int($0.source)])
            }
        }
        return Self.lines(own: channel, others: others, hidden: hidden)
    }

    /// The picture each of `lines` (`lines(for:merging:hidden:)`) has by its name in the playlist it came from, for the
    /// player's line list (#7618); nil where that name says nothing. `own` is the channel that was opened: its lines
    /// aren't always the first ones, when Check Lines hid them or the list is in another order.
    public func qualities(of lines: [Channel], for own: Channel) -> [String?] {
        // By playlist and address: two playlists can list one address under names that say different pictures.
        let listed = lock.withLock {
            Dictionary((built.entries[LiveChannelName.key(own.name)] ?? []).map {
                ([built.sources[Int($0.source)], $0.url], $0.quality)
            }, uniquingKeysWith: { first, _ in first })
        }
        let named = LiveChannelName.quality(own.name)
        return lines.map { line in
            if let source = line.sourceID, let entry = listed[[source, line.url.absoluteString]] {
                return entry.map { LiveChannelName.qualities[Int($0)] }
            }
            // Every line carries the playing channel's name: only its own playlist's are known by it.
            return line.sourceID == own.sourceID ? named : nil
        }
    }

    struct Other { let url: String; let headers: [String: String]; let source: String }

    static func lines(own channel: Channel, others: [Other], hidden: Set<String>) -> [Channel] {
        var all = channel.lines
        var seen = Set(all.map(\.url.absoluteString))
        for other in others where seen.insert(other.url).inserted {
            guard let url = URL(string: other.url) else { continue }
            var line = Channel(name: channel.name, group: channel.group, url: url, logo: channel.logo, headers: other.headers)
            line.guideID = channel.guideID
            line.sourceID = other.source
            all.append(line)
        }
        let shown = all.filter { !hidden.contains($0.url.absoluteString) }
        return shown.isEmpty ? all : shown
    }
}

extension Channel {
    /// Every address with its headers, `url` first.
    var lineValues: [ChannelLine] { [ChannelLine(url: url, headers: headers, catchup: catchup)] + alternates }
}

/// Lines Check Lines found dead, left out of a channel's lines from then on (never a playlist: those are only ever
/// hidden or removed by the viewer). By the channel's merged name, so the same channel in another playlist, or the
/// playlist reloaded, still leaves them out. Show Hidden Lines brings a channel's back.
public struct HiddenChannelLines {
    public static let key = "liveHiddenLines"
    /// Channels and lines remembered at most: the oldest go first.
    static let channels = 500, linesPerChannel = 64
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var all: [String: [String]] { (defaults.dictionary(forKey: Self.key) as? [String: [String]]) ?? [:] }

    public func hidden(for channel: Channel) -> Set<String> {
        // Mostly nothing is hidden: then no name needs working out for every row on screen.
        let all = all
        return all.isEmpty ? [] : Set(all[LiveChannelName.key(channel.name)] ?? [])
    }

    public func hide(_ urls: [URL], for channel: Channel) {
        guard !urls.isEmpty else { return }
        var all = all
        let key = LiveChannelName.key(channel.name)
        var list = all[key] ?? []
        for url in urls where !list.contains(url.absoluteString) { list.append(url.absoluteString) }
        all[key] = Array(list.suffix(Self.linesPerChannel))
        if all.count > Self.channels, let drop = all.keys.first(where: { $0 != key }) { all[drop] = nil }
        defaults.set(all, forKey: Self.key)
    }

    public func showAll(for channel: Channel) {
        var all = all
        all[LiveChannelName.key(channel.name)] = nil
        defaults.set(all, forKey: Self.key)
    }
}

/// Check Lines: asks each of a channel's lines once (`ChannelProbe`, a GET closed as soon as its answer begins) and
/// tells which didn't answer. Lines it can't ask (RTMP, a plugin's) count as answering.
public enum ChannelLineCheck {
    public struct Result: Equatable, Sendable {
        public let dead: [URL]
        public let total: Int
        public var answered: Int { total - dead.count }
    }

    public static func check(_ lines: [Channel], probe: ChannelProbe = .shared) async -> Result {
        var dead: [URL] = []
        await withTaskGroup(of: (URL, ChannelProbe.Result?).self) { group in
            for line in lines { group.addTask { (line.url, await probe.probe(line.url, headers: line.headers)) } }
            for await (url, result) in group where result == .failed { dead.append(url) }
        }
        let order = Dictionary(lines.enumerated().map { ($1.url, $0) }) { first, _ in first }
        return Result(dead: dead.sorted { (order[$0] ?? 0) < (order[$1] ?? 0) }, total: lines.count)
    }
}

import Foundation

/// One bullet comment (弹幕): text shown over the video at a moment of its timeline.
public struct Danmaku: Sendable, Hashable {
    public enum Position: Sendable, Hashable { case scroll, top, bottom }
    public let time: Double
    public let position: Position
    /// 0xRRGGBB.
    public let color: UInt32
    /// Relative to the standard size (Bilibili's 25 is 1).
    public let scale: Double
    public let text: String
    /// Sent by a Yingxia viewer (`ViewerDanmaku`): which comment, whose, and whether it is this device's own.
    public struct Viewer: Sendable, Hashable {
        public let id: String, by: String
        public let mine: Bool
        public init(id: String, by: String, mine: Bool) { self.id = id; self.by = by; self.mine = mine }
    }
    public let viewer: Viewer?
    public init(time: Double, position: Position, color: UInt32 = 0xFFFFFF, scale: Double = 1, text: String, viewer: Viewer? = nil) {
        self.time = time; self.position = position; self.color = color; self.scale = scale; self.text = text; self.viewer = viewer
    }
}

/// Which comments belong to which playback. Sources register the media address they resolve, and the
/// player asks for that address's comments when it starts.
public enum DanmakuSource {
    private struct Track { let cid: String; let duration: Double? }
    /// A comment feed a source's `play()` returned that is not a Bilibili `seg.so` URL (#3115): the feed itself,
    /// fetched and parsed when the video plays.
    private struct Feed { let feed: String; let duration: Double? }
    nonisolated(unsafe) private static var tracks: [String: Track] = [:]
    nonisolated(unsafe) private static var order: [String] = []
    nonisolated(unsafe) private static var feeds: [String: Feed] = [:]
    nonisolated(unsafe) private static var feedOrder: [String] = []
    private static let lock = NSLock()

    static func register(_ url: URL, bilibiliCID cid: String, duration: Double?) {
        lock.withLock {
            let key = url.absoluteString
            tracks[key] = Track(cid: cid, duration: duration)
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > 8 { tracks[order.removeFirst()] = nil }
        }
    }

    /// The Bilibili comment track a play result's `danmaku` feed names
    /// (`https://api.bilibili.com/x/v2/dm/web/seg.so?type=1&oid=<cid>`), or nil for any other feed.
    public static func bilibiliCID(_ feed: String) -> String? {
        guard let components = URLComponents(string: feed), components.host?.hasSuffix("bilibili.com") == true,
              let oid = components.queryItems?.first(where: { $0.name == "oid" })?.value, let cid = UInt64(oid), cid > 0 else { return nil }
        return String(cid)
    }

    /// Registers a play result's comment feed for its media address. Returns whether the feed was usable: a Bilibili
    /// `seg.so` feed registers its cid, and any other HTTP(S) feed registers as a raw feed to fetch and parse
    /// (#3115) — before, every non-Bilibili feed was silently dropped. A feed the parser cannot read still yields
    /// no comments at play time; the issue gave no feed sample, so only the parser's existing formats (Bilibili XML,
    /// Dandanplay JSON) are supported, nothing is guessed about other formats.
    @discardableResult public static func register(_ url: URL, feed: String?, duration: Double?) -> Bool {
        if let cid = feed.flatMap(bilibiliCID) {
            register(url, bilibiliCID: cid, duration: duration)
            return true
        }
        guard let feed, let feedURL = URL(string: feed), feedURL.scheme == "http" || feedURL.scheme == "https" else { return false }
        lock.withLock {
            let key = url.absoluteString
            feeds[key] = Feed(feed: feed, duration: duration)
            feedOrder.removeAll { $0 == key }
            feedOrder.append(key)
            while feedOrder.count > 8 { feeds[feedOrder.removeFirst()] = nil }
        }
        return true
    }

    /// A Bilibili media address cast by the phone (…/upgcxcode/…/<cid>-<n>-<quality>.mp4) names its part's cid,
    /// which is all the comments need. Returns whether the address had one.
    @discardableResult public static func registerBilibiliMedia(_ url: URL) -> Bool {
        guard url.path.contains("xcode"), let match = url.lastPathComponent.firstMatch(of: /^(\d+)-\d+-\d+\.(mp4|m4s|flv)$/),
              let cid = Int(match.1), cid > 0 else { return false }
        register(url, bilibiliCID: String(cid), duration: nil)
        return true
    }

    /// Copies whatever comments `url` has — a raw feed or a Bilibili cid track, with its duration — onto
    /// `copy`, the same stream under another address: the precached copy of the next episode plays from a
    /// relay address, and comments matched by the resolved address alone were lost on the switch (#9650).
    public static func reregister(from url: URL, to copy: URL) {
        guard url != copy else { return }
        lock.withLock {
            let from = url.absoluteString, to = copy.absoluteString
            if let track = tracks[from] {
                tracks[to] = track
                order.removeAll { $0 == to }
                order.append(to)
                while order.count > 8 { tracks[order.removeFirst()] = nil }
            }
            if let feed = feeds[from] {
                feeds[to] = feed
                feedOrder.removeAll { $0 == to }
                feedOrder.append(to)
                while feedOrder.count > 8 { feeds[feedOrder.removeFirst()] = nil }
            }
        }
    }

    /// Whether the address has comments to load.
    public static func has(_ url: URL) -> Bool {
        lock.withLock { tracks[url.absoluteString] != nil || feeds[url.absoluteString] != nil }
    }

    /// The raw comment feed registered for an address, if any — for a cached copy to
    /// re-register under its own address (#4819). A Bilibili feed registers as a cid
    /// track, not a feed, so this is nil for those; their cid travels with the download.
    public static func feed(for url: URL) -> String? {
        lock.withLock { feeds[url.absoluteString]?.feed }
    }

    /// The comments for a media address in time order, or nil when it has none.
    public static func comments(for url: URL, session: URLSession = .shared) async -> [Danmaku]? {
        if let track = lock.withLock({ tracks[url.absoluteString] }) {
            return await BilibiliDanmaku.load(cid: track.cid, duration: track.duration, session: session)
        }
        guard let feed = lock.withLock({ feeds[url.absoluteString] }) else { return nil }
        return await loadFeed(feed.feed, session: session)
    }

    /// Fetches a source's own comment feed and parses it with the existing catalog parser (Bilibili XML,
    /// Dandanplay JSON); anything else parses to nothing instead of failing playback.
    private static func loadFeed(_ feed: String, session: URLSession) async -> [Danmaku] {
        guard let url = URL(string: feed) else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: session, maximumBytes: CatalogDanmakuParser.maximumBytes), (response as? HTTPURLResponse)?.statusCode == 200,
              let parsed = try? CatalogDanmakuParser.parse(data) else { return [] }
        let comments = parsed.map { Danmaku($0) }
        Diagnostics.shared.record(.info, "danmaku", "feed=\(feed) comments=\(comments.count)")
        return comments
    }
}

private extension Danmaku {
    init(_ comment: CatalogDanmakuComment) {
        self.init(time: comment.time, position: comment.mode == .bottom ? .bottom : comment.mode == .top ? .top : .scroll,
                  color: comment.color, text: comment.text)
    }
}

/// Bilibili serves comments as protobuf in six-minute segments (`DmSegMobileReply`).
enum BilibiliDanmaku {
    static let segment = 360.0

    /// How many segments are asked for at once. All of a long video's at once (24 for two hours), again on every
    /// opening, made the service refuse the lot after two or three openings: it answers `{"code":-352}` with status
    /// 200, which read as "no comments", so the same video had comments one time and none the next (#5639).
    static let wave = 4
    /// One segment's answer: its comments (none past the end of the video), the service refusing to answer, or the
    /// request failing (no answer at all). A failed segment is not an empty one: the answer is incomplete, so it
    /// is not kept and opening the video again asks for it again.
    enum Segment: Sendable { case comments([Danmaku]), refused, failed }

    /// The comments of the videos opened last, so that opening one again asks for nothing. Only complete answers.
    nonisolated(unsafe) private static var kept: [(cid: String, comments: [Danmaku])] = []
    private static let lock = NSLock()

    static func load(cid: String, duration: Double?, session: URLSession) async -> [Danmaku] {
        await load(cid: cid, duration: duration) { await fetch(cid: cid, index: $0, session: session) } whole: { await file(cid: cid, session: session) }
    }

    static func load(cid: String, duration: Double?, fetch: @escaping @Sendable (Int) async -> Segment,
                     whole: @Sendable () async -> [Danmaku] = { [] }) async -> [Danmaku] {
        if let known = lock.withLock({ kept.first { $0.cid == cid }?.comments }) { return known }
        // Unknown length: try the first hour; segments past the end come back empty.
        let count = max(1, min(60, Int(((duration ?? 3600) / segment).rounded(.up))))
        var all: [Danmaku] = [], refused = false, failed = false, next = 1
        // A few at a time, in order, and no further once the service refuses: asking on only keeps it refusing.
        while next <= count, !refused, !Task.isCancelled {
            let indexes = next...min(count, next + wave - 1)
            next += wave
            let replies = await withTaskGroup(of: Segment.self) { group in
                for index in indexes { group.addTask { await fetch(index) } }
                return await group.reduce(into: [Segment]()) { $0.append($1) }
            }
            for reply in replies {
                switch reply {
                case .comments(let comments): all += comments
                case .refused: refused = true
                case .failed: failed = true
                }
            }
        }
        // The segments refused, the video's one file on another server still answers (#8761).
        var fromFile = false
        if refused, !Task.isCancelled, case let file = await whole(), file.count > all.count { all = file; fromFile = true }
        all.sort { $0.time < $1.time }
        Diagnostics.shared.record(.info, "danmaku", "cid=\(cid) segments=\(count) comments=\(all.count)\(refused ? " refused" : "")\(failed ? " failed" : "")\(fromFile ? " file" : "")")
        if (!refused && !failed) || fromFile, !all.isEmpty, !Task.isCancelled {
            lock.withLock {
                kept.removeAll { $0.cid == cid }
                kept.append((cid, all))
                if kept.count > 6 { kept.removeFirst() }
            }
        }
        return all
    }

    private static func fetch(cid: String, index: Int, session: URLSession) async -> Segment {
        var components = URLComponents(string: "https://api.bilibili.com/x/v2/dm/web/seg.so")!
        components.queryItems = [URLQueryItem(name: "type", value: "1"), URLQueryItem(name: "oid", value: cid), URLQueryItem(name: "segment_index", value: String(index))]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        Bilibili.mediaHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: session, maximumBytes: CatalogDanmakuParser.maximumBytes),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }
        // Asked for a part past the video's end, Bilibili answers 304 with nothing in it: an answer, not a failure.
        if status == 304 { return .comments([]) }
        guard status == 200 else { return .failed }
        return isRefusal(data) ? .refused : .comments(parse(data))
    }

    /// Every comment of a video in one XML file, as the site served them before segments.
    private static func file(cid: String, session: URLSession) async -> [Danmaku] {
        guard let url = URL(string: "https://comment.bilibili.com/\(cid).xml") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 15)
        Bilibili.mediaHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        guard let (data, response) = try? await BoundedHTTPData.load(request, session: session, maximumBytes: CatalogDanmakuParser.maximumBytes), (response as? HTTPURLResponse)?.statusCode == 200,
              let comments = try? CatalogDanmakuParser.parse(data) else { return [] }
        return comments.map { Danmaku($0) }
    }

    /// A refusal is a short JSON object in place of the protobuf reply, which never starts with `{`.
    static func isRefusal(_ data: Data) -> Bool {
        data.first == UInt8(ascii: "{") && data.count < 512
    }

    /// `DmSegMobileReply { repeated DanmakuElem elems = 1; }`, where DanmakuElem has progress (2, ms),
    /// mode (3), fontsize (4), color (5) and content (7). Modes 1–3 scroll, 4 is bottom, 5 is top,
    /// 6 scrolls the other way (shown as scroll); 7+ (positioned, code, BAS) are left out.
    static func parse(_ data: Data) -> [Danmaku] {
        var reader = ProtobufReader(data)
        var comments: [Danmaku] = []
        while let (field, value) = reader.next() {
            guard field == 1, case .bytes(let element) = value else { continue }
            var fields = ProtobufReader(element)
            var time = 0, mode = 1, size = 25, color = 0xFFFFFF, text = ""
            while let (number, item) = fields.next() {
                switch (number, item) {
                case (2, .varint(let v)): time = Int(truncatingIfNeeded: v)
                case (3, .varint(let v)): mode = Int(truncatingIfNeeded: v)
                case (4, .varint(let v)): size = Int(truncatingIfNeeded: v)
                case (5, .varint(let v)): color = Int(truncatingIfNeeded: v)
                case (7, .bytes(let bytes)): text = String(decoding: bytes, as: UTF8.self)
                default: break
                }
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, (1...6).contains(mode) else { continue }
            let position: Danmaku.Position = mode == 4 ? .bottom : mode == 5 ? .top : .scroll
            comments.append(Danmaku(time: Double(time) / 1000, position: position, color: UInt32(truncatingIfNeeded: color) & 0xFFFFFF,
                                    scale: min(1.5, max(0.7, Double(size) / 25)), text: String(trimmed.prefix(100))))
        }
        return comments
    }
}

/// A minimal protobuf wire-format reader: varints and length-delimited fields; fixed-width ones are skipped.
struct ProtobufReader {
    enum Value { case varint(UInt64), bytes(Data) }
    private let bytes: [UInt8]
    private var cursor = 0
    init(_ data: Data) { bytes = [UInt8](data) }

    private mutating func varint() -> UInt64? {
        var result: UInt64 = 0, shift: UInt64 = 0
        while cursor < bytes.count, shift < 64 {
            let byte = bytes[cursor]; cursor += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    mutating func next() -> (Int, Value)? {
        while cursor < bytes.count {
            guard let key = varint() else { return nil }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0: guard let value = varint() else { return nil }; return (field, .varint(value))
            case 1: cursor += 8
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - cursor) else { return nil }
                let start = cursor; cursor += Int(length)
                return (field, .bytes(Data(bytes[start..<cursor])))
            case 5: cursor += 4
            default: return nil
            }
        }
        return nil
    }
}

/// How much of the picture comments may use, from the top (弹幕区域): a quarter or a half keeps them off faces
/// and subtitles. Stored in percent under `key`; three quarters is where comments always scrolled.
/// One line (zero percent) is a single row along the top edge, so nothing covers the picture below it; two and three
/// lines (#924) store their number of rows.
public enum DanmakuArea: Int, CaseIterable, Sendable {
    case oneLine = 0, twoLines = 2, threeLines = 3, quarter = 25, half = 50, threeQuarters = 75, full = 100
    public static let key = "danmakuArea"
    public static let standard = DanmakuArea.threeQuarters
    /// The rows a line choice keeps comments to; nil for a share of the picture.
    public var lines: Int? {
        switch self {
        case .oneLine: 1
        case .twoLines: 2
        case .threeLines: 3
        default: nil
        }
    }
    /// The share of the picture; zero for a line choice, whose rows are counted instead.
    public var share: Double { lines == nil ? Double(rawValue) / 100 : 0 }
    public var title: String {
        switch self {
        case .oneLine: L10n.text("One Line")
        case .twoLines: L10n.text("Two Lines")
        case .threeLines: L10n.text("Three Lines")
        case .quarter: L10n.text("Top Quarter")
        case .half: L10n.text("Top Half")
        case .threeQuarters: L10n.text("Top Three Quarters")
        case .full: L10n.text("Whole Screen")
        }
    }
    /// The choice after this one, for a row that steps through them with each press.
    public var next: DanmakuArea { Self.allCases[((Self.allCases.firstIndex(of: self) ?? 0) + 1) % Self.allCases.count] }
}

/// Display preferences for every comment track (matched or imported comments, Bilibili videos and live rooms).
/// The size is stored in points under `fontSizeKey`, where 22 is the standard size. Comment types default to shown.
public enum DanmakuStyle {
    public static let fontSizeKey = "danmakuFontSize", opacityKey = "danmakuOpacity", speedKey = "danmakuSpeed"
    public static let scrollKey = "danmakuScroll", topKey = "danmakuTop", bottomKey = "danmakuBottom"
    public static let standardFontSize = 22.0, standardOpacity = 0.85, standardSpeed = 1.0
    /// The size slider and the renderer share these bounds. The smaller sizes help on large displays (#1617).
    public static let fontSizeRange: ClosedRange<Double> = 10...36
    private static let fontSizeChoices: [Double] = [10, 12, 14, 16, 18, 20, 22, 24, 26, 30, 36]

    /// The sizes the player's menu offers, smallest first. A size the older slider stored between them stays in the list.
    public static func fontSizes(including current: Double) -> [Double] {
        choices(fontSizeChoices, current).sorted()
    }
    /// The next standard size, for the TV's row that steps through sizes and wraps to the smallest.
    public static func nextFontSize(after current: Double) -> Double {
        fontSizeChoices.first { $0 > current + 0.01 } ?? fontSizeChoices[0]
    }
    /// The opacities the player's menu offers, most opaque first.
    public static func opacities(including current: Double) -> [Double] {
        choices([1, 0.85, 0.7, 0.5, 0.3], current).sorted(by: >)
    }
    /// Scrolling speeds, slowest first; a stored value between the menu's choices remains selectable.
    public static func speeds(including current: Double) -> [Double] {
        choices([0.5, 0.75, 1, 1.25, 1.5, 2], clampedSpeed(current)).sorted()
    }
    /// Lane height as a multiple of the text size (行距, #1218): Compact, Standard, Relaxed and Wide. 1.35 is how
    /// comments were always spaced, so nobody's comments move until they choose another.
    public static let spacingKey = "danmakuLineSpacing", standardSpacing = 1.35
    /// Simplified/Traditional conversion of the comments themselves (#10864), as subtitles and lyrics already
    /// offer: a Traditional interface starts converted, as most comment tracks are written in Simplified.
    public static let scriptKey = "danmakuScript"
    public static var standardScript: NovelScript {
        L10n.resolvedLanguage() == "zh-Hant" ? .traditional : .original
    }
    public static let spacings = [1.15, 1.35, 1.7, 2.1]
    /// The choice nearest a stored spacing; the lanes are drawn from it.
    public static func lineSpacing(_ stored: Double) -> Double {
        guard stored.isFinite else { return standardSpacing }
        return spacings.min { abs($0 - stored) < abs($1 - stored) } ?? standardSpacing
    }
    public static func spacingTitle(_ stored: Double) -> String {
        let titles = [L10n.text("Compact"), L10n.text("Standard"), L10n.text("Relaxed"), L10n.text("Wide")]
        return titles[spacings.firstIndex(of: lineSpacing(stored)) ?? 1]
    }
    /// The spacing after this one, for a row that steps through them with each press.
    public static func nextSpacing(after stored: Double) -> Double {
        spacings[((spacings.firstIndex(of: lineSpacing(stored)) ?? 0) + 1) % spacings.count]
    }
    /// A size as a share of the standard one, as Subtitle Style shows its size: 100% is the standard size.
    public static func sizeTitle(_ fontSize: Double) -> String { percent(fontSize / standardFontSize) }
    public static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
    /// A speed as the player's menu shows it, like "1.25×".
    public static func speedTitle(_ speed: Double) -> String {
        clampedSpeed(speed).formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
    /// How many times the standard size comments are drawn, within the slider's range.
    public static func textScale(_ fontSize: Double) -> Double {
        fontSize.isFinite ? min(fontSizeRange.upperBound, max(fontSizeRange.lowerBound, fontSize)) / standardFontSize : 1
    }
    public static func clampedSpeed(_ speed: Double) -> Double {
        speed.isFinite ? min(2, max(0.5, speed)) : standardSpeed
    }
    /// Scrolling duration relative to the usual nine seconds. Fixed comments keep their own duration.
    public static func scrollDurationMultiplier(_ speed: Double) -> Double { 1 / clampedSpeed(speed) }
    private static func choices(_ standard: [Double], _ current: Double) -> [Double] {
        !current.isFinite || standard.contains(where: { abs($0 - current) < 0.001 }) ? standard : standard + [current]
    }
}

/// How many comments get as far as the lanes (弹幕密度, #1218). Standard keeps every one, and only the lanes thin busy
/// moments. Fewer and Fewest also hide a comment whose words were shown a few seconds before (a wall of the same
/// 哈哈哈), and let only a few scrolling comments start in any one second. Worked out with `DanmakuFilter` when a
/// track loads, never per frame. A comment's fate depends only on the ones before it, so a live track still only
/// grows at the end. Stored under `key`.
public enum DanmakuDensity: Int, CaseIterable, Sendable {
    case standard = 0, fewer = 1, fewest = 2
    public static let key = "danmakuDensity"
    public var title: String {
        switch self {
        case .standard: L10n.text("Standard")
        case .fewer: L10n.text("Fewer")
        case .fewest: L10n.text("Fewest")
        }
    }
    /// The choice after this one, for a row that steps through them with each press.
    public var next: DanmakuDensity { Self.allCases[((Self.allCases.firstIndex(of: self) ?? 0) + 1) % Self.allCases.count] }
    /// Seconds before the same words may show again.
    var repeatWindow: Double {
        switch self {
        case .standard: 0
        case .fewer: 5
        case .fewest: 10
        }
    }
    /// Scrolling comments that may start within any one second. Top and bottom ones are few and often matter.
    var perSecond: Int {
        switch self {
        case .standard: .max
        case .fewer: 4
        case .fewest: 2
        }
    }

    /// `comments` in time order, without the ones this density hides.
    public func thin(_ comments: [Danmaku]) -> [Danmaku] {
        guard self != .standard else { return comments }
        var shown: [String: Double] = [:]
        var starts: [Double] = [], oldest = 0
        var kept: [Danmaku] = []
        kept.reserveCapacity(comments.count)
        for comment in comments {
            // What the viewer just sent always shows.
            if comment.viewer?.mine == true { kept.append(comment); continue }
            // The same words in other case, width or spacing are a repeat too.
            let words = comment.text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let last = shown[words], comment.time - last < repeatWindow { continue }
            if comment.position == .scroll {
                while oldest < starts.count, comment.time - starts[oldest] >= 1 { oldest += 1 }
                guard starts.count - oldest < perSecond else { continue }
                starts.append(comment.time)
            }
            // Only a shown comment restarts the wait, so a long run of one phrase still shows now and then.
            shown[words] = comment.time
            kept.append(comment)
        }
        return kept
    }
}

/// One-tap danmaku looks (#10105): the settings page had every choice on its own, so getting from a quiet
/// picture to a full one meant changing area, density, opacity and comment types one by one. A preset only
/// writes those same stored choices together; changing any of them afterwards is Custom again, and blocked
/// words and the service are never part of it.
public enum DanmakuPreset: String, CaseIterable, Sendable {
    case minimal, standard, full

    public struct Values: Equatable, Sendable {
        public var area: DanmakuArea
        public var fontSize: Double
        public var opacity: Double
        public var speed: Double
        public var scrolling: Bool
        public var top: Bool
        public var bottom: Bool
        public var colors: Bool
        public var spacing: Double
        public var density: DanmakuDensity

        public init(area: DanmakuArea, fontSize: Double, opacity: Double, speed: Double, scrolling: Bool,
                    top: Bool, bottom: Bool, colors: Bool, spacing: Double, density: DanmakuDensity) {
            self.area = area; self.fontSize = fontSize; self.opacity = opacity; self.speed = speed
            self.scrolling = scrolling; self.top = top; self.bottom = bottom; self.colors = colors
            self.spacing = spacing; self.density = density
        }
    }

    public var title: String {
        switch self {
        case .minimal: L10n.text("Minimal")
        case .standard: L10n.text("Standard")
        case .full: L10n.text("Full")
        }
    }

    public var values: Values {
        switch self {
        case .minimal:
            Values(area: .quarter, fontSize: 18, opacity: 0.7, speed: DanmakuStyle.standardSpeed,
                   scrolling: true, top: false, bottom: false, colors: false, spacing: 1.7, density: .fewest)
        case .standard:
            Values(area: DanmakuArea.standard, fontSize: DanmakuStyle.standardFontSize,
                   opacity: DanmakuStyle.standardOpacity, speed: DanmakuStyle.standardSpeed,
                   scrolling: true, top: true, bottom: true, colors: true,
                   spacing: DanmakuStyle.standardSpacing, density: .standard)
        case .full:
            Values(area: .full, fontSize: 24, opacity: 1, speed: 1.25,
                   scrolling: true, top: true, bottom: true, colors: true, spacing: 1.15, density: .standard)
        }
    }

    /// The preset these choices are exactly, or nil for a mix of the viewer's own (Custom).
    public static func matching(_ values: Values) -> DanmakuPreset? {
        allCases.first { $0.values == values }
    }

    /// The choice after this one, for a row that steps through them with each press.
    public var next: DanmakuPreset { Self.allCases[((Self.allCases.firstIndex(of: self) ?? 0) + 1) % Self.allCases.count] }
}

/// Which comments are drawn besides the kinds `DanmakuStyle` turns off (弹幕屏蔽): by colour and by blocked words.
/// Like the style, it applies to every track; each choice is stored under its own key.
public struct DanmakuFilter: Hashable, Sendable {
    public static let colorsKey = "danmakuShowsColors", wordsKey = "danmakuBlockedWords"
    /// Off draws every comment in white, for colours that vanish into the picture (#592, #638).
    public var colors: Bool
    /// Comments containing any of these are hidden. An entry between slashes (`/^哈+$/`) is a regular expression,
    /// as on Bilibili; an invalid one — or one `isSafePattern` refuses — is matched as plain text.
    public var words: [String]
    /// Fewer comments in busy moments (#1218), counted once blocked words are out.
    public var density: DanmakuDensity
    /// The script comments are drawn in (#10864): display only, the track's own text is kept.
    public var script: NovelScript

    public init(colors: Bool = true, words: [String] = [], density: DanmakuDensity = .standard,
                script: NovelScript = .original) {
        self.colors = colors; self.words = words; self.density = density; self.script = script
    }

    /// The stored list: one entry per line.
    public static func words(_ stored: String) -> [String] {
        stored.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    public static func stored(_ words: [String]) -> String { words.joined(separator: "\n") }
    public static func isPattern(_ word: String) -> Bool { word.count > 2 && word.hasPrefix("/") && word.hasSuffix("/") }

    /// Whether a viewer's pattern may run over every comment of a track. `NSRegularExpression` has no
    /// time limit, and a nested quantifier (`/(a+)+$/`, `/(a|aa)*$/`) backtracks exponentially on a
    /// comment that almost matches — with thousands of comments to test, the player froze. Refused
    /// patterns fall back to plain text, as invalid ones already did. The limits are deliberately
    /// conservative: at most 128 characters, at most eight unbounded quantifiers, no backreferences,
    /// and no group repeated with `+`, `*` or `{…}` when the group itself holds a quantifier or an
    /// alternation. Ordinary blocking patterns (`/^哈+$/`, `/(剧透|spoiler)/`, `/(?:ab)+/`) pass.
    private static func isSafePattern(_ pattern: String) -> Bool {
        guard pattern.count <= 128 else { return false }
        let chars = Array(pattern)
        var groups: [Bool] = []   // each open group: it holds a quantifier or an alternation
        var escaped = false, inClass = false, classStart = -1, quantifiers = 0
        for (index, char) in chars.enumerated() {
            if escaped {
                if char.isNumber, char != "0" { return false }   // a backreference
                escaped = false
                continue
            }
            switch char {
            case "\\": escaped = true
            case "[" where !inClass: inClass = true; classStart = index
            case "]" where inClass && index != classStart + 1
                && !(chars[classStart + 1] == "^" && index == classStart + 2): inClass = false
            case "(" where !inClass: groups.append(false)
            case ")" where !inClass:
                guard let risky = groups.popLast() else { return false }
                if risky {
                    if index + 1 < chars.count, "+*{".contains(chars[index + 1]) { return false }
                    if !groups.isEmpty { groups[groups.count - 1] = true }
                }
            case "|", "+", "*", "?" where !inClass:
                // The `?` of `(?:…)`, `(?=…)` and friends is not a quantifier.
                if char == "?", index > 0, chars[index - 1] == "(" { break }
                if char == "+" || char == "*" {
                    quantifiers += 1
                    guard quantifiers <= 8 else { return false }
                }
                if !groups.isEmpty { groups[groups.count - 1] = true }
            case "{" where !inClass:
                if index + 1 < chars.count, chars[index + 1].isNumber {
                    quantifiers += 1
                    guard quantifiers <= 8 else { return false }
                    if !groups.isEmpty { groups[groups.count - 1] = true }
                }
            default: break
            }
        }
        return true
    }

    public func apply(_ comments: [Danmaku]) -> [Danmaku] {
        guard self != DanmakuFilter() else { return comments }
        // Plain words ignore case and full- or half-width forms.
        let blocked: [(String) -> Bool] = words.map { word in
            if Self.isPattern(word) {
                let body = String(word.dropFirst().dropLast())
                if Self.isSafePattern(body), let pattern = try? NSRegularExpression(pattern: body) {
                    return { text in pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
                }
            }
            return { text in text.range(of: word, options: [.caseInsensitive, .widthInsensitive]) != nil }
        }
        let shown: [Danmaku] = colors && blocked.isEmpty ? comments : comments.compactMap { comment -> Danmaku? in
            guard !blocked.contains(where: { $0(comment.text) }) else { return nil }
            guard !colors, comment.color != 0xFFFFFF else { return comment }
            return Danmaku(time: comment.time, position: comment.position, color: 0xFFFFFF, scale: comment.scale, text: comment.text, viewer: comment.viewer)
        }
        // Converted once as the track loads, in one batch; blocked words above matched the text as written.
        guard script != .original else { return density.thin(shown) }
        let converted = script.convert(shown.map(\.text))
        let drawn = zip(shown, converted).map { comment, text in
            text == comment.text ? comment
                : Danmaku(time: comment.time, position: comment.position, color: comment.color,
                          scale: comment.scale, text: text, viewer: comment.viewer)
        }
        return density.thin(drawn)
    }
}

/// Places comments in lanes as their time comes: a scrolling comment takes a lane once the lane's
/// previous comment has fully entered and cannot be caught before it leaves, and routes around a fixed
/// comment pinned there; a fixed one takes a lane whose previous fixed comment has gone, over whatever
/// scrolling comments are crossing it — requiring the lane clear of them too starved top and bottom
/// comments almost entirely in dense sources (#4821). Comments that find no lane are dropped, which is
/// how dense moments thin out.
public struct DanmakuLayout {
    public struct Placement: Sendable {
        public let comment: Danmaku
        public let start: Double
        public let width: Double
        public let lane: Int
        /// Points per second; zero for fixed comments.
        public let speed: Double
    }
    public let width: Double
    public let laneHeight: Double
    public let scrollLanes: Int
    public let fixedLanes: Int
    public let scrollDuration: Double
    public let fixedDuration: Double
    /// Several comments can share a lane, including those ahead of the newest.
    private var scrolling: [[Placement]]
    private var top: [Placement?]
    private var bottom: [Placement?]
    /// With one row, or a few counted ones (`lines`), there is no foot of the area apart from them, so bottom comments
    /// take turns in the top rows like top ones, and are drawn there.
    public let bottomSharesTop: Bool

    /// `lines` keeps comments to that many rows (never more than `height` holds) instead of `scrollArea` of it.
    public init(width: Double, height: Double, laneHeight: Double, scrollArea: Double = 0.75, lines: Int? = nil,
                scrollDuration: Double = 9, fixedDuration: Double = 4) {
        self.width = width; self.laneHeight = laneHeight; self.scrollDuration = scrollDuration; self.fixedDuration = fixedDuration
        if let lines {
            scrollLanes = max(1, min(lines, Int(height / laneHeight)))
            fixedLanes = scrollLanes
        } else {
            scrollLanes = max(1, Int(height * scrollArea / laneHeight))
            // Top comments stay inside the scrolling area when that is smaller than their usual 30%.
            fixedLanes = max(1, Int(height * min(0.3, scrollArea) / laneHeight))
        }
        scrolling = Array(repeating: [], count: scrollLanes)
        top = Array(repeating: nil, count: fixedLanes)
        bottom = Array(repeating: nil, count: fixedLanes)
        bottomSharesTop = lines != nil || scrollLanes == 1
    }

    /// How long a placement stays on screen.
    public func duration(_ placement: Placement) -> Double { placement.speed > 0 ? (width + placement.width) / placement.speed : fixedDuration }

    public mutating func place(_ comment: Danmaku, width textWidth: Double, at time: Double) -> Placement? {
        let expired = time - scrollDuration
        for lane in scrolling.indices {
            scrolling[lane].removeAll { $0.start <= expired }
        }
        switch comment.position {
        case .scroll:
            let speed = (width + textWidth) / scrollDuration
            let gap = laneHeight
            for lane in scrolling.indices {
                if let last = scrolling[lane].last {
                    let elapsed = time - last.start
                    // The previous comment's tail must be on screen with a gap behind it,
                    let tail = width - elapsed * last.speed + last.width
                    guard tail <= width - gap else { continue }
                    // and the new one must not reach the left edge before that tail has left.
                    let leaves = last.start + (width + last.width) / last.speed
                    guard time + width / speed >= leaves else { continue }
                }
                // Top comments share these rows, so it must not reach one that is still pinned there.
                if lane < top.count, let pinned = top[lane], time - pinned.start < fixedDuration {
                    let right = (width + pinned.width) / 2
                    guard time + (width - right) / speed >= pinned.start + fixedDuration else { continue }
                }
                let placement = Placement(comment: comment, start: time, width: textWidth, lane: lane, speed: speed)
                scrolling[lane].append(placement)
                return placement
            }
            return nil
        case .top, .bottom:
            let pinsToTop = comment.position == .top || bottomSharesTop
            let lanes = pinsToTop ? top : bottom
            // Only the previous fixed comment holds the lane: scrolling comments crossing the centre do not,
            // or in a dense source no lane is ever clear for the whole four seconds and top and bottom
            // comments effectively never show (#4821). They pin over the scrolling ones, as on Bilibili;
            // scrolling comments still route around a pinned one where they can (see the scroll case).
            guard let lane = lanes.indices.first(where: { lane in
                lanes[lane].map({ time - $0.start >= fixedDuration }) ?? true
            }) else { return nil }
            let placement = Placement(comment: comment, start: time, width: textWidth, lane: lane, speed: 0)
            if pinsToTop { top[lane] = placement } else { bottom[lane] = placement }
            return placement
        }
    }
}

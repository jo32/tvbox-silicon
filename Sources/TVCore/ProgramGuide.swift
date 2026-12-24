import Foundation

/// One programme in a live channel's guide (#802).
public struct Programme: Hashable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public init(title: String, start: Date, end: Date) { self.title = title; self.start = start; self.end = end }
}

extension Array where Element == Programme {
    /// The programme on at `date`. The schedule is in time order.
    public func now(at date: Date = Date()) -> Programme? { first { $0.start <= date && date < $0.end } }
    /// The first programme that starts after `date`.
    public func next(after date: Date = Date()) -> Programme? { first { $0.start > date } }
}

/// Where a live playlist's guide comes from: an XMLTV file for all its channels (an M3U's `x-tvg-url`), or an address
/// per channel with `{name}` and `{date}` in it, as DIYP players and TVBox's `epg` key give it.
public enum GuideAddress: Hashable, Sendable {
    case xmltv(URL)
    case perChannel(String)

    public init?(_ text: String, relativeTo origin: URL? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("{name}") {
            guard text.hasPrefix("http://") || text.hasPrefix("https://") else { return nil }
            self = .perChannel(text)
        } else {
            guard !text.isEmpty, let url = try? WebAddress.resolve(text, relativeTo: origin),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            self = Self.diypTemplate(url).map(GuideAddress.perChannel) ?? .xmltv(url)
        }
    }

    /// An address the viewer typed in for a playlist (#3810). It stands on its own: a bare `epg.example.com/e.xml` was
    /// read as a path on the playlist's server, and a `{name}` address without `http://` was dropped without a word.
    public init?(typed text: String) {
        self.init(WebAddress.schemed(typed: text))
    }

    /// Every guide `text` names, in order (#3810). `x-tvg-url`, TVBox's `epg` and DIYP players' guide fields take several
    /// addresses separated by commas; only the first was used, so a first guide that was down (or had nothing for the
    /// playlist's channels) left the guide empty while the next one would have answered.
    public static func list(_ text: String, relativeTo origin: URL? = nil) -> [GuideAddress] {
        unique(pieces(text).compactMap { GuideAddress($0, relativeTo: origin) })
    }

    /// `list(_:)` for addresses the viewer typed in.
    public static func list(typed text: String) -> [GuideAddress] {
        unique(pieces(text).compactMap { GuideAddress(typed: $0) })
    }

    private static func unique(_ list: [GuideAddress]) -> [GuideAddress] {
        var seen = Set<GuideAddress>()
        return list.filter { seen.insert($0).inserted }
    }

    /// `a.xml, b.xml.gz`: addresses split at commas (also `，`) and line breaks. A comma inside one address, in a query
    /// value, keeps it whole: the text splits only when every piece is an address of its own.
    public static func pieces(_ text: String) -> [String] {
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ",\u{FF0C}\n\r"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard parts.count > 1, parts.allSatisfy({ $0.contains("://") || WebAddress.schemed(typed: $0) != $0 }) else {
            return [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        }
        return parts
    }

    /// A DIYP server's address given without `{name}`, as DIYP players take it: `…/api/diyp/`, or `…?ch=` with the name
    /// left off. Those players add the channel and the day themselves; read as an XMLTV file, the server's JSON (or a
    /// default channel's day) gave nothing, and the guide stayed empty without saying why (#3810).
    static func diypTemplate(_ url: URL) -> String? {
        var text = url.absoluteString
        if let fragment = text.firstIndex(of: "#") { text = String(text[..<fragment]) }
        let emptyName = #"([?&](?:ch|channel)=)(?=&|$)"#
        if text.range(of: emptyName, options: [.regularExpression, .caseInsensitive]) != nil {
            text = text.replacingOccurrences(of: emptyName, with: "$1{name}", options: [.regularExpression, .caseInsensitive])
        } else {
            let path = url.path.lowercased()
            guard path.contains("diyp"), !["xml", "gz", "xmltv"].contains(url.pathExtension.lowercased()),
                  text.range(of: #"[?&](?:ch|channel)="#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            text += (text.contains("?") ? (text.hasSuffix("?") || text.hasSuffix("&") ? "" : "&") : "?") + "ch={name}"
        }
        let emptyDate = #"([?&]date=)(?=&|$)"#
        if text.range(of: emptyDate, options: [.regularExpression, .caseInsensitive]) != nil {
            text = text.replacingOccurrences(of: emptyDate, with: "$1{date}", options: [.regularExpression, .caseInsensitive])
        } else if text.range(of: #"[?&]date="#, options: [.regularExpression, .caseInsensitive]) == nil {
            text += "&date={date}"
        }
        return text
    }

    /// A per-channel address for `name` on the day of `date`, in China's time zone as those servers keep it (or the
    /// source's own).
    public func address(for name: String, on date: Date, timeZone: TimeZone = ProgramGuide.chinaTime) -> URL? {
        guard case let .perChannel(template) = self else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return URL(string: template
            .replacingOccurrences(of: "{name}", with: name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)
            .replacingOccurrences(of: "{date}", with: ProgramGuide.dayString(date, timeZone: timeZone)))
    }
}

/// What's on a playlist's channels, by a key of each name and id the guide gives a channel (#802).
public struct ProgramGuide: Sendable {
    /// Programmes in time order, by `key(_:)`. Where guide channels share a key ("CCTV1" and "CCTV1 HD"), the first
    /// one in the guide has it.
    let schedules: [String: [Programme]]
    /// The same programmes by each guide channel's exact id, which a playlist's `tvg-id` names: "News-HD" and "news"
    /// share a key but are two channels.
    var exact: [String: [Programme]] = [:]
    public var isEmpty: Bool { schedules.isEmpty && exact.isEmpty }

    /// The channel's programmes: by its exact `tvg-id`/`tvg-name`, else by the key of that or of its name.
    public func schedule(for channel: Channel) -> [Programme]? {
        if let id = channel.guideID, let found = exact[id] { return found }
        for name in [channel.guideID, channel.name].compactMap({ $0 }) {
            if let found = schedules[Self.key(name)] { return found }
        }
        return nil
    }

    /// The keys (and exact ids) a guide's channels are looked up by, for the channels a playlist lists.
    public static func wanted(_ channels: [Channel]) -> Set<String> {
        var keys = Set<String>()
        for channel in channels {
            keys.insert(key(channel.name))
            if let id = channel.guideID { keys.insert(id); keys.insert(key(id)) }
        }
        return keys
    }

    /// One key for the ways playlists and guides write a channel's name: "CCTV-1 综合", "CCTV1 高清" and "cctv1" are
    /// one channel, as are "湖南卫视HD" and "湖南卫视".
    public static func key(_ name: String) -> String {
        let whole = (name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name).lowercased()
        // A picture size or a note in brackets is no part of the name: "CCTV-1 1080P" is CCTV1, not "CCTV11080", and
        // "Anhui TV (1080p) [Not 24/7]" is Anhui TV (#3810). A name that is nothing else keeps it.
        let plain = whole.replacingOccurrences(of: #"\[[^\]]*\]|(?<![a-z0-9])\d{3,4}[pi](?![a-z0-9])"#, with: " ", options: .regularExpression)
        let folded = plain.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) ? plain : whole
        var text = String(String.UnicodeScalarView(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "+" }))
        if text.hasPrefix("cctv") {
            let rest = text.dropFirst(4)
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty {
                let after = rest.dropFirst(digits.count).first
                return "cctv" + digits + (after == "+" || after == "k" ? String(after!) : "")
            }
        }
        var trimmed = true
        while trimmed {
            trimmed = false
            for suffix in ["高清", "超清", "标清", "蓝光", "频道", "fhd", "uhd", "hd", "4k", "8k"]
            where text.count > suffix.count && text.hasSuffix(suffix) {
                text.removeLast(suffix.count)
                trimmed = true
            }
        }
        return text
    }

    // MARK: XMLTV

    /// An XMLTV file (gzipped or not), keeping the programmes of the `wanted` channels (all when nil) that are on
    /// between `from` and `to`.
    public static func xmltv(_ data: Data, wanted: Set<String>?, from: Date, to: Date) throws -> ProgramGuide {
        let xml: Data
        if data.starts(with: [0x1F, 0x8B]) {
            guard let inflated = LoadedLivePlugin.inflate(data, format: "gzip") else { throw TVError.invalidConfiguration }
            xml = inflated
        } else {
            xml = data
        }
        let reader = XMLTVReader(wanted: wanted, from: from, to: to)
        let parser = XMLParser(data: xml)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        // A guide cut short (a dropped connection, a bad character near the end) keeps what was read.
        if !parser.parse(), reader.programmes.isEmpty { throw parser.parserError ?? TVError.invalidConfiguration }
        var schedules: [String: [Programme]] = [:], exact: [String: [Programme]] = [:]
        // In the guide's order, so the first of the channels that share a key keeps it, every time.
        for id in reader.order {
            guard let list = reader.programmes[id] else { continue }
            let keys = reader.channelKeys[id] ?? [key(id)]
            let sorted = closingGaps(list.sorted { $0.start < $1.start })
            if wanted?.contains(id) ?? true { exact[id] = sorted }
            for key in keys where schedules[key] == nil && (wanted?.contains(key) ?? true) { schedules[key] = sorted }
        }
        return ProgramGuide(schedules: schedules, exact: exact)
    }

    /// `20261114083000 +0800`, or a minute-precision stamp.
    static func xmltvDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard (1...2).contains(parts.count), let first = parts.first else { return nil }
        // Guides may attach the timezone directly to the stamp. A partial second, extra digits, or trailing
        // garbage is not another precision: the programme needs a full date, hour and minute.
        let digits = first.prefix { $0.isASCII && $0.isNumber }
        let attached = first.dropFirst(digits.count)
        guard digits.count == 12 || digits.count == 14, attached.isEmpty || parts.count == 1 else { return nil }
        let stamp = digits.utf8.map { Int($0) - 48 }
        func number(_ range: Range<Int>) -> Int { range.reduce(0) { $0 * 10 + stamp[$1] } }
        let year = number(0..<4), month = number(4..<6), day = number(6..<8)
        let hours = number(8..<10), minutes = number(10..<12)
        let seconds = stamp.count == 14 ? number(12..<14) : 0
        guard year > 0, (1...12).contains(month), (0..<24).contains(hours),
              (0..<60).contains(minutes), (0..<60).contains(seconds) else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let daysInMonth = switch month {
        case 2: leap ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
        guard (1...daysInMonth).contains(day) else { return nil }

        let zone = attached.isEmpty ? parts.dropFirst().first : attached
        var offset = 0 // XMLTV assumes UTC only when no timezone is specified.
        if let zone {
            switch zone.uppercased() {
            case "UTC", "GMT", "Z": break
            case "BST": offset = 3600 // XMLTV's DTD explicitly uses BST for +0100.
            default:
                guard zone.first == "+" || zone.first == "-" else { return nil }
                let sign = zone.first == "-" ? -1 : 1
                let value = Array(zone.utf8.dropFirst())
                func pair(_ i: Int) -> Int? {
                    guard (48...57).contains(value[i]), (48...57).contains(value[i + 1]) else { return nil }
                    return Int(value[i] - 48) * 10 + Int(value[i + 1] - 48)
                }
                let minute: Int?
                switch value.count {
                case 2: minute = 0
                case 4: minute = pair(2)
                case 5 where value[2] == 58: minute = pair(3) // +HH:MM, not a colon in any position.
                default: return nil
                }
                guard let hour = pair(0), let minute, hour <= 14, minute < 60,
                      hour < 14 || minute == 0 else { return nil }
                offset = sign * (hour * 60 + minute) * 60
            }
        }
        let days = daysFromCivil(year, month, day)
        return Date(timeIntervalSince1970: TimeInterval(days * 86_400 + hours * 3600 + minutes * 60 + seconds - offset))
    }

    /// Days from 1970-01-01 to a proleptic Gregorian date (Howard Hinnant's `days_from_civil`).
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    /// A programme without an end runs until the next one starts; the last one, an hour.
    static func closingGaps(_ sorted: [Programme]) -> [Programme] {
        sorted.indices.compactMap { index in
            let item = sorted[index]
            guard item.end == .distantFuture else { return item.end > item.start ? item : nil }
            let end = index + 1 < sorted.count ? sorted[index + 1].start : item.start.addingTimeInterval(3600)
            return end > item.start ? Programme(title: item.title, start: item.start, end: end) : nil
        }
    }

    // MARK: DIYP

    public static let chinaTime = TimeZone(identifier: "Asia/Shanghai")!

    /// `2026-11-14` in China's time zone (or `timeZone`).
    static func dayString(_ date: Date, timeZone: TimeZone = chinaTime) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1)
    }

    /// A DIYP answer, `{"epg_data": [{"start": "19:00", "end": "19:30", "title": "…"}]}`, for the day of `date` in
    /// China's time zone (or `timeZone`, whose daylight-saving days are kept).
    public static func diyp(_ data: Data, on date: Date, timeZone: TimeZone = chinaTime) -> [Programme] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["epg_data"] as? [[String: Any]] else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let midnight = calendar.startOfDay(for: date)
        func time(_ value: Any?) -> TimeInterval? {
            guard let text = value as? String else { return nil }
            let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count >= 2, (0...24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
            return TimeInterval(parts[0] * 3600 + parts[1] * 60)
        }
        var list: [Programme] = []
        for entry in entries {
            guard let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let start = time(entry["start"]) else { continue }
            // A wall-clock time of the day, also on a day that changes to or from daylight saving time.
            func clock(_ value: TimeInterval) -> Date {
                value == 86_400 ? calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight.addingTimeInterval(value)
                    : calendar.date(bySettingHour: Int(value) / 3600, minute: Int(value) % 3600 / 60, second: 0, of: midnight)
                        ?? midnight.addingTimeInterval(value)
            }
            let from = clock(start)
            var end = time(entry["end"]).map(clock) ?? .distantFuture
            // A programme that runs past midnight ends "the next day" at an earlier time.
            if end <= from { end = calendar.date(byAdding: .day, value: 1, to: end) ?? end.addingTimeInterval(86_400) }
            list.append(Programme(title: title, start: from, end: end))
        }
        return closingGaps(list.sorted { $0.start < $1.start })
    }
}

/// Reads `<channel>` names and `<programme>` entries as XMLParser goes, keeping only what's asked for, so a guide of
/// thousands of channels and a week of days doesn't stay in memory.
private final class XMLTVReader: NSObject, XMLParserDelegate {
    let wanted: Set<String>?
    let from: Date, to: Date
    /// The keys of each `<channel id>`'s id and display names.
    var channelKeys: [String: [String]] = [:]
    var programmes: [String: [Programme]] = [:]
    /// Channel ids in the order the guide first names them.
    private(set) var order: [String] = []
    private var named = Set<String>()
    private var kept: [String: Bool] = [:]
    private var channel: String?
    private var keys: [String] = []
    private var programme: (channel: String, start: Date, end: Date)?
    private var title: String?
    private var text = ""
    private var reading = false

    init(wanted: Set<String>?, from: Date, to: Date) { self.wanted = wanted; self.from = from; self.to = to }

    private func note(_ id: String) { if named.insert(id).inserted { order.append(id) } }

    private func keeps(_ id: String) -> Bool {
        if let known = kept[id] { return known }
        let keys = channelKeys[id] ?? [ProgramGuide.key(id)]
        let keep = wanted.map { wanted in wanted.contains(id) || keys.contains { wanted.contains($0) } } ?? true
        kept[id] = keep
        return keep
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch element {
        case "channel":
            channel = attributes["id"]
            keys = channel.map { [ProgramGuide.key($0)] } ?? []
        case "display-name" where channel != nil:
            text = ""; reading = true
        case "programme":
            guard let id = attributes["channel"], keeps(id), let start = ProgramGuide.xmltvDate(attributes["start"]) else { return }
            // A malformed explicit end is not an omitted end: don't invent a time for an invalid programme.
            let end: Date
            if let stop = attributes["stop"], !stop.allSatisfy(\.isWhitespace) {
                guard let parsed = ProgramGuide.xmltvDate(stop) else { return }
                end = parsed
            } else { end = .distantFuture }
            // Without an end, a programme that started over half a day before the window is long over.
            let over = end == .distantFuture ? start < from.addingTimeInterval(-43_200) : end <= from
            guard !over, start < to else { return }
            programme = (id, start, end); title = nil
        case "title" where programme != nil && title == nil:
            text = ""; reading = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if reading { text += string } }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        switch element {
        case "display-name" where channel != nil:
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { keys.append(ProgramGuide.key(name)) }
            reading = false
        case "channel":
            if let channel { channelKeys[channel] = keys; kept[channel] = nil; note(channel) }
            channel = nil; keys = []
        case "title" where programme != nil && title == nil:
            title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            reading = false
        case "programme":
            if let programme, let title, !title.isEmpty {
                programmes[programme.channel, default: []].append(Programme(title: title, start: programme.start, end: programme.end))
                note(programme.channel)
            }
            programme = nil; title = nil; reading = false
        default:
            break
        }
    }
}

/// Loads guides and keeps them a while, for the Live tab and the player (#802). XMLTV files are parsed here, off the
/// main thread. What was loaded is kept on disk too (`GuideStore`): a relaunch reads it there instead of asking again.
public actor ProgramGuides {
    public static let shared = ProgramGuides(store: GuideStore.shared)
    /// Kept by address and by the headers it was asked with (`GuideRequestContext`): a guide one account's
    /// credentials asked for never serves another account, while playlists that ask a guide the same way share it.
    /// A per-channel answer is kept per day too.
    private struct Key: Hashable { let url: URL; let headers: [String: String]; var day = "" }
    private struct Loaded { let guide: ProgramGuide; let wanted: Set<String>; let at: Date; let lookback: TimeInterval }
    private var guides: [Key: Loaded] = [:]
    private var loading: [Key: Task<Loaded, Error>] = [:]
    private var days: [Key: (programmes: [Programme], at: Date)] = [:]
    /// A per-channel request under way, and how many askers wait for it: it ends when the last of them leaves.
    private var loadingDays: [Key: (task: Task<[Programme]?, Never>, id: UUID, waiters: Int)] = [:]
    /// When a per-channel address that failed may be asked again.
    private var failures: [Key: Date] = [:]
    private let http: HTTPClient
    /// Guides list today and the next days; a few hours on, the programmes kept have moved on.
    private let lifetime: TimeInterval = 3 * 3600

    init(http: HTTPClient = HTTPClient(), store: GuideStore? = nil) { self.http = http; self.store = store }

    /// Where loaded guides are kept across launches; nil keeps them in memory only.
    private let store: GuideStore?

    /// The guide an earlier launch kept on disk for `key` (`GuideStore`), when it is fresh and covers the ask; kept in
    /// memory too.
    private func storedGuide(_ key: Key, wanted: Set<String>, lookback: TimeInterval) -> ProgramGuide? {
        guard let stored = store?.guide(key.url, headers: key.headers, wanted: wanted, lookback: lookback) else { return nil }
        if guides[key] == nil, guides.count >= 4, let oldest = guides.min(by: { $0.value.at < $1.value.at })?.key { guides[oldest] = nil }
        guides[key] = Loaded(guide: stored.guide, wanted: stored.wanted, at: stored.at, lookback: stored.lookback)
        return stored.guide
    }

    /// The XMLTV guide at `url`, for `channels`, asked with the headers `context` gives that address.
    public func guide(_ url: URL, for channels: [Channel], context: GuideRequestContext = .init()) async throws -> ProgramGuide {
        try Task.checkCancellation()
        let headers = context.headers(for: url), key = Key(url: url, headers: headers)
        let wanted = ProgramGuide.wanted(channels)
        let lookback = ProgramCatchup.lookback(for: channels)
        while let task = loading[key] {
            if let loaded = guides[key], loaded.wanted.isSuperset(of: wanted), loaded.lookback >= lookback,
               Date().timeIntervalSince(loaded.at) < lifetime { return loaded.guide }
            let loaded = try await task.value
            try Task.checkCancellation()
            if loaded.wanted.isSuperset(of: wanted), loaded.lookback >= lookback { return loaded.guide }
        }
        let kept = guides[key].flatMap { Date().timeIntervalSince($0.at) < lifetime ? $0 : nil }
        if let kept, kept.wanted.isSuperset(of: wanted), kept.lookback >= lookback {
            return kept.guide
        }
        // Another playlist sharing the guide asks for its channels too.
        let union = kept?.wanted.union(wanted) ?? wanted
        let history = max(lookback, kept?.lookback ?? 3600)
        if let stored = storedGuide(key, wanted: union, lookback: history) { return stored }
        let task = Task {
            defer { loading[key] = nil }
            let (data, _) = try await http.get(url, headers: headers, limit: 60_000_000)
            let now = Date()
            let guide = try await Task.detached(priority: .utility) {
                try ProgramGuide.xmltv(data, wanted: union, from: now.addingTimeInterval(-history), to: now.addingTimeInterval(30 * 3600))
            }.value
            let loaded = Loaded(guide: guide, wanted: union, at: now, lookback: history)
            if guides[key] == nil, guides.count >= 4, let oldest = guides.min(by: { $0.value.at < $1.value.at })?.key { guides[oldest] = nil }
            guides[key] = loaded
            store?.keep(loaded.guide, url: key.url, headers: key.headers, wanted: loaded.wanted, at: loaded.at, lookback: loaded.lookback)
            return loaded
        }
        loading[key] = task
        let loaded = try await task.value
        try Task.checkCancellation()
        return loaded.guide
    }

    /// Programmes on `date` (today by default) from a per-channel address; nil when the ask was cancelled. A failed
    /// ask isn't repeated for a few minutes, and answers with the day's earlier programmes, if any, meanwhile.
    public func schedule(_ address: GuideAddress, name: String, context: GuideRequestContext = .init(), on date: Date = Date()) async -> [Programme]? {
        guard !Task.isCancelled else { return nil }
        let now = Date(), zone = context.timeZone
        let day = ProgramGuide.dayString(date, timeZone: zone)
        if case let .perChannel(template) = address, !template.contains("{date}"), day != ProgramGuide.dayString(now, timeZone: zone) { return [] }
        guard let url = address.address(for: name, on: date, timeZone: zone) else { return [] }
        let headers = context.headers(for: url), key = Key(url: url, headers: headers, day: day + "|" + zone.identifier)
        if let kept = days[key], now.timeIntervalSince(kept.at) < lifetime { return kept.programmes }
        if let stored = store?.day(key.url, headers: key.headers, day: key.day) { return stored }
        if let retry = failures[key], now < retry { return days[key]?.programmes ?? [] }
        let task: Task<[Programme]?, Never>, id: UUID
        if let existing = loadingDays[key] {
            (task, id) = (existing.task, existing.id)
            loadingDays[key]?.waiters += 1
        } else {
            let fresh = UUID()
            task = Task {
                defer { if loadingDays[key]?.id == fresh { loadingDays[key] = nil } }
                return await loadDay(key, date: date, zone: zone)
            }
            id = fresh
            loadingDays[key] = (task, fresh, 1)
        }
        let result = await withTaskCancellationHandler { await task.value } onCancel: { Task { await self.leaveDay(key, id: id) } }
        return Task.isCancelled ? nil : result
    }

    /// An asker of a request under way was cancelled (its row scrolled away). Rows a list scrolls past must not each
    /// leave a request running: a long list would send hundreds at once, ahead of the rows now on screen.
    private func leaveDay(_ key: Key, id: UUID) {
        guard var entry = loadingDays[key], entry.id == id else { return }
        entry.waiters -= 1
        if entry.waiters > 0 { loadingDays[key] = entry } else { entry.task.cancel(); loadingDays[key] = nil }
    }

    private func loadDay(_ key: Key, date: Date, zone: TimeZone) async -> [Programme]? {
        let url = key.url
        do {
            let programmes = ProgramGuide.diyp(try await http.get(url, headers: key.headers).0, on: date, timeZone: zone)
            let now = Date()
            failures[key] = nil
            if days.count > 600 { days = days.filter { now.timeIntervalSince($0.value.at) < lifetime } }
            days[key] = (programmes, now)
            store?.keep(day: programmes, url: key.url, headers: key.headers, day: key.day, date: date, zone: zone, at: now)
            return programmes
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { return nil }
            let now = Date()
            if failures.count > 600 { failures = failures.filter { now < $0.value } }
            // Once per server, so a diagnostic log says why a guide stays empty (#3810), not once per channel.
            if !failures.keys.contains(where: { $0.url.host() == url.host() }) {
                Diagnostics.shared.record(.warning, "live", "guide not loaded host=\(url.host() ?? "-"): \(error.localizedDescription)")
            }
            failures[key] = now.addingTimeInterval(300)
            return days[key]?.programmes ?? []
        }
    }
}

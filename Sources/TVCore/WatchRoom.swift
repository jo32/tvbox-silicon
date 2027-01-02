import Foundation

// Watch Together (App/WatchTogether*.swift, Services/watch-room): what a room is, as its server sends it, and the
// connection to it. A title is only what it is called: everyone plays it from their own sources, or from the one the host
// lends the people they say yes to (`WatchShared`).

/// The title a room watches, by what it is called.
public struct WatchTitle: Codable, Hashable, Sendable {
    public var name: String
    public var year: Int?
    /// TMDB's, when the title is known there.
    public var tmdb: Int?
    /// `movie`, `tv`, or `live` for a live channel.
    public var kind: String?
    /// A live channel that is a streaming platform's public room (`huya-live://room/123`). A playlist's own address is
    /// never here: each viewer's playlists are asked for the channel by its name.
    public var room: String?
    public var original: String?
    public var poster: URL?
    public var backdrop: URL?
    public var season: Int?
    public var episode: Int?
    public var episodeName: String?

    public init(name: String, year: Int? = nil, tmdb: Int? = nil, kind: String? = nil, original: String? = nil, poster: URL? = nil,
                backdrop: URL? = nil, season: Int? = nil, episode: Int? = nil, episodeName: String? = nil) {
        self.name = name; self.year = year; self.tmdb = tmdb; self.kind = kind; self.original = original
        self.poster = Self.shareable(poster); self.backdrop = Self.shareable(backdrop)
        self.season = season; self.episode = episode; self.episodeName = episodeName
    }

    /// A live channel.
    public init(_ channel: Channel) {
        self.init(name: channel.name, kind: "live")
        if LiveCatalog.isRoomAddress(channel.url), let scheme = channel.url.scheme?.lowercased() { room = "\(scheme)://room/\(channel.url.lastPathComponent)" }
    }
    /// Live TV: everyone watches it as it is broadcast, so nothing is paused or wound back together.
    public var isLive: Bool { kind == "live" }
    /// Whether a channel of the viewer's own is the room's: the same platform room, or the same name as playlists write it.
    public func isChannel(_ channel: Channel) -> Bool {
        let other = WatchTitle(channel)
        if room != nil || other.room != nil { return room == other.room }
        return LiveChannelName.key(name) == LiveChannelName.key(channel.name)
    }

    /// Only TMDB's pictures: a source's own cover would tell everyone which source the host uses.
    /// TMDB answers at two names; the room's server and its web page know one.
    static func shareable(_ url: URL?) -> URL? {
        guard let url, ["images.tmdb.org", "image.tmdb.org"].contains(url.host()?.lowercased() ?? ""),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "https"; parts.host = "image.tmdb.org"; parts.query = nil; parts.fragment = nil
        return parts.url
    }

    /// The same title and the same episode, whatever each source calls it.
    public func isSame(as other: WatchTitle) -> Bool {
        if isLive || other.isLive { return isLive == other.isLive && room == other.room && (room != nil || LiveChannelName.key(name) == LiveChannelName.key(other.name)) }
        let work = tmdb != nil && other.tmdb != nil ? tmdb == other.tmdb && kind == other.kind : name == other.name
        return work && (season ?? 0) == (other.season ?? 0) && (episode ?? 0) == (other.episode ?? 0)
            && (episode != nil || (episodeName ?? "") == (other.episodeName ?? ""))
    }

    /// The same title on another episode.
    public func at(_ episode: Episode, in video: Video) -> WatchTitle {
        var title = self
        let line = video.episodes.filter { $0.flag == episode.flag }
        // A film's one "episode" is named after its quality (HD国语): nothing to tell anyone.
        guard line.count > 1 else { title.season = nil; title.episode = nil; title.episodeName = nil; return title }
        // A Bilibili video's parts, and the videos of its collection, go by their names: the numbers in them are anything.
        title.episode = BilibiliAPI.isVideo(video.id) ? nil : TMDBMatch.episodeNumber(episode.name)
        title.episodeName = title.episode == nil ? episode.name : nil
        // 第1期上, 第1期下 and 第1期纯享 are all number 1: by the number alone everyone watched a different one (#11980).
        if title.episode != nil, let cut = EpisodeCut(episode.name), !cut.isWhole { title.episode = nil; title.episodeName = cut.name }
        return title
    }

    /// Which of a source's episodes the room watches. Nil when the source doesn't have it.
    public func episode(in all: [Episode]) -> Episode? {
        // A source that keeps every season under one title has a line for each.
        let own = season.map { season in all.filter { SeasonTitles.parse($0.flag).season == season } } ?? []
        let episodes = own.isEmpty ? all : own
        guard let first = episodes.first else { return nil }
        guard episode != nil || episodeName != nil else { return first }
        if let episodeName, let same = episodes.first(where: { $0.name == episodeName }) { return same }
        guard let episode else {
            guard let wanted = episodeName.flatMap(EpisodeCut.init), !wanted.isWhole else { return nil }
            return episodes.first { EpisodeCut($0.name) == wanted }
        }
        let numbered = episodes.filter { TMDBMatch.episodeNumber($0.name) == episode }
        if !numbered.isEmpty {
            // The episode itself, else its first part; another cut of it is not what the others watch.
            return numbered.first { EpisodeCut($0.name)?.isWhole != false } ?? numbered.first { EpisodeCut($0.name)?.cut.isEmpty != false }
        }
        // A source that numbers nothing lists them in order.
        let line = episodes.filter { $0.flag == first.flag }
        guard !line.contains(where: { TMDBMatch.episodeNumber($0.name) != nil }) else { return nil }
        return episode >= 1 && episode <= line.count ? line[episode - 1] : nil
    }
}

/// Which part or cut of a numbered episode a source's name says, whatever else is in the name.
struct EpisodeCut: Equatable {
    let number: Int
    /// "1" 上, "2" 中, "3" 下, or "".
    let part: String
    /// 纯享, 加更…, or "" for the episode itself.
    let cut: String
    var isWhole: Bool { part.isEmpty && cut.isEmpty }
    /// The same in every room, so two sources' names for it are one title.
    var name: String { "第\(number)期" + (["1": "上", "2": "中", "3": "下"][part] ?? "") + cut }

    init?(_ name: String) {
        let drive = SubtitleMatch.driveFile(name), text = drive.note == nil ? name : drive.file
        guard let number = TMDBMatch.episodeNumber(name) else { return nil }
        self.number = number
        part = CatalogDanmakuMatcher.episodeQualifier(text)
        cut = CatalogDanmakuMatcher.episodeCut(text)
    }
}

/// The offset a viewer lined their copy up by, remembered on this device per title: the same copy's intro is the same
/// length next episode and next room, so it is kept by title and season, not by episode. Live has no offset to line up.
public struct WatchAheadMemory: Codable, Equatable, Sendable {
    public static let limit = 100
    public private(set) var offsets: [String: Double] = [:]
    /// Oldest first, so the least recently lined up goes when the memory is full.
    public private(set) var order: [String] = []
    public init() {}

    /// Nothing kept before (an older app never wrote this), or nothing readable: an empty memory, never a crash.
    public static func decoded(from data: Data?) -> WatchAheadMemory {
        guard let data, var memory = try? JSONDecoder().decode(WatchAheadMemory.self, from: data) else { return WatchAheadMemory() }
        memory.sanitize()
        return memory
    }
    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    public func ahead(for title: WatchTitle) -> Double { title.aheadKey.flatMap { offsets[$0] }.map(Self.clamped) ?? 0 }
    public mutating func remember(_ ahead: Double, for title: WatchTitle) {
        guard let key = title.aheadKey else { return }
        order.removeAll { $0 == key }
        guard ahead.isFinite, ahead != 0 else { offsets[key] = nil; return }
        offsets[key] = Self.clamped(ahead)
        order.append(key)
        while order.count > Self.limit { offsets[order.removeFirst()] = nil }
    }
    private mutating func sanitize() {
        offsets = offsets.filter { $0.value.isFinite && $0.value != 0 }.mapValues(Self.clamped)
        var seen = Set<String>()
        order = order.filter { offsets[$0] != nil && seen.insert($0).inserted }
        order += offsets.keys.filter { !order.contains($0) }.sorted()
        while order.count > Self.limit { offsets[order.removeFirst()] = nil }
    }
    private static func clamped(_ ahead: Double) -> Double { min(600, max(-600, ahead)) }
}

extension WatchTitle {
    /// Which title an offset is remembered for. TMDB's id when known, else the name as the room calls it; a title known
    /// one way one time and the other way the next simply starts at zero again, never at another title's offset.
    var aheadKey: String? {
        guard !isLive else { return nil }
        let parts = tmdb.map { ["tmdb", kind ?? "", String($0), String(season ?? 0)] }
            ?? ["name", kind ?? "", name, String(year ?? 0), String(season ?? 0)]
        return parts.joined(separator: "\u{1F}")
    }

    /// Match each line separately so a missing drive never changes the episode or crosses seasons.
    /// A borrowed subscription gets no drive grants, even when this viewer has signed in locally.
    public func guestEpisodes(in all: [Episode], lent: Bool, signedIn: (PreferredCloudLine) -> Bool) -> [Episode] {
        let lines = Dictionary(grouping: all, by: \.flag)
        var seen = Set<String>(), later: [Episode] = []
        let first: [Episode] = all.compactMap { item in
            let flag = item.flag
            guard seen.insert(flag).inserted, let line = lines[flag] else { return nil }
            if let season, let numbered = SeasonTitles.parse(flag).season, numbered != season { return nil }
            guard let match = episode(in: line) else { return nil }
            if let drive = PreferredCloudLine.provider(of: flag), ![.xunlei, .pan123, .tianyi, .mobile, .guangya].contains(drive) {
                if lent { return nil }
                // Not signed in here, but the source's own plugin may be: after the lines sure to play.
                if !signedIn(drive) { later.append(match); return nil }
            }
            return match
        }
        return first + later
    }
}

public struct WatchPerson: Codable, Hashable, Sendable, Identifiable {
    /// Where they are with the title. A status from a newer server reads as `choosing`.
    public enum Status: String, Codable, Sendable {
        case choosing, finding, ready, missing, watching, paused, buffering
        public init(from decoder: any Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .choosing
        }
    }
    public let id: String
    public var name: String
    public var avatar: URL?
    public var status: Status
    /// Their connection is gone, and their seat kept for a moment.
    public var away: Double?
    public var isAway: Bool { away != nil }

    public init(id: String, name: String, avatar: URL? = nil, status: Status = .choosing, away: Double? = nil) {
        self.id = id; self.name = name; self.avatar = avatar; self.status = status; self.away = away
    }
}

public struct WatchMessage: Codable, Hashable, Sendable, Identifiable {
    public let id: Int
    public let by: String
    public let name: String
    public let avatar: URL?
    public let text: String
    /// Milliseconds, on the server's clock.
    public let at: Double
    public init(id: Int, by: String, name: String, avatar: URL? = nil, text: String, at: Double) {
        self.id = id; self.by = by; self.name = name; self.avatar = avatar; self.text = text; self.at = at
    }
}

/// Where the picture is: `position` seconds at the moment `at` (milliseconds, on the server's clock).
public struct WatchPlay: Codable, Equatable, Sendable {
    public var playing: Bool
    public var position: Double
    public var at: Double
    public var by: String?
    public init(playing: Bool, position: Double, at: Double, by: String? = nil) {
        self.playing = playing; self.position = position; self.at = at; self.by = by
    }
    public func runs(at now: Double) -> Bool { playing && now >= at }
    public func position(at now: Double) -> Double { position + (playing ? max(0, now - at) / 1000 : 0) }
}

public struct WatchRoom: Codable, Equatable, Sendable {
    public static let seats = 10
    public static let textLimit = 300
    public let code: String
    /// Lets the people on a SharePlay call in without a Yingxia account. Never in a link.
    public let pass: String
    public var title: WatchTitle
    public var host: String
    public var tracks: WatchTracks?
    public var locked: Bool
    public var started: Bool
    public var play: WatchPlay
    public var people: [WatchPerson]
    public var messages: [WatchMessage]
    /// The host's subscription, for whoever doesn't have the title.
    public var shared: WatchShared?
    /// The room lets the host choose who gets it. An older server gives it to everyone, so nothing is lent there.
    public var canGrant: Bool?
    /// Who the host lends to; only the host is told.
    public var grants: [String]?

    public init(code: String, pass: String = "", title: WatchTitle, host: String, locked: Bool = false, started: Bool = false,
                play: WatchPlay = WatchPlay(playing: false, position: 0, at: 0), people: [WatchPerson], messages: [WatchMessage] = [], shared: WatchShared? = nil) {
        self.code = code; self.pass = pass; self.title = title; self.host = host; self.locked = locked; self.started = started
        self.play = play; self.people = people; self.messages = messages; self.shared = shared
    }

    /// The host first, then in the order they came.
    public var seated: [WatchPerson] { people.filter { $0.id == host } + people.filter { $0.id != host } }

    /// `K7PQ 2M9X`: read out or typed on another device.
    public static func spaced(_ code: String) -> String { code.count == 8 ? "\(code.prefix(4)) \(code.suffix(4))" : code }
    /// A room's code out of what someone typed or pasted: the code itself, or its link.
    public static func code(in text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("/"), let url = URL(string: text) {
            guard url.host()?.lowercased() == WatchRoomService.home.host() || url.scheme?.lowercased() == AppLink.scheme && url.host()?.lowercased() == "watch" else { return nil }
            text = url.lastPathComponent
        }
        let code = text.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        return code.wholeMatch(of: /[2-9A-HJKMNP-Z]{8}/) == nil ? nil : code
    }
    public var link: URL { Self.link(code) }
    public static func link(_ code: String) -> URL { WatchRoomService.home.appending(path: code) }
}

public enum WatchReaction: String, Codable, CaseIterable, Sendable {
    case heart, laugh, wow, cry, clap, fire
    public var emoji: String {
        switch self {
        case .heart: "❤️"
        case .laugh: "😂"
        case .wow: "😮"
        case .cry: "😭"
        case .clap: "👏"
        case .fire: "🔥"
        }
    }
}

/// Language and accessibility role only. A missing hint leaves the viewer's own choice alone.
public struct WatchTracks: Codable, Equatable, Sendable {
    public var audio: String?
    public var subtitles: String?

    public init(audio: String?, subtitles: String?) {
        self.audio = audio
        self.subtitles = subtitles
    }

    public static func hint(_ option: TrackLabel.Option) -> String? {
        guard let language = option.language else { return nil }
        let parts = TrackLanguage.parts(language)
        let tag = parts.base + (parts.variant.map { "-" + $0 } ?? "")
        guard parts.base != "und", tag.wholeMatch(of: /[a-z]{2,3}(-[a-z]{2,4})?/) != nil else { return nil }
        return tag + ":" + String(option.kind.rawValue)
    }

    public static func match(_ hint: String, in options: [TrackLabel.Option]) -> Int? {
        let fields = hint.split(separator: ":")
        guard fields.count == 2, let kind = Int(fields[1]) else { return nil }
        let tags = options.map { option -> String? in
            guard option.kind.rawValue == kind, let tag = self.hint(option) else { return nil }
            return String(tag.prefix { $0 != ":" })
        }
        return TrackLanguage.candidates(String(fields[0]), among: tags).first
    }
}

public enum WatchEvent: Equatable, Sendable {
    case hello(you: String, room: WatchRoom)
    case people([WatchPerson], host: String)
    case start(WatchPlay)
    case play(WatchPlay, seek: Bool)
    case title(WatchTitle, WatchPlay)
    case chat(WatchMessage)
    case react(by: String, WatchReaction)
    case tracks(WatchTracks)
    case lock(Bool)
    /// `off`: its owner took it back, so nobody goes on with it.
    case shared(WatchShared?, off: Bool, grants: [String]?)

    private struct Wire: Decodable {
        let type: String
        var you: String?, room: WatchRoom?, people: [WatchPerson]?, host: String?, play: WatchPlay?, seek: Bool?, title: WatchTitle?
        var tracks: WatchTracks?
        var message: WatchMessage?, by: String?, reaction: String?, locked: Bool?, sent: Double?, now: Double?
        var shared: WatchShared?, off: Bool?, grants: [String]?
    }
    /// The server's own clock, when the message carries it.
    static func read(_ text: String) -> (event: WatchEvent?, sent: Double?, now: Double?)? {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)) else { return nil }
        let event: WatchEvent? = switch wire.type {
        case "hello": wire.you.flatMap { you in wire.room.map { .hello(you: you, room: $0) } }
        case "people": wire.people.flatMap { people in wire.host.map { .people(people, host: $0) } }
        case "start": wire.play.map { .start($0) }
        case "play": wire.play.map { .play($0, seek: wire.seek ?? false) }
        case "title": wire.title.flatMap { title in wire.play.map { .title(title, $0) } }
        case "chat": wire.message.map { .chat($0) }
        case "react": wire.by.flatMap { by in wire.reaction.flatMap(WatchReaction.init).map { .react(by: by, $0) } }
        case "tracks": wire.tracks.map { .tracks($0) }
        case "lock": wire.locked.map { .lock($0) }
        case "shared": .shared(wire.shared, off: wire.off ?? false, grants: wire.grants)
        default: nil
        }
        return (event, wire.type == "time" ? wire.sent : nil, wire.now)
    }
}

public enum WatchCommand: Sendable {
    case status(WatchPerson.Status), start(position: Double), play(playing: Bool, position: Double, seek: Bool), title(WatchTitle)
    case chat(String), react(WatchReaction), lock(Bool), host(String), remove(String), leave, time(Double)
    case tracks(WatchTitle, WatchTracks)
    /// Nil takes it back. Only the people the host said yes to get the subscription in it.
    case share(WatchShared?)
    /// Yes to one person; nil takes it back from them.
    case grant(String, WatchShared?)

    private struct Wire: Encodable {
        let type: String
        var tracks: WatchTracks?
        var status: String?, position: Double?, playing: Bool?, seek: Bool?, title: WatchTitle?, text: String?, reaction: String?
        var locked: Bool?, person: String?, sent: Double?, shared: WatchShared?, granted: Bool?
    }
    var text: String {
        let wire: Wire = switch self {
        case .tracks(let title, let tracks): Wire(type: "tracks", tracks: tracks, title: title)
        case .status(let status): Wire(type: "status", status: status.rawValue)
        case .start(let position): Wire(type: "start", position: position)
        case .play(let playing, let position, let seek): Wire(type: "play", position: position, playing: playing, seek: seek)
        case .title(let title): Wire(type: "title", title: title)
        case .chat(let text): Wire(type: "chat", text: text)
        case .react(let reaction): Wire(type: "react", reaction: reaction.rawValue)
        case .lock(let locked): Wire(type: "lock", locked: locked)
        case .host(let person): Wire(type: "host", person: person)
        case .remove(let person): Wire(type: "remove", person: person)
        case .leave: Wire(type: "leave")
        case .share(let shared): Wire(type: "share", shared: shared, granted: shared == nil ? nil : true)
        case .grant(let person, let shared): Wire(type: "grant", person: person, shared: shared)
        case .time(let sent): Wire(type: "time", sent: sent)
        }
        return (try? JSONEncoder().encode(wire)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// How far the server's clock is from this device's, from the answer that came back fastest: the less time it was on its
/// way, the less it can be off.
public struct WatchClock: Equatable, Sendable {
    public private(set) var offset: Double = 0
    private var best = Double.infinity
    public init() {}
    /// All in milliseconds: when it was asked, what the server's clock said, and when the answer came.
    public mutating func heard(sent: Double, server: Double, received: Double) {
        let trip = received - sent
        guard trip >= 0 else { return }
        // The clocks drift apart: an old answer slowly stops being the best one.
        best *= 1.15
        guard trip <= best else { return }
        best = trip
        offset = server - (sent + received) / 2
    }
    /// The first message only says when it was sent.
    mutating func greeted(server: Double, received: Double) { if best == .infinity { offset = server - received } }
    public func now(_ date: Date = Date()) -> Double { date.timeIntervalSince1970 * 1000 + offset }
}

public enum WatchRoomService {
    public static var home: URL {
        #if DEBUG
        // Services/watch-room/test/serve.mjs.
        if let text = UserDefaults.standard.string(forKey: "qaWatchRooms"), let url = URL(string: text) { return url }
        #endif
        return URL(string: "https://yingxia-watch.getmegaportal.com")!
    }

    public enum Failure: LocalizedError, Equatable {
        case signedOut, full, removed, gone, tooMany, unavailable, replaced
        public var errorDescription: String? {
            switch self {
            case .signedOut: L10n.text("You've been signed out. Sign in again.")
            case .full: L10n.text("This room is full. Ten people can watch together.")
            case .removed: L10n.text("The host removed you from this room.")
            case .gone: L10n.text("This room has closed. Ask for a new link, or start a room of your own.")
            case .tooMany: L10n.text("Too many tries. Wait a minute and try again.")
            case .replaced: L10n.text("This seat is open in another window.")
            case .unavailable: L10n.text("Couldn't reach the room. Check your connection and try again.")
            }
        }
        /// Trying again changes nothing.
        var isFinal: Bool { self != .unavailable && self != .tooMany }
        init(status: Int?) {
            self = switch status {
            case 401: .signedOut
            case 403: .removed
            case 404: .gone
            case 409: .full
            case 429: .tooMany
            default: .unavailable
            }
        }
    }

    /// A new room, and who may come into it without an account: the people on a call with the host.
    public struct Made: Decodable, Sendable { public let code: String, pass: String }

    public static func create(_ title: WatchTitle, session: String, device: String) async throws -> Made {
        struct Body: Encodable { let title: WatchTitle }
        var request = URLRequest(url: home.appending(path: "v1/rooms"), timeoutInterval: 20)
        request.httpMethod = "POST"
        ServerPass.signIfOurs(&request)
        request.setValue("Bearer " + session, forHTTPHeaderField: "Authorization")
        request.setValue(device, forHTTPHeaderField: "X-Room-Device")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(title: title))
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch is CancellationError { throw CancellationError() } catch { throw Failure.unavailable }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200, let made = try? JSONDecoder().decode(Made.self, from: data) else { throw Failure(status: status) }
        return made
    }
}

/// Who comes in: someone signed in, or someone on a SharePlay call with the room's pass.
public enum WatchEntry: Sendable, Equatable {
    case session(String)
    case guest(pass: String, name: String)
}

/// Keeps one connection open to a room, and opens it again when the network drops it.
@MainActor public final class WatchConnection {
    public enum State: Equatable, Sendable { case connecting, connected, reconnecting, failed(WatchRoomService.Failure) }
    public private(set) var state = State.connecting { didSet { if state != oldValue { onState?(state) } } }
    public private(set) var clock = WatchClock()
    public var onState: ((State) -> Void)?
    public var onEvent: ((WatchEvent) -> Void)?

    private let request: URLRequest
    private var running: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var pause: Task<Void, Never>?
    private var heard = false

    public init(code: String, entry: WatchEntry, device: String, base: URL = WatchRoomService.home) {
        var request = URLRequest(url: base.appending(path: "v1/rooms/\(code)/socket"), timeoutInterval: 20)
        request.setValue(device, forHTTPHeaderField: "X-Room-Device")
        switch entry {
        case .session(let token): request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        case .guest(let pass, let name):
            request.setValue(pass, forHTTPHeaderField: "X-Room-Pass")
            request.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "", forHTTPHeaderField: "X-Room-Name")
        }
        self.request = request
    }

    public func start() {
        guard running == nil else { return }
        running = Task { [weak self] in
            var tries = 0
            while !Task.isCancelled {
                guard let (talked, ending) = await self?.connect(), !Task.isCancelled else { return }
                guard let self else { return }
                if let ending, ending.isFinal { self.state = .failed(ending); return }
                tries = talked ? 0 : tries + 1
                // Never in yet: say so instead of trying for ever behind a spinner.
                if !self.wasIn, tries >= 3 { self.state = .failed(ending ?? .unavailable); return }
                self.state = self.wasIn ? .reconnecting : .connecting
                let wait = Task { _ = try? await Task.sleep(for: .seconds(min(15, pow(2, Double(tries)) * 0.5) * .random(in: 0.8...1.2))) }
                self.pause = wait
                await wait.value
            }
        }
    }
    private var wasIn = false

    /// The app is back in front, perhaps after minutes asleep: don't wait out the pause, or a dead connection.
    public func wake() {
        pause?.cancel()
        guard let socket, state == .connected else { return }
        heard = false
        Task {
            try? await socket.send(.string("ping"))
            try? await Task.sleep(for: .seconds(4))
            if !heard, self.socket === socket { socket.cancel(with: .goingAway, reason: nil) }
        }
    }

    public func send(_ command: WatchCommand) {
        guard let socket else { return }
        Task { try? await socket.send(.string(command.text)) }
    }

    /// Says goodbye, so the seat is free at once.
    public func leave() {
        running?.cancel(); running = nil
        pause?.cancel()
        onEvent = nil; onState = nil
        guard let socket else { return }
        self.socket = nil
        Task {
            try? await socket.send(.string(WatchCommand.leave.text))
            try? await Task.sleep(for: .seconds(1))
            socket.cancel(with: .normalClosure, reason: nil)
        }
    }

    private static func moment() -> Double { Date().timeIntervalSince1970 * 1000 }

    private func connect() async -> (talked: Bool, ending: WatchRoomService.Failure?) {
        var request = request
        ServerPass.signIfOurs(&request)
        // Signed as https; a WebSocket has a scheme of its own.
        if let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = parts.scheme == "http" ? "ws" : "wss"
            request.url = parts.url
        }
        let socket = URLSession.shared.webSocketTask(with: request)
        self.socket = socket
        socket.resume()
        var talked = false
        // Says it is still here, which the room answers in its sleep.
        let pulse = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { return }
                heard = false
                guard (try? await socket.send(.string("ping"))) != nil else { return }
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { return }
                if !heard { return socket.cancel(with: .goingAway, reason: nil) }
            }
        }
        // What time it is there: a few quick questions, then one now and then.
        let timing = Task {
            var asked = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: asked < 5 ? .milliseconds(200) : .seconds(90))
                if Task.isCancelled { return }
                if talked { asked += 1; try? await socket.send(.string(WatchCommand.time(Self.moment()).text)) }
            }
        }
        defer { pulse.cancel(); timing.cancel(); socket.cancel(with: .goingAway, reason: nil) }
        while !Task.isCancelled, let message = try? await socket.receive() {
            guard self.socket === socket else { return (talked, nil) }
            heard = true
            let received = Self.moment()
            guard case .string(let text) = message, let (event, sent, now) = WatchEvent.read(text) else { continue }
            if let sent, let now { clock.heard(sent: sent, server: now, received: received) }
            guard let event else { continue }
            if case .hello = event {
                if let now { clock.greeted(server: now, received: received) }
                talked = true; wasIn = true; state = .connected
            }
            onEvent?(event)
        }
        if self.socket === socket { self.socket = nil }
        switch socket.closeCode.rawValue {
        case 4003: return (talked, .removed)
        case 4004: return (talked, .gone)
        // The same account came in again from this device.
        case 4000: return (talked, .replaced)
        default: return (talked, talked ? nil : WatchRoomService.Failure(status: (socket.response as? HTTPURLResponse)?.statusCode))
        }
    }
}

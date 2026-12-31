import Foundation

/// Holidays the app dresses up for, published with the website (`website/public/festivals.json`) as messages are.
/// While one is on, the app wears its colour theme and decorations, and its Holidays tab (or a Watch Now row) shows the
/// live channels, films, songs and subscriptions it picks. Nothing is added without the viewer: a subscription is only
/// offered, and channels and songs are found on the viewer's own playlists and the music catalogs the app plays from.
public struct FestivalFeed: Codable, Sendable, Equatable {
    public static let address = URL(string: "https://yingxia.getmegaportal.com/festivals.json")!
    public var festivals: [Festival]
    /// Tabs that show a page of the website: a yearly review, an activity. Builds from before them skip the key.
    public var tabs: [WebTab]
    public init(festivals: [Festival], tabs: [WebTab] = []) { self.festivals = festivals; self.tabs = tabs }

    /// A tab of the app that shows a web page, or one of the app's own, while it is on. Apple TV has
    /// no web view: there only `yearInReview` shows.
    public struct WebTab: Codable, Sendable, Equatable, Identifiable, FeedAudience {
        /// Never reuse one: where the viewer moved the tab, that they hid it and that they opened it are remembered by it.
        public var id: String
        public var title: LocalizedText
        /// The page, over https.
        public var url: String?
        /// One of the app's own pages in place of `url`: `yearInReview`. A build that doesn't know it shows `url`, or no tab.
        public var page: String?
        /// `sparkles`, `calendar`, `star`, `party`, `gift` or `megaphone`; anything else is `sparkles`.
        public var icon: String?
        /// Where it goes until the viewer moves it: `first`, `last` or `more` (the end of a sidebar). More without it.
        public var place: String?
        /// Whether the page may ask who is signed in. Only ever answered to this website's own pages (`mayAskWho`).
        public var identity: Bool?
        public var platforms: [String]?
        public var channels: [String]?
        public var minVersion: String?
        public var maxVersion: String?
        public var minBuild: Int?
        public var maxBuild: Int?
        public var start: String?
        public var end: String?

        /// The viewer's year, which the app puts together itself (App/RecapViews.swift).
        public var isYearInReview: Bool { page == "yearInReview" }

        /// The page's address; nil when it isn't one the app opens. `local` also takes a test server on this
        /// machine or its network (a phone testing pages from a Mac).
        public func address(local: Bool = false) -> URL? {
            guard let address = url.flatMap(URL.init(string:)), let host = address.host(), !host.isEmpty, address.user() == nil else { return nil }
            if address.scheme == "https" { return address }
            return local && address.scheme == "http" && Self.isNearby(host) ? address : nil
        }

        /// 127.0.0.1 or a private IPv4 address.
        private static func isNearby(_ host: String) -> Bool {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
            guard parts.count == 4, let first = parts[0], let second = parts[1], parts[2] != nil, parts[3] != nil else { return false }
            return host == "127.0.0.1" || first == 10 || (first == 192 && second == 168) || (first == 172 && (16...31).contains(second))
        }

        /// Whether the page at `scheme`://`host`:`port` (0: the scheme's own) may learn who is signed in: the feed says so
        /// for this tab, and it is this website itself. A page the tab moved on to, or any other site, never may.
        public func mayAskWho(scheme: String, host: String, port: Int, local: Bool = false) -> Bool {
            guard identity == true, let address = address(local: local), address.host() == host else { return false }
            if scheme == "https", port == 0 || port == 443 { return host == FestivalFeed.address.host() }
            return local && scheme == "http" && host == "127.0.0.1" && address.port == port
        }
    }

    /// The tabs on now for `build`, at most `limit`, in the feed's order.
    public func tabs(for build: MessageFeed.Build, at now: Date = Date(), limit: Int = 3, local: Bool = false) -> [WebTab] {
        Array(tabs.filter { $0.applies(to: build, at: now) && ($0.isYearInReview || $0.address(local: local) != nil) }.prefix(limit))
    }

    /// A holiday this build knows how to draw. A style added later is skipped by older builds, not a broken feed.
    public enum Style: String, Codable, Sendable, CaseIterable {
        case christmas, newYear, springFestival
    }

    public struct TelegramInvite: Codable, Sendable, Equatable {
        public var title: LocalizedText
        public var message: LocalizedText
        public var action: LocalizedText
    }

    public struct Festival: Codable, Sendable, Equatable, Identifiable, FeedAudience {
        /// Never reuse one: hiding the picks and turning the holiday's theme off are remembered by it.
        public var id: String
        public var style: Style
        /// The greeting ("Merry Christmas") and a line under it.
        public var title: LocalizedText
        public var subtitle: LocalizedText?
        /// Clips at the top of the holiday's page (the app's mascot celebrating), played muted one after another.
        public var heroes: [Hero]?
        /// The page's own look: a clip behind it and an animation over its top. Without it the page has the style's scene.
        public var scene: Scene?
        /// The greeting as artwork, in place of `title`'s text (which stays for VoiceOver and older builds).
        public var titleImage: TitleImage?
        /// The page's colours; each one left out keeps the app's.
        public var colors: Colors?
        /// An invitation above the holiday's picks. The app supplies the group's address.
        public var telegramInvite: TelegramInvite?
        /// The holiday's look on the rest of the app, away from its own page. Without it the app's defaults apply.
        public var appTheme: AppTheme?
        /// Films and shows for the holiday, as TMDB titles: they open on Discover's page, which finds them on the
        /// viewer's sources.
        public var picks: [Pick]?
        /// Live channels for the holiday, found by name in the viewer's own live playlists.
        public var live: [LiveChannel]?
        /// Songs for the holiday, found by name with the music catalogs the app plays from.
        public var music: [Song]?
        /// Subscriptions offered for the holiday (video, live, music, books: whatever Add Subscription takes).
        public var subscriptions: [Offer]?
        public var platforms: [String]?
        public var channels: [String]?
        public var minVersion: String?
        public var maxVersion: String?
        public var minBuild: Int?
        public var maxBuild: Int?
        /// Required: a holiday always ends. ISO 8601 times or dates, as messages take.
        public var start: String?
        public var end: String?

        public init(id: String, style: Style, title: LocalizedText, subtitle: LocalizedText? = nil, heroes: [Hero]? = nil, picks: [Pick]? = nil,
                    live: [LiveChannel]? = nil, music: [Song]? = nil, subscriptions: [Offer]? = nil, platforms: [String]? = nil, channels: [String]? = nil, start: String?, end: String?) {
            self.id = id; self.style = style; self.title = title; self.subtitle = subtitle; self.heroes = heroes; self.picks = picks
            self.live = live; self.music = music
            self.subscriptions = subscriptions; self.platforms = platforms; self.channels = channels
            self.start = start; self.end = end
        }
    }

    /// The holiday's look on the app's other pages: its colour theme with ornaments over page backgrounds, and a snowfall
    /// (confetti, sparks) over Watch Now once a launch. The Holidays page keeps its own look either way, and Settings ›
    /// Color Theme › Holiday Themes still lets each viewer switch it on or off.
    public struct AppTheme: Codable, Sendable, Equatable {
        /// Where it is on unless the viewer changed Holiday Themes: `ios` (iPhone and iPad), `tvos`, `macos`. An empty
        /// list means nowhere. Without it: everywhere but the Mac.
        public var platforms: [String]?
        /// The still flakes, sparkles or diamonds over page backgrounds (default true).
        public var ornaments: Bool?
        /// The fall over Watch Now once a launch (default true).
        public var snowfall: Bool?

        public init(platforms: [String]? = nil, ornaments: Bool? = nil, snowfall: Bool? = nil) {
            self.platforms = platforms; self.ornaments = ornaments; self.snowfall = snowfall
        }

        /// Whether `platform` wears it by default, or nil when the feed leaves that to the app.
        public func worn(on platform: String) -> Bool? { platforms.map { $0.contains(platform) } }

        public static let platformNames: Set<String> = ["ios", "tvos", "macos"]
    }

    /// A clip at the top of the holiday's page, as Discover's hero shows a trailer: an MP4 (H.264 or HEVC) on our own
    /// site, downloaded once and looped muted until the next clip; the viewer can turn its sound on.
    public struct Hero: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        /// A 16:9 clip: Apple TV, the Mac, iPad, and phones held sideways.
        public var video: URL
        /// An upright clip (9:16 or 2:3) for phones held upright; without one they show the middle of `video`.
        public var portraitVideo: URL?
        /// Shown over the clip, in place of the holiday's greeting and its line.
        public var title: LocalizedText?
        public var subtitle: LocalizedText?

        public init(id: String, video: URL, portraitVideo: URL? = nil, title: LocalizedText? = nil, subtitle: LocalizedText? = nil) {
            self.id = id; self.video = video; self.portraitVideo = portraitVideo; self.title = title; self.subtitle = subtitle
        }

        /// The clip for a picture `upright` (taller than wide) or not.
        public func video(upright: Bool) -> URL { upright ? portraitVideo ?? video : video }
    }

    /// The holiday's own look for its page. Every part is optional: what's missing falls back to the style's drawn scene.
    public struct Scene: Codable, Sendable, Equatable {
        /// Loops behind the whole page, filling the screen (16:9); the rows scroll over it.
        public var background: Media?
        /// The same for phones held upright (9:16); without it they show the middle of `background`.
        public var backgroundPortrait: Media?
        /// Loops over the page's top (ornaments hanging in), transparent around them: as wide as the page, at the clip's
        /// own shape, scrolling away with the hero.
        public var overlay: Media?
        public var overlayPortrait: Media?
        /// A landscape composition with extra headroom for the Mac's taller cover.
        public var overlayMac: Media?
        /// What drifts over the page: `snow`, `glitter`, `embers` or `none`. Without it, the style's own.
        public var weather: String?

        public init(background: Media? = nil, backgroundPortrait: Media? = nil, overlay: Media? = nil, overlayPortrait: Media? = nil,
                    overlayMac: Media? = nil, weather: String? = nil) {
            self.background = background; self.backgroundPortrait = backgroundPortrait
            self.overlay = overlay; self.overlayPortrait = overlayPortrait; self.overlayMac = overlayMac; self.weather = weather
        }

        public func background(upright: Bool) -> Media? { upright ? backgroundPortrait ?? background : background }
        public func overlay(upright: Bool) -> Media? { upright ? overlayPortrait ?? overlay : overlay }
    }

    /// A looping clip on our own site and its still.
    public struct Media: Codable, Sendable, Equatable {
        /// What the app plays: MP4 or MOV, H.264 or HEVC; HEVC with alpha for an overlay (Apple's players don't play WebM).
        public var video: URL?
        /// The same clip as WebM (VP9, with alpha for an overlay) for the website and other players; the app doesn't read it.
        public var webm: URL?
        /// The clip's first frame (JPEG, or PNG with transparency for an overlay): shown until the clip plays, with Reduce
        /// Motion, and on Watch Now's card.
        public var poster: URL?
        /// The clip's size in pixels, for its shape.
        public var width: Int?
        public var height: Int?

        public init(video: URL? = nil, webm: URL? = nil, poster: URL? = nil, width: Int? = nil, height: Int? = nil) {
            self.video = video; self.webm = webm; self.poster = poster; self.width = width; self.height = height
        }

        /// Width over height, when both are given.
        public var aspect: Double? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return Double(width) / Double(height)
        }
    }

    /// The greeting as a picture (a transparent PNG), one for every language or one for each.
    public struct TitleImage: Codable, Sendable, Equatable {
        /// An address, or addresses by language as texts are (`{"en": ..., "zh-Hans": ...}`).
        public var url: LocalizedText
        public var width: Int?
        public var height: Int?

        public init(url: LocalizedText, width: Int? = nil, height: Int? = nil) { self.url = url; self.width = width; self.height = height }

        /// The picture for the app's language (or `language`), else the English one.
        public func address(language: String? = nil) -> URL? { URL(string: url.text(language: language)) }

        public var aspect: Double? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return Double(width) / Double(height)
        }
    }

    /// The page's colours as `#RRGGBB` or `#RRGGBBAA`.
    public struct Colors: Codable, Sendable, Equatable {
        /// Buttons and highlights: Play All, Add, focus.
        public var accent: String?
        /// Under the background clip while it loads, and the veil over it that deepens as the rows scroll up.
        public var background: String?
        public var text: String?
        /// Lines under titles: the greeting's subtitle.
        public var secondaryText: String?
        /// The greeting's text in this colour instead of metal, when there's no `titleImage`.
        public var title: String?
        /// The glow around the greeting.
        public var titleGlow: String?

        public init(accent: String? = nil, background: String? = nil, text: String? = nil, secondaryText: String? = nil,
                    title: String? = nil, titleGlow: String? = nil) {
            self.accent = accent; self.background = background; self.text = text; self.secondaryText = secondaryText
            self.title = title; self.titleGlow = titleGlow
        }

        /// Every colour given, for checking the feed.
        public var all: [String] { [accent, background, text, secondaryText, title, titleGlow].compactMap { $0 } }

        /// `#RRGGBB` or `#RRGGBBAA` as red, green, blue and opacity, 0...1; nil for anything else.
        public static func rgba(_ hex: String) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
            let digits = hex.trimmingCharacters(in: .whitespaces)
            guard digits.hasPrefix("#"), digits.count == 7 || digits.count == 9,
                  digits.dropFirst().allSatisfy(\.isHexDigit), let value = UInt64(digits.dropFirst(), radix: 16) else { return nil }
            let full = digits.count == 7 ? value << 8 | 0xFF : value
            return (Double(full >> 24 & 0xFF) / 255, Double(full >> 16 & 0xFF) / 255, Double(full >> 8 & 0xFF) / 255, Double(full & 0xFF) / 255)
        }
    }

    public struct Pick: Codable, Sendable, Equatable, Identifiable {
        public var tmdb: Int
        public var type: TMDBMatch.MediaType
        public var title: LocalizedText
        public var year: Int?
        public var poster: URL?
        public var backdrop: URL?
        public var id: String { "\(type.rawValue):\(tmdb)" }

        public init(tmdb: Int, type: TMDBMatch.MediaType, title: LocalizedText, year: Int? = nil, poster: URL? = nil, backdrop: URL? = nil) {
            self.tmdb = tmdb; self.type = type; self.title = title; self.year = year; self.poster = poster; self.backdrop = backdrop
        }

        /// What Discover's page opens with; it loads the rest (overview, cast, seasons) itself.
        public var catalogItem: TMDBCatalog.Item {
            TMDBCatalog.Item(id: tmdb, mediaType: type, name: title.text(), originalName: title.text(language: "en"), year: year,
                             overview: "", poster: poster, backdrop: backdrop, rating: nil, genreIDs: [])
        }
    }

    /// A channel the holiday is on (a gala, a countdown): named as playlists name it, and played from the first of the
    /// viewer's playlists that has it, or from `url` when the feed gives one and none has it.
    public struct LiveChannel: Codable, Sendable, Equatable, Identifiable {
        /// "CCTV-1", "湖南卫视".
        public var name: String
        /// Other names playlists give it ("CCTV1", "中央一套").
        public var aliases: [String]?
        public var url: URL?
        public var logo: URL?
        public var id: String { name }

        public init(name: String, aliases: [String]? = nil, url: URL? = nil, logo: URL? = nil) {
            self.name = name; self.aliases = aliases; self.url = url; self.logo = logo
        }

        /// Whether a playlist's channel is this one: one of its names, case, width, spaces and dashes aside, alone or
        /// followed by anything but a digit. "CCTV-1 综合" and "cctv1 HD" are CCTV-1; "CCTV-13" isn't.
        public func matches(_ channel: String) -> Bool {
            let found = Self.key(channel)
            return ([name] + (aliases ?? [])).contains { name in
                let key = Self.key(name)
                guard !key.isEmpty, found.hasPrefix(key) else { return false }
                return found.dropFirst(key.count).first.map { !$0.isNumber } ?? true
            }
        }

        static func key(_ name: String) -> String {
            let half = name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name
            return String(half.lowercased().filter { !" -_·.\u{3000}".contains($0) })
        }
    }

    /// A song for the holiday, matched by title and artist as an imported playlist's songs are.
    public struct Song: Codable, Sendable, Equatable, Identifiable {
        public var title: String
        public var artists: [String]
        public var album: String?
        /// Shown until the song is found; the catalog's cover after that.
        public var cover: URL?
        public var id: String { ([title] + artists).joined(separator: "|") }

        public init(title: String, artists: [String], album: String? = nil, cover: URL? = nil) {
            self.title = title; self.artists = artists; self.album = album; self.cover = cover
        }

        public var importSong: MusicImportSong { MusicImportSong(title: title, artists: artists, album: album) }
    }

    public struct Offer: Codable, Sendable, Equatable, Identifiable {
        public var name: LocalizedText
        /// The subscription's address, as typed into Add Subscription.
        public var url: String
        public var note: LocalizedText?
        /// `direct` or `appstore`, as messages take; nil means both.
        public var channels: [String]?
        public var id: String { url }

        public init(name: LocalizedText, url: String, note: LocalizedText? = nil, channels: [String]? = nil) {
            self.name = name; self.url = url; self.note = note; self.channels = channels
        }

        public func offered(to build: MessageFeed.Build) -> Bool {
            channels.map { $0.contains(build.appStore ? "appstore" : "direct") } ?? true
        }
    }

    /// The holiday on now for `build`: the first in the feed's order. One without an end never shows.
    public func current(for build: MessageFeed.Build, at now: Date = Date()) -> Festival? {
        festivals.first { $0.end != nil && $0.applies(to: build, at: now) }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        festivals = try values.decode([Lenient<Festival>].self, forKey: .festivals).compactMap(\.value)
        // Anything wrong with the tabs leaves the holidays as they are.
        tabs = ((try? values.decodeIfPresent([Lenient<WebTab>].self, forKey: .tabs)) ?? nil)?.compactMap(\.value) ?? []
    }

    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// Reads the feed, or only learns that the copy `known` names is still current (304, no body).
    public static func fetch(_ url: URL = address, ifChangedFrom known: MessageFeed.Validator? = nil,
                             session: URLSession = .shared) async throws -> FeedFile<FestivalFeed>.Fetched {
        try await FeedFile<FestivalFeed>.fetch(url, ifChangedFrom: known, session: session)
    }
}

/// Who a feed entry is for and when: messages and holidays aim the same way.
public protocol FeedAudience {
    /// Values of `ReleaseFeed.platform`; nil means every platform.
    var platforms: [String]? { get }
    /// `direct` (downloads and sideloading) or `appstore` (App Store and TestFlight); nil means both.
    var channels: [String]? { get }
    /// Inclusive version bounds, e.g. "1.7.9".
    var minVersion: String? { get }
    var maxVersion: String? { get }
    /// Inclusive build number bounds. TestFlight builds all carry version 1.7.7, so builds tell them apart.
    var minBuild: Int? { get }
    var maxBuild: Int? { get }
    /// Shown from `start` until `end`: ISO 8601 times ("2026-10-24T09:00:00+08:00") or dates ("2026-10-24", UTC).
    var start: String? { get }
    var end: String? { get }
}

extension FeedAudience {
    /// Whether this build should show the entry at `now`. A time that doesn't parse hides it.
    public func applies(to build: MessageFeed.Build, at now: Date = Date()) -> Bool {
        if let platforms, !platforms.contains(build.platform) { return false }
        if let channels, !channels.contains(build.appStore ? "appstore" : "direct") { return false }
        let version = AppVersion(build.version)
        if let minVersion, version < AppVersion(minVersion) { return false }
        if let maxVersion, version > AppVersion(maxVersion) { return false }
        if let minBuild, build.number < minBuild { return false }
        if let maxBuild, build.number > maxBuild { return false }
        if let start { guard let date = MessageFeed.Message.date(start), now >= date else { return false } }
        if let end { guard let date = MessageFeed.Message.date(end), now < date else { return false } }
        return true
    }
}

/// A JSON file on the website read with its validator: unchanged, it costs a 304 without a body.
public enum FeedFile<Feed: Decodable & Sendable & Equatable> {
    public enum Fetched: Sendable, Equatable {
        /// The copy behind the validator that was sent is still current.
        case unchanged
        case changed(Feed, MessageFeed.Validator)
    }

    public static func fetch(_ url: URL, ifChangedFrom known: MessageFeed.Validator?, session: URLSession) async throws -> Fetched {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let etag = known?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = known?.lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 8_000_000)
        let http = response as? HTTPURLResponse
        if http?.statusCode == 304 { return .unchanged }
        if let http, !(200..<300).contains(http.statusCode) { throw TVError.http(http.statusCode) }
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        return .changed(feed, MessageFeed.Validator(etag: http?.value(forHTTPHeaderField: "ETag"),
                                                    lastModified: http?.value(forHTTPHeaderField: "Last-Modified")))
    }
}

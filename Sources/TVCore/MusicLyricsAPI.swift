import Foundation

/// A lyrics server the listener runs themselves (#2026), such as LrcApi or an LRCLIB-style service: asked by title,
/// artist, album and length, it answers LRC text, TTML, or JSON holding either. Off until switched on; HTTPS only.
public struct MusicLyricsAPISettings: Equatable, Sendable {
    public static let enabledKey = "musicLyricsAPIEnabled"
    public static let addressKey = "musicLyricsAPIAddress"
    public var enabled: Bool
    /// An HTTPS address. `{title}`, `{artist}`, `{album}` and `{duration}` (whole seconds) are filled in where they
    /// appear; an address without any gets them as `title`, `artist`, `album` and `duration` query items, as LrcApi's
    /// `/lyrics` and `/jsonapi` read them.
    public var address: String

    public init(enabled: Bool = false, address: String = "") {
        self.enabled = enabled
        self.address = address
    }

    public static func load(_ defaults: UserDefaults = .standard) -> Self {
        Self(enabled: defaults.bool(forKey: enabledKey), address: defaults.string(forKey: addressKey) ?? "")
    }

    public func save(_ defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { defaults.removeObject(forKey: Self.addressKey) } else { defaults.set(trimmed, forKey: Self.addressKey) }
    }

    /// In use: on, with an address that passes `isValidAddress`.
    public var isActive: Bool { enabled && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.isValidAddress(address) }

    static let placeholders = ["{title}", "{artist}", "{album}", "{duration}"]

    /// HTTPS, a host, no user name or password in it, no fragment, at most 2 KB.
    public static func isValidAddress(_ value: String) -> Bool {
        let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.utf8.count <= 2_048 else { return false }
        var sample = address
        for placeholder in placeholders { sample = sample.replacingOccurrences(of: placeholder, with: "x") }
        guard let url = URLComponents(string: sample), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil, url.url != nil else { return false }
        return true
    }

    /// The address asked for one song, or nil when the address isn't valid.
    public func url(for track: MusicTrack) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidAddress(address) else { return nil }
        let title = track.title, artist = track.artists.joined(separator: ", "), album = track.album ?? ""
        let duration = track.duration.map { String(Int($0.rounded())) } ?? ""
        if Self.placeholders.contains(where: address.contains) {
            func encoded(_ value: String) -> String {
                var allowed = CharacterSet.urlQueryAllowed
                allowed.remove(charactersIn: "&=+?#/")
                return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            }
            let filled = address.replacingOccurrences(of: "{title}", with: encoded(title))
                .replacingOccurrences(of: "{artist}", with: encoded(artist))
                .replacingOccurrences(of: "{album}", with: encoded(album))
                .replacingOccurrences(of: "{duration}", with: duration)
            guard let url = URL(string: filled), url.scheme?.lowercased() == "https" else { return nil }
            return url
        }
        guard var components = URLComponents(string: address) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "title", value: title))
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist", value: artist)) }
        if !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
        if !duration.isEmpty { items.append(URLQueryItem(name: "duration", value: duration)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}

/// Asks the listener's own lyrics server for one song. Short timeout, small answers, nothing kept.
public struct MusicLyricsAPISource: Sendable {
    static let limit = 512 * 1_024
    static let timeout: TimeInterval = 5
    let settings: MusicLyricsAPISettings
    let transport: any MusicTransport

    public init(settings: MusicLyricsAPISettings, transport: any MusicTransport = URLSessionMusicTransport()) {
        self.settings = settings; self.transport = transport
    }

    public func lyrics(for track: MusicTrack, playing platform: MusicPlatform?) async -> MusicLyrics? {
        guard settings.isActive, !track.title.trimmingCharacters(in: .whitespaces).isEmpty, !Task.isCancelled,
              let url = settings.url(for: track) else { return nil }
        let response: MusicHTTPResponse
        do {
            response = try await MusicHTTP.withTimeout(Self.timeout) {
                try await transport.send(MusicHTTP.request(url, timeout: Self.timeout,
                                                           headers: ["Accept": "application/json, text/plain, */*"]),
                                         limit: Self.limit + 1)
            }
        } catch { return nil }
        guard !Task.isCancelled, (200..<300).contains(response.status), !response.truncated,
              response.body.count <= Self.limit else { return nil }
        let owner = platform ?? track.ids.keys.sorted { $0.rawValue < $1.rawValue }.first ?? .qq
        guard var lyrics = Self.parse(response.body, platform: owner), !lyrics.lines.isEmpty else { return nil }
        lyrics.sourceName = url.host
        return lyrics
    }

    /// LRC or TTML text, or JSON with the lyrics in a field (`syncedLyrics`, `lrc`, `lyrics`, `lyric`, …, or nested as
    /// NetEase's `lrc.lyric`), or a list of such objects (LrcApi's `/jsonapi`), where the first with timed lyrics wins.
    public static func parse(_ body: Data, platform: MusicPlatform) -> MusicLyrics? {
        guard let text = String(data: body, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))),
              !text.isEmpty else { return nil }
        // LRC starts with "[" too: only text that reads as JSON is taken as JSON.
        if text.hasPrefix("{") || text.hasPrefix("["), let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            let entries = (json as? [Any]) ?? [json]
            var plain: MusicLyrics?
            for entry in entries.prefix(20) {
                guard let found = lyrics(inJSON: entry, platform: platform) else { continue }
                if found.synced { return found }
                plain = plain ?? found
            }
            return plain
        }
        if text.hasPrefix("{") { return nil }
        return lyrics(inText: text, translation: nil, platform: platform)
    }

    private static let timedKeys = ["syncedLyrics", "synced_lyrics", "lrc", "lyrics", "lyric", "lrcText", "content", "ttml"]
    private static let translationKeys = ["tlyric", "translation", "translatedLyrics", "tlrc", "trans"]

    private static func lyrics(inJSON value: Any, platform: MusicPlatform, depth: Int = 0) -> MusicLyrics? {
        guard depth < 3, let object = value as? [String: Any] else { return nil }
        let translation = translationKeys.lazy.compactMap { string(object[$0]) }.first
        var plain: MusicLyrics?
        for key in timedKeys {
            guard let text = string(object[key]) else { continue }
            guard let found = lyrics(inText: text, translation: translation, platform: platform) else { continue }
            if found.synced { return found }
            plain = plain ?? found
        }
        if let text = string(object["plainLyrics"]) ?? string(object["plain_lyrics"]),
           let found = lyrics(inText: text, translation: nil, platform: platform) { plain = plain ?? found }
        if plain == nil, let data = object["data"] ?? object["result"] {
            for entry in ((data as? [Any]) ?? [data]).prefix(20) {
                if let found = lyrics(inJSON: entry, platform: platform, depth: depth + 1) { return found }
            }
        }
        return plain
    }

    /// A string, or NetEase's `{"lyric": "..."}` wrapper around one.
    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text }
        if let object = value as? [String: Any] { return string(object["lyric"]) }
        return nil
    }

    private static func lyrics(inText text: String, translation: String?, platform: MusicPlatform) -> MusicLyrics? {
        // TTML from the listener's server can still arrive with a separate translation (a JSON
        // `tlyric` beside a `ttml` field); attach it the way the LRC branch below does.
        if text.contains("<tt"), let ttml = MusicLyrics.parseTTML(text, platform: platform) { return ttml.addingTranslation(translation) }
        return MusicLyrics.parse(text, translation: translation, platform: platform)
    }
}

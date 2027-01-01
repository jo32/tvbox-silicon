import Foundation

/// A music catalog the app searches. Each has its own song IDs; one recording can carry an ID in each.
public enum MusicPlatform: String, Codable, Sendable, CaseIterable, Hashable {
    // Merging takes catalogs in this order: QQ's entries carry durations and covers the others join.
    case qq, netease, migu, kuwo
    /// Songs, albums and playlists from the music extensions the listener imported (MusicExtensions.swift).
    case ext
    /// Songs from the TVBox sources the listener marked music (MusicSpiders.swift).
    case spider
    /// The listener's own music: songs on their Subsonic-API servers, and files in their folders (MusicOwnLibraries.swift).
    case server, local
    /// Audio files on the listener's drives and servers in Cloud Files (MusicCloudFiles.swift, #7896).
    case cloud
    public var name: String {
        switch self {
        case .qq: L10n.text("QQ Music")
        case .netease: L10n.text("NetEase Cloud Music")
        case .migu: L10n.text("Migu Music")
        case .kuwo: L10n.text("Kuwo Music")
        case .ext: L10n.text("Music Extensions")
        case .spider: L10n.text("Spider Sources")
        case .server: L10n.text("Music Server")
        case .local: L10n.text("Local Music")
        case .cloud: L10n.text("Cloud Files")
        }
    }
}

/// What sets a recording apart from the original studio version. Two tracks with different tags
/// are different recordings even when their titles and artists match.
public enum MusicVersionTag: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case live, instrumental, remix, cover, rerecorded, acoustic, demo
    /// Any other "…版" or "… Version": a language version, a "healing" edit, a sped-up cut.
    case alternate
    public static func < (lhs: MusicVersionTag, rhs: MusicVersionTag) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
    public var name: String {
        switch self {
        case .live: L10n.text("Live")
        case .instrumental: L10n.text("Instrumental")
        case .remix: L10n.text("Remix")
        case .cover: L10n.text("Cover")
        case .rerecorded: L10n.text("Re-recorded")
        case .acoustic: L10n.text("Acoustic")
        case .demo: L10n.text("Demo")
        case .alternate: L10n.text("Other Version")
        }
    }
}

/// One recording, possibly found in both catalogs. `ids` holds its song ID in each catalog that has it.
public struct MusicTrack: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    /// Seconds, as the catalog lists it; nil when no catalog said.
    public var duration: Double?
    public var artwork: URL?
    public var tags: Set<MusicVersionTag>
    public var ids: [MusicPlatform: String]
    /// QQ's numeric song ID, alongside the MID used for playback. AMLL submissions may list either one.
    /// Optional so songs saved before it was kept still decode.
    public var qqSongID: String?
    /// Why entries from different catalogs were taken as one recording, for diagnostics.
    public var evidence: [String]
    /// Set for an episode of a TVBox source (an audiobook's chapter, #289): it plays from the source, not a catalog.
    public var source: MusicSourceEpisode?
    /// The release year, genre and language, for search filters (#649). Only QQ Music's entries carry them.
    public var year: Int?
    public var genre: MusicGenre?
    public var language: MusicLanguage?
    /// Its album's ID in each catalog that listed one (QQ's album mid, NetEase's album ID), for Go to Album (#3862).
    /// Nil in songs saved before it was kept: those find their album by a search (`MusicAlbumLookup`).
    public var albumIDs: [MusicPlatform: String]?

    public init(platform: MusicPlatform, songID: String, title: String, artists: [String], album: String? = nil,
                duration: Double? = nil, artwork: URL? = nil) {
        id = platform.rawValue + ":" + songID
        self.title = title
        self.artists = artists
        self.album = album.flatMap { $0.isEmpty ? nil : $0 }
        self.duration = duration.flatMap { $0 > 0 ? $0 : nil }
        self.artwork = artwork
        tags = MusicMatching.tags(in: title)
        ids = [platform: songID]
        evidence = []
    }

    public var artistLine: String { artists.joined(separator: " / ") }
    /// As shown, in the app's script (`ContentText`); catalogs list Chinese titles in Simplified.
    public var displayTitle: String { ContentText.display(title) }
    public var displayArtistLine: String { ContentText.display(artistLine) }
    public var displayAlbum: String? { album.map { ContentText.display($0) } }

    /// Whether every word typed is in the title, an artist or the album, ignoring case and width: what searching
    /// Liked Songs keeps (#1854).
    public func matches(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        let fields = [title, album ?? ""] + artists
        return words.allSatisfy { word in
            fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil }
        }
    }
}

public enum MusicCodec: String, Codable, Sendable, Hashable {
    case flac, alac, wav, aac, mp3, vorbis, opus, unknown
    public var isLossless: Bool { [.flac, .alac, .wav].contains(self) }
    /// AVFoundation seeks in a FLAC stream by its share of the bytes unless asked for exact timing. After a seek its
    /// clock then runs seconds ahead of the sound, past the song's length, and the end never comes: the bar stops at
    /// the end while the song plays on, and the next song or Repeat never starts (#2346, #2605).
    public var needsPreciseTiming: Bool { self == .flac }
    public var name: String {
        switch self {
        case .flac: "FLAC"
        case .alac: "ALAC"
        case .wav: "WAV"
        case .aac: "AAC"
        case .mp3: "MP3"
        case .vorbis: "Vorbis"
        case .opus: "Opus"
        case .unknown: L10n.text("Unknown format")
        }
    }
}

/// A stream's audio format as read from the file itself, never from what a provider claims.
public struct MusicAudioFormat: Hashable, Codable, Sendable {
    public var codec: MusicCodec
    /// Hz.
    public var sampleRate: Int?
    public var bitDepth: Int?
    /// kbps, for lossy streams when the header says.
    public var bitrate: Int?
    public init(codec: MusicCodec, sampleRate: Int? = nil, bitDepth: Int? = nil, bitrate: Int? = nil) {
        self.codec = codec; self.sampleRate = sampleRate; self.bitDepth = bitDepth; self.bitrate = bitrate
    }
    public var isLossless: Bool { codec.isLossless }
    /// Hi-Res lossless: beyond CD, 24-bit or above 48 kHz (#10530).
    public var isHiRes: Bool { isLossless && ((bitDepth ?? 0) >= 24 || (sampleRate ?? 0) > 48_000) }

    /// "FLAC · 16-bit / 44.1 kHz", "MP3 · 320 kbps"; only what was read.
    public var label: String {
        var detail: [String] = []
        if let bitDepth, isLossless { detail.append("\(bitDepth)-bit") }
        if let sampleRate {
            let khz = Double(sampleRate) / 1000
            detail.append((khz.rounded() == khz ? String(format: "%.0f", khz) : String(format: "%.1f", khz)) + " kHz")
        }
        var text = codec.name
        if !detail.isEmpty { text += " · " + detail.joined(separator: " / ") }
        if !isLossless, let bitrate { text += " · \(bitrate) kbps" }
        return text
    }
}

public enum MusicCompleteness: String, Codable, Sendable, Hashable {
    /// As long as the catalog says the recording is.
    case complete
    /// Clearly shorter than the recording: a 30 or 60 second sample.
    case preview
    /// Not enough information to tell; never shown as complete.
    case unknown
}

/// What probing a stream established, and how.
public struct MusicProbeResult: Hashable, Codable, Sendable {
    public enum Evidence: String, Codable, Sendable, Hashable { case header, decoder, playlist }
    public var format: MusicAudioFormat
    /// Seconds; nil when neither the header nor the decoder said.
    public var duration: Double?
    /// Bytes in the whole file, from Content-Range or Content-Length.
    public var byteLength: Int?
    public var completeness: MusicCompleteness
    public var evidence: Set<Evidence>
    public var probedAt: Date
    public init(format: MusicAudioFormat, duration: Double?, byteLength: Int? = nil, completeness: MusicCompleteness = .unknown,
                evidence: Set<Evidence>, probedAt: Date = Date()) {
        self.format = format; self.duration = duration; self.byteLength = byteLength
        self.completeness = completeness; self.evidence = evidence; self.probedAt = probedAt
    }
}

/// A service that turns a catalog song ID into a temporary audio address.
/// A way a song's audio is found: a channel of the recommended sources' subscription (`CloudMusic`), named by
/// the subscription, or one of the two kinds of script the listener imports.
public struct MusicProviderID: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// What a music extension's `getSongInfo` gives for its own songs.
    public static let `extension` = MusicProviderID(rawValue: "extension")
    /// The LX Music sources the listener imported (MusicLXSources.swift).
    public static let lx = MusicProviderID(rawValue: "lx")
    /// The TVBox sources the listener marked music (MusicSpiders.swift).
    public static let spider = MusicProviderID(rawValue: "spider")
    /// One LX Music source, placed on its own in the play order (`MusicSearchOrder`).
    public static func lxSource(_ id: String) -> MusicProviderID { MusicProviderID(rawValue: "lx:" + id) }
    /// One source marked music (`MusicSpider.id`), placed on its own in the play order.
    public static func spiderSource(_ id: String) -> MusicProviderID { MusicProviderID(rawValue: "spider:" + id) }
    public var lxSourceID: String? { rawValue.hasPrefix("lx:") ? String(rawValue.dropFirst(3)) : nil }
    public var spiderID: String? { rawValue.hasPrefix("spider:") ? String(rawValue.dropFirst(7)) : nil }
    /// The LX Music sources, together or one of them.
    public var isLX: Bool { self == .lx || lxSourceID != nil }
    /// The sources marked music, together or one of them.
    public var isSpider: Bool { self == .spider || spiderID != nil }

    public var name: String {
        switch self {
        case .extension: return L10n.text("Extension")
        case .lx: return L10n.text("LX Music Sources")
        case .spider: return L10n.text("Spider Sources")
        default:
            if let id = lxSourceID { return LXSourceLibrary.shared.sources.first { $0.id == id }?.info.name ?? L10n.text("LX Music Source") }
            if let id = spiderID { return MusicSpiders.shared.item(id)?.name ?? L10n.text("Spider Sources") }
            return ownName ?? CloudMusic.current?.channel(self)?.name ?? rawValue
        }
    }
}

/// One way to get a track's audio: a catalog ID and the provider that resolves it.
public struct MusicCandidate: Identifiable, Hashable, Codable, Sendable {
    public var platform: MusicPlatform
    public var songID: String
    public var provider: MusicProviderID
    public init(platform: MusicPlatform, songID: String, provider: MusicProviderID) {
        self.platform = platform; self.songID = songID; self.provider = provider
    }
    public var id: String { provider.rawValue + "|" + platform.rawValue + "|" + songID }
    /// The channel and the catalog: "Channel · QQ Music".
    public var name: String {
        // A music source's song is named by the source ("Mingming"), not "Spider Sources · Spider Sources".
        if platform == .spider, let source = MusicSpiders.shared.name(ofSong: songID) { return source }
        return platform.isOwn ? provider.name : provider.name + " · " + platform.name
    }
}

/// A temporary address from a provider. Its URL and headers stay in resolution and playback: they
/// often carry signatures, so logs only ever name the host.
public struct ResolvedMusicStream: Hashable, Sendable {
    public var url: URL
    public var headers: [String: String]
    /// What the provider said the quality is; shown nowhere, since probing decides.
    public var claimedQuality: String?
    public var resolvedAt: Date
    /// When the address stops working, if the provider said; nil means unknown, not never.
    public var expiresAt: Date?
    /// The service the provider says it used, when it says.
    public var upstream: String?
    /// The length the listener's own server lists for the file (#8264), for a stream whose header doesn't say it (a
    /// transcode the server makes as it streams). The header's own length wins when it has one.
    public var statedDuration: Double?
    public init(url: URL, headers: [String: String] = [:], claimedQuality: String? = nil, resolvedAt: Date = Date(),
                expiresAt: Date? = nil, upstream: String? = nil, statedDuration: Double? = nil) {
        self.url = url; self.headers = headers; self.claimedQuality = claimedQuality
        self.resolvedAt = resolvedAt; self.expiresAt = expiresAt; self.upstream = upstream
        self.statedDuration = statedDuration
    }
}

/// What a channel is asked for: its lossless audio, or lossy audio at 320 or 128 kbps, which
/// costs far less data to stream.
public enum MusicAudioQuality: String, Codable, Sendable, Equatable {
    case hiRes
    case lossless
    case high
    case standard
}

public enum MusicQualityPreference: String, Codable, Sendable, CaseIterable {
    /// Hi-Res lossless when any channel has it within the budget, otherwise lossless, then the best lossy stream, marked (#10530).
    case hiResPreferred
    /// Lossless when any channel has it within the budget, otherwise the best lossy stream, marked.
    case losslessPreferred
    case losslessOnly
    /// 320 kbps audio, lossy.
    case high
    /// 128 kbps audio, lossy and the lightest on data.
    case standard
    public var name: String {
        switch self {
        case .hiResPreferred: L10n.text("Hi-Res first")
        case .losslessPreferred: L10n.text("Lossless first")
        case .losslessOnly: L10n.text("Lossless only")
        case .high: L10n.text("High (320 kbps)")
        case .standard: L10n.text("Standard (128 kbps)")
        }
    }
    /// The tier every channel is asked for.
    public var requested: MusicAudioQuality {
        switch self {
        case .hiResPreferred: .hiRes
        case .losslessPreferred, .losslessOnly: .lossless
        case .high: .high
        case .standard: .standard
        }
    }
    /// Whether the viewer asked for lossless; the lossy choices play it only as a last resort.
    public var wantsLossless: Bool { requested == .lossless || requested == .hiRes }
}

/// One channel tried for a track, and how it went; the player's channel list shows these.
public struct MusicAttempt: Identifiable, Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        case playable(MusicProbeResult)
        case failed(MusicProviderError)
        /// Not tried, with the reason (cooling down, budget spent).
        case skipped(MusicProviderError)
    }
    public var candidate: MusicCandidate
    public var outcome: Outcome
    public var seconds: Double
    public var id: String { candidate.id }
    public init(candidate: MusicCandidate, outcome: Outcome, seconds: Double) {
        self.candidate = candidate; self.outcome = outcome; self.seconds = seconds
    }

    /// One line naming the channel and why it failed (#6969), so a failure says which channel
    /// broke and whether it was the network, a key, or an answer the app could not read.
    public var failureLine: String? {
        switch outcome {
        case .failed(let error), .skipped(let error): candidate.name + ": " + error.localizedDescription
        case .playable: nil
        }
    }

    /// Every failed channel, one per line; nil when none failed.
    public static func failureSummary(_ attempts: [MusicAttempt]) -> String? {
        let lines = attempts.compactMap(\.failureLine)
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// The channel chosen for a track and why, with what is left to fall back on.
public struct MusicPlaybackSelection: Sendable {
    /// The preference that selected this stream, even after the network changes.
    public var preference: MusicQualityPreference?
    public var track: MusicTrack
    public var candidate: MusicCandidate
    public var stream: ResolvedMusicStream
    public var probe: MusicProbeResult
    /// Lossy while lossless was the goal.
    public var degraded: Bool
    public var attempts: [MusicAttempt]
    /// Channels not tried yet, in the order they would be tried.
    public var untried: [MusicCandidate]

    public init(track: MusicTrack, candidate: MusicCandidate, stream: ResolvedMusicStream, probe: MusicProbeResult, degraded: Bool,
                attempts: [MusicAttempt], untried: [MusicCandidate], preference: MusicQualityPreference? = nil) {
        self.preference = preference
        self.track = track
        self.candidate = candidate
        self.stream = stream
        self.probe = probe
        self.degraded = degraded
        self.attempts = attempts
        self.untried = untried
    }
}

extension MusicPlaybackSelection {
    /// What the relay names a copy of this song's stream fetched ahead (`StreamPrecache`), so AVPlayer reads it as the
    /// format it is: a song's address often names none (an API's `?id=`), and the relay would call it a video. Nil for a
    /// stream not fetched ahead: not on the web, a playlist, or a format whose container isn't known.
    static let enhancedSuffix = "-enhanced.m4a"
    /// Plays the copy Music Enhance made, not the file itself.
    public var isEnhanced: Bool { stream.url.isFileURL && stream.url.lastPathComponent.hasSuffix(Self.enhancedSuffix) }

    public var precacheExtension: String? { Self.precacheExtension(url: stream.url, codec: probe.format.codec) }

    static func precacheExtension(url: URL, codec: MusicCodec) -> String? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        // The format read from the file decides; the address's extension only tells which container AAC or ALAC is in.
        let named = url.pathExtension.lowercased()
        switch codec {
        case .mp3: return "mp3"
        case .flac: return "flac"
        case .wav: return "wav"
        case .aac: return ["m4a", "mp4", "aac"].contains(named) ? named : nil
        case .alac: return ["m4a", "mp4"].contains(named) ? named : nil
        case .vorbis, .opus, .unknown: return nil
        }
    }
}

public enum MusicProviderError: LocalizedError, Hashable, Sendable {
    /// No song in the catalogs matches.
    case noMatch
    /// The song exists, but this channel has no audio for it.
    case noResource
    /// The audio is a sample, seconds long, of a longer recording.
    case preview(Double)
    /// The audio runs clearly longer than the recording: another version, seconds long.
    case differentRecording(Double)
    case rateLimited(until: Date?)
    /// The provider's upstream account was blocked by the platform's risk control.
    case upstreamRisk
    case authRequired
    case timeout
    case invalidResponse(String)
    case unsupportedFormat(String)
    /// Only lossy audio was found while the preference is lossless only.
    case notLossless
    case network(String)
    case cancelled
    /// No subscription the listener added lists music channels (`yingxiaMusic`), and the LX Music sources, if
    /// any, found nothing: no song can play until one is added.
    case noChannels

    public var errorDescription: String? {
        switch self {
        case .noMatch: L10n.text("No matching song was found.")
        case .noResource: L10n.text("This channel has no audio for the song.")
        case .preview(let seconds): L10n.text("This channel only has a %lld-second preview.", Int(seconds.rounded()))
        case .differentRecording: L10n.text("This channel has a different version of the song.")
        case .rateLimited: L10n.text("The channel is limiting requests. Try again in a few minutes.")
        case .upstreamRisk: L10n.text("The channel's music account is blocked for now.")
        case .authRequired: L10n.text("The channel needs a valid key.")
        case .timeout: L10n.text("The channel took too long to answer.")
        case .invalidResponse: L10n.text("The channel sent an answer the app can't read.")
        case .unsupportedFormat: L10n.text("This device can't play the channel's audio format.")
        case .notLossless: L10n.text("No lossless version is available right now.")
        case .network: L10n.text("Can't connect to the network.")
        case .cancelled: L10n.text("Cancelled.")
        case .noChannels: L10n.text("None of your subscriptions lists music channels. Add one that does, such as the recommended sources, to play music.")
        }
    }

    /// Technical detail for diagnostics; never holds URLs or keys.
    public var detail: String {
        switch self {
        case .invalidResponse(let text), .unsupportedFormat(let text), .network(let text): text
        case .rateLimited(let until): until.map { "until \($0.formatted(.iso8601))" } ?? "rate limited"
        case .preview(let seconds): "preview \(seconds)s"
        case .differentRecording(let seconds): "different recording \(seconds)s"
        default: String(describing: self)
        }
    }

    /// Whether the failure says something about the channel rather than this song or this device.
    public var countsAgainstChannel: Bool {
        switch self {
        case .rateLimited, .upstreamRisk, .authRequired, .timeout, .invalidResponse: true
        case .noMatch, .noResource, .preview, .differentRecording, .unsupportedFormat, .notLossless, .network, .cancelled, .noChannels: false
        }
    }

    /// Maps a transport error; offline and cancelled never blame the channel.
    public init(_ error: Error) {
        if let error = error as? MusicProviderError { self = error; return }
        if error is CancellationError { self = .cancelled; return }
        if let url = error as? URLError {
            switch url.code {
            case .cancelled: self = .cancelled
            case .timedOut: self = .timeout
            default: self = .network("URLError \(url.code.rawValue)")
            }
            return
        }
        self = .invalidResponse(String(describing: type(of: error)))
    }
}

/// Viewer choices for music, kept in user defaults.
public struct MusicPreferences: Equatable, Sendable {
    public var quality: MusicQualityPreference
    public var disabled: Set<MusicProviderID>
    /// Sources marked "Use Even If Lossy" (owner 12-16): under Lossless First, a complete lossy stream from one of them
    /// plays at its place in the play order, before lossless ones from sources below it.
    public var lossyFirst: Set<MusicProviderID> = []
    /// The keys the listener entered, by channel, for the channels that need one (`CloudMusic.Channel.keyLabel`).
    public var keys: [String: String]
    /// Per-place quality overrides (#8155): streaming on Wi‑Fi, streaming on cellular, and downloads. Nil follows
    /// `quality`, so listeners who never set them keep the single default they had.
    public var wifiQuality: MusicQualityPreference?
    public var cellularQuality: MusicQualityPreference?
    public var downloadQuality: MusicQualityPreference?
    public init(quality: MusicQualityPreference = .losslessPreferred, disabled: Set<MusicProviderID> = [], keys: [String: String] = [:],
                wifiQuality: MusicQualityPreference? = nil, cellularQuality: MusicQualityPreference? = nil,
                downloadQuality: MusicQualityPreference? = nil) {
        self.quality = quality; self.disabled = disabled; self.keys = keys
        self.wifiQuality = wifiQuality; self.cellularQuality = cellularQuality; self.downloadQuality = downloadQuality
    }

    public func key(_ provider: MusicProviderID) -> String { (keys[provider.rawValue] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A channel is used while it is switched on; one that needs a key stays off until it has one.
    public func enabled(_ provider: MusicProviderID) -> Bool {
        guard !disabled.contains(provider) else { return false }
        return CloudMusic.current?.channel(provider)?.keyLabel == nil || !key(provider).isEmpty
    }

    public static func load(_ defaults: UserDefaults = .standard) -> MusicPreferences { load(defaults, keys: keysVault) }
    static func load(_ defaults: UserDefaults, keys vault: SecretVault) -> MusicPreferences {
        MusicPreferences(quality: defaults.string(forKey: "musicQuality").flatMap(MusicQualityPreference.init(rawValue:)) ?? .losslessPreferred,
                         disabled: Set((defaults.stringArray(forKey: "musicDisabledProviders") ?? []).map(MusicProviderID.init(rawValue:))),
                         keys: vault.decoded([String: String].self) ?? [:],
                         wifiQuality: MusicQualityPolicy.storedQuality(defaults, key: MusicQualitySlot.wifi.key),
                         cellularQuality: MusicQualityPolicy.storedQuality(defaults, key: MusicQualitySlot.cellular.key),
                         downloadQuality: MusicQualityPolicy.storedQuality(defaults, key: MusicQualitySlot.download.key))
            .with { $0.lossyFirst = Set((defaults.stringArray(forKey: "musicLossyFirstProviders") ?? []).map(MusicProviderID.init(rawValue:))) }
    }

    private func with(_ change: (inout MusicPreferences) -> Void) -> MusicPreferences {
        var copy = self
        change(&copy)
        return copy
    }

    public func save(_ defaults: UserDefaults = .standard) { save(defaults, keys: Self.keysVault) }
    func save(_ defaults: UserDefaults, keys vault: SecretVault) {
        defaults.set(quality.rawValue, forKey: "musicQuality")
        for slot in MusicQualitySlot.allCases {
            MusicQualityPolicy.store(self[slot], defaults: defaults, key: slot.key)
        }
        defaults.set(disabled.map(\.rawValue).sorted(), forKey: "musicDisabledProviders")
        defaults.set(lossyFirst.map(\.rawValue).sorted(), forKey: "musicLossyFirstProviders")
        let keys = keys.filter { !$0.value.isEmpty }
        guard keys != vault.decoded([String: String].self) ?? [:] else { return }
        do { try vault.encode(keys.isEmpty ? nil : keys) } catch {
            Diagnostics.shared.record(.warning, "secrets", "music channel keys not saved: \(error)")
        }
    }

    /// The keys are in the Keychain (#3782). They used to be in user defaults (`musicChannelKeys`; up to 1.8.17 one
    /// `musicHYWKey`); the first read moves them in and removes those.
    static let keysVault = SecretVault(store: SecretStores.app, account: "music-channel-keys", legacyFile: nil,
                                              legacyOther: SecretStores.isApp ? legacyKeys(.standard) : nil)
    static func legacyKeys(_ defaults: UserDefaults) -> LegacySecret {
        LegacySecret(read: {
            var keys = defaults.dictionary(forKey: "musicChannelKeys") as? [String: String] ?? [:]
            if keys["hyw"] == nil, let earlier = defaults.string(forKey: "musicHYWKey"), !earlier.isEmpty { keys["hyw"] = earlier }
            keys = keys.filter { !$0.value.isEmpty }
            return keys.isEmpty ? nil : try? JSONEncoder().encode(keys)
        }, remove: {
            defaults.removeObject(forKey: "musicChannelKeys")
            defaults.removeObject(forKey: "musicHYWKey")
        })
    }
}

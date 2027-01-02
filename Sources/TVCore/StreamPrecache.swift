import Foundation

/// Senplayer-style precaching: while a short episode plays and the next one's link is already resolved
/// (`Store.resolveNextAhead`), the beginning of its stream is fetched into local copies, so switching
/// episodes starts playing at once instead of waiting on the source.
///
/// A single-file link has its first few megabytes copied; the player starts from the copy and the rest
/// passes through from the source. A playlist is served through the relay as usual and its best variant's
/// first segments are copied whole. One link at a time — the next one resolved replaces the last, and a
/// copy older than `lifetime` is never served.
public actor StreamPrecache {
    public static let shared = StreamPrecache()
    /// Its own copy for a player besides the video player's (the music player's next song).
    public init() {}
    /// The prefix fetched ahead by default: enough to cover probing the file, reading its metadata and a
    /// stretch of playback, as Senplayer's default does.
    public static let defaultMegabytes = 100
    /// The sizes the player's menu offers.
    public static let sizes = [50, 100, 200, 500]
    /// The prefix as the player's menu sets it, in minutes of video (#4166): 100 MB was a minute of one 4K episode and ten
    /// of another. The next episode's own bitrate is unknown before its bytes come, so the episode playing sizes it.
    public static let minutesKey = "precacheNextMinutes"
    public static let minuteChoices = [1, 2, 3, 5]
    public static let defaultMinutes = 2
    /// A ceiling of the viewer's own on one prefix, in megabytes (#4166): minutes of a 4K episode can still
    /// run to the platform's largest copy, and a small disk wants a say of its own. 0 is no ceiling beyond
    /// that largest copy, as before.
    public static let capKey = "precacheNextCapMegabytes"
    public static let capChoices = [0, 50, 100, 200, 300]
    /// The most one prefix takes, whatever the bitrate: Apple TV has little storage.
    #if os(tvOS)
    static let largestMegabytes = 300
    #else
    static let largestMegabytes = 600
    #endif

    public static func minutes(_ defaults: UserDefaults) -> Int {
        let saved = defaults.integer(forKey: minutesKey)
        return minuteChoices.contains(saved) ? saved : defaultMinutes
    }

    public static func capMegabytes(_ defaults: UserDefaults) -> Int {
        let saved = defaults.integer(forKey: capKey)
        return capChoices.contains(saved) ? saved : 0
    }

    /// The most one prefix may take: the viewer's ceiling where they set one, never past the platform's.
    static func limit(capMegabytes: Int) -> Int {
        capMegabytes > 0 ? min(largestMegabytes, capMegabytes) : largestMegabytes
    }

    /// The megabytes `minutes` of video take at `bytesPerSecond`; without a rate, 50 MB a minute (about 6.7 Mb/s, the
    /// old 100 MB default for the default two minutes). Never under 20 MB, which probing a file needs, nor over
    /// `largestMegabytes`.
    public static func megabytes(minutes: Int, bytesPerSecond: Double?, capMegabytes: Int = 0) -> Int {
        let perMinute = bytesPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 * 60 / Double(1 << 20) : nil } ?? 50
        return min(limit(capMegabytes: capMegabytes), max(20, Int((perMinute * Double(max(1, minutes))).rounded(.up))))
    }

    /// The megabytes `seconds` of video take at `bytesPerSecond`, for a short episode's next one fetched
    /// from the start: the first seconds, with room to probe the file.
    /// Without a rate, the same 50 MB a minute `megabytes(minutes:)` assumes.
    public static func megabytes(seconds: Double, bytesPerSecond: Double?, capMegabytes: Int = 0) -> Int {
        let perSecond = bytesPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 / Double(1 << 20) : nil } ?? 50.0 / 60
        return min(limit(capMegabytes: capMegabytes), max(10, Int((perSecond * max(1, seconds)).rounded(.up))))
    }

    /// Playback reaches this percentage before the next episode is fetched, as Senplayer's precache does.
    public static let defaultProgress = 70
    /// The progress percentages the player's menu offers.
    public static let progresses = [50, 70, 90]

    /// How often the player asks whether playback has reached `nextEpisodeStart`, in seconds.
    public static let checkInterval: Double = 5
    /// How long before a skipped outro the next episode's beginning is fetched at the latest (#4166). The player seeks
    /// past the outro the moment it starts, so a fetch that waited for that moment came after the episode had moved
    /// on, and the 5-second check could miss it outright. A minute covers more than one check (`checkInterval`), then
    /// resolving the next episode's link and fetching its prefix while this one still plays.
    public static let outroLead: Double = 60

    /// Where playback must reach before the next episode's beginning is fetched: the chosen share of the video,
    /// `progressPercent` (Senplayer's way). With Skip Intro / Outro on and an outro this video has room for
    /// (`EpisodeSkipSettings.outro(in:)`), the player leaves for the next episode where the outro starts, so fetching
    /// starts `outroLead` before then whenever the percentage comes later (#4166): 90% of a 24-minute episode (21:36)
    /// came after its 2:30 outro started (21:30) and never fetched anything. Nil while the duration is unknown, so a
    /// live stream or an unloaded item fetches nothing.
    public static func nextEpisodeStart(in duration: Double, skip: EpisodeSkipSettings, progressPercent: Int) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        let progress = duration * Double(progressPercent) / 100
        // The same test `EpisodeSkipPass.target` makes before it skips the outro.
        guard skip.enabled, skip.validationError(duration: duration) == nil, let outro = skip.outro(in: duration) else { return progress }
        return min(progress, max(0, outro.lowerBound - outroLead))
    }

    /// Whether playback at `position` seconds has reached `nextEpisodeStart`, so the next episode's beginning is
    /// fetched now. False while the duration is unknown, and for a position that is not a number.
    public static func shouldWarmNext(position: Double, duration: Double, skip: EpisodeSkipSettings, progressPercent: Int) -> Bool {
        guard position.isFinite, let start = nextEpisodeStart(in: duration, skip: skip, progressPercent: progressPercent) else { return false }
        return position >= start
    }

    /// The first segments of a playlist copied whole: a few seconds of media each, enough to start on while
    /// the rest plays as it always did.
    static let segmentCount = 3
    /// The most of one segment copied: a segment is a few seconds of media, and one that names itself a
    /// segment while running to gigabytes is copied only this far, the rest passing through from the source
    /// as a single file's tail does. Three of them stay bounded with it.
    static let segmentLimit: Int64 = 64 << 20
    /// A copy older than this is not served. It is handed out only for the address the source gave (a resolution
    /// `Store.nextAheadLifetime` old at most, or a fresh one), so its own age doesn't decide whether the link still
    /// works: it lives long enough that a resolve giving the same address again finds it instead of fetching it once
    /// more, and to reach the end of the episode it was fetched in (the last third of a 45-minute one at 70%).
    static let lifetime: TimeInterval = 15 * 60

    private struct Entry {
        let url: URL
        let session: RelaySession
        let local: URL
        let at: Date
        /// How much of a single file was copied: a later warm asking for more (the chosen progress reached
        /// after an early few seconds) copies again instead of settling for the smaller prefix.
        let megabytes: Int
        let progressOwner: UUID?
        /// Where the rest of a plugin's drive file is read from, looked up while the copy is made.
        let link: Task<DriveLink?, Never>?
    }

    /// An in-memory byte snapshot; never waits for data or asks the source for a length.
    public struct Progress: Sendable, Equatable {
        public let downloadedBytes: Int64
        public let totalBytes: Int64

        static func snapshot(written: Int64, planned: Int64, finished: Bool, failed: Bool) -> Progress? {
            guard planned > 0, !failed, !finished || written >= planned else { return nil }
            return Progress(downloadedBytes: min(max(0, written), planned), totalBytes: planned)
        }

        static func combining(_ pieces: [Progress?]) -> Progress? {
            guard !pieces.isEmpty, pieces.allSatisfy({ $0 != nil }) else { return nil }
            let known = pieces.compactMap { $0 }
            let downloaded = known.reduce(Int64(0)) { $0 + $1.downloadedBytes }
            let total = known.reduce(Int64(0)) { $0 + $1.totalBytes }
            guard total > 0, downloaded < total else { return nil }
            return Progress(downloadedBytes: downloaded, totalBytes: total)
        }
    }

    private var generation = 0
    private var entry: Entry?
    /// Copies handed to the player (`served`), oldest first. After an auto-advance the episode playing IS its warmed
    /// copy, read for the whole episode, so warming the next link must not close it: a handed-out copy closes only
    /// once `keptHandedOut` later ones have been handed out, by when its episode has long ended. Two, because the
    /// gapless queue takes the next copy while the episode before it still plays its last seconds.
    private var handedOut: [Entry] = []
    static let keptHandedOut = 2

    /// Fetches the beginning of `url` into copies the relay serves, unless it already holds one. Fails
    /// quietly: precaching is an optimization, and the player plays as before without it. `fileExtension` names a single
    /// file's format when its address doesn't (a song's `?id=` link); otherwise the address's own extension is used.
    public func warm(_ url: URL, headers: [String: String], megabytes: Int = StreamPrecache.defaultMegabytes,
                     fileExtension: String? = nil, progressOwner: UUID? = nil, findsDrive: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let entry {
            if entry.url == url, Self.isPlaylist(url) || entry.megabytes >= megabytes, Date().timeIntervalSince(entry.at) < Self.lifetime { return }
            // A copy the player was given may still be playing; one it never took is closed now.
            if !handedOut.contains(where: { $0.session.id == entry.session.id }) { MediaRelay.shared.remove(entry.session.id) }
            self.entry = nil
        }
        generation += 1
        let request = generation
        let session = RelaySession(origin: url, headers: headers, trusting: false)
        do {
            let local: URL
            if Self.isPlaylist(url) {
                // A playlist plays through the relay as a rescue does; its first segments are copied behind it.
                // If none can be fetched the address still forwards the playlists and segments from the source,
                // which plays as well, only no faster.
                local = try await MediaRelay.shared.add(session, entry: url, kind: .playlist, fileExtension: "m3u8")
                try? await Self.prefetchSegments(of: local, session: session)
            } else {
                let named: String
                if let fileExtension { named = fileExtension } else { named = await Self.fileExtension(of: url, session: session) }
                local = try await MediaRelay.shared.add(session, entry: url, kind: .media, fileExtension: named)
                guard await session.precache(url, prefix: Int64(megabytes) << 20, requiresRanges: true) else {
                    MediaRelay.shared.remove(session.id)
                    return
                }
            }
            // A queue edit can cancel this warm while the connection opens. Its late answer must not replace the
            // new successor's copy; copies already handed to a player stay alive as before.
            try Task.checkCancellation()
            guard generation == request else { throw CancellationError() }
            let link = findsDrive && !Self.isPlaylist(url) ? Task { await DriveLink.find(url, headers: headers) } : nil
            entry = Entry(url: url, session: session, local: local, at: Date(), megabytes: megabytes, progressOwner: progressOwner, link: link)
            Diagnostics.shared.record(.info, "precache", "next episode prefetched host=\(url.host() ?? "-") playlist=\(Self.isPlaylist(url))")
        } catch {
            MediaRelay.shared.remove(session.id)
            Diagnostics.shared.record(.debug, "precache", "\(Diagnostics.describe(error))")
        }
    }

    /// Progress only for the warm owned by this playback and profile, not a previously warmed link or one given to a player.
    /// Called by the Episodes panel while it is visible; does not change retention or start another request.
    public func progress(for owner: UUID) -> Progress? {
        guard let entry, Self.ownsProgress(owner, recorded: entry.progressOwner, age: Date().timeIntervalSince(entry.at),
                                           handedOut: handedOut.contains(where: { $0.session.id == entry.session.id })) else { return nil }
        let routes = Self.isPlaylist(entry.url) ? entry.session.mediaAddresses(Self.segmentCount) : [entry.url]
        return entry.session.precacheProgress(for: routes)
    }

    static func ownsProgress(_ requested: UUID, recorded: UUID?, age: TimeInterval, handedOut: Bool) -> Bool {
        requested == recorded && age < lifetime && !handedOut
    }

    /// The local address that serves `url` from its precached copies; nil when there is none, or it is stale. The
    /// player plays from it, so it stays open past the next warm (`handedOut`).
    public func served(_ url: URL) -> URL? {
        guard let entry, entry.url == url, Date().timeIntervalSince(entry.at) < Self.lifetime else { return nil }
        if !handedOut.contains(where: { $0.session.id == entry.session.id }) {
            handedOut.append(entry)
            while handedOut.count > Self.keptHandedOut { MediaRelay.shared.remove(handedOut.removeFirst().session.id) }
        }
        return entry.local
    }

    /// The copy served at `local`, and the drive link its file continues from; nil for any other address.
    public func opening(at local: URL) async -> (copy: CloudStreams.OpeningCopy?, link: DriveLink?)? {
        guard let entry = handedOut.last(where: { $0.local == local }) else { return nil }
        return (entry.session.copy(of: entry.url).map(CloudStreams.OpeningCopy.init), await entry.link?.value)
    }

    /// The name a single file's copy is served under, which tells AVPlayer its container. The address's own extension
    /// when it names one AVPlayer or the repackager knows; otherwise the file's first bytes say. A drive's link names no
    /// file at all: its MP4 was served as `0.ts` (`RelaySession.mediaExtension`'s guess), so AVPlayer refused the
    /// next episode once (-11828) before it played, the gapless queue failed, and on an Apple TV whose sound goes to
    /// a HomePod the MP4 skipped the repackaging that keeps its sound (#6434).
    static func fileExtension(of url: URL, session: RelaySession) async -> String {
        let guess = RelaySession.mediaExtension(url)
        let own = url.pathExtension.lowercased()
        if !own.isEmpty, guess == own, RelaySession.mime(own) != "application/octet-stream" || Remux.handles(name: url.lastPathComponent) {
            return guess
        }
        guard let (head, _) = try? await session.probe(url) else { return guess }
        return sniffedExtension(MediaSniff.kind(head)) ?? guess
    }

    /// The extension that serves a file of `kind` as what it is; nil for a kind no name helps.
    /// An MKV and the other containers only the repackager opens (`Remux.handles`) are served as `.mkv`: the player
    /// repackages a copy so named, and the repackager reads the container from the bytes, not the name. A plugin's
    /// loopback link names no file, so its MKV was served as `0.ts`; AVPlayer refused the queued next episode
    /// (-11828), and in Picture in Picture, where nothing else moves on, the next episode never started (#8197).
    static func sniffedExtension(_ kind: MediaSniff.Kind) -> String? {
        switch kind {
        case .repackage: "mkv"
        case .mp4: "mp4"
        case .quickTime: "mov"
        case .transportStream: "ts"
        case .audio("audio/flac"): "flac"
        case .audio("audio/mpeg"): "mp3"
        case .audio("audio/aac"): "aac"
        case .audio("audio/wav"): "wav"
        default: nil
        }
    }

    /// A playlist or manifest: its segments are fetched through the relay, the first ones ahead of play.
    static func isPlaylist(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false).lowercased()
        return path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.hasSuffix(".mpd")
    }

    /// Fetches a playlist through the relay, its best variant's segments if it is a master, and copies the
    /// first of them whole.
    private static func prefetchSegments(of local: URL, session: RelaySession) async throws {
        let http = URLSession(configuration: .ephemeral)
        defer { http.invalidateAndCancel() }
        var (text, address) = try await fetch(local, http)
        if text.contains("#EXT-X-STREAM-INF") {
            // The variant with the most bandwidth listed in its stream information.
            var best: (bandwidth: Int, address: URL)?
            var bandwidth = 0
            for line in text.components(separatedBy: .newlines) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#EXT-X-STREAM-INF") {
                    bandwidth = Int(line.matches(of: /BANDWIDTH=(\d+)/).first?.1 ?? Substring()) ?? 0
                } else if !line.isEmpty, !line.hasPrefix("#"), let variant = URL(string: line, relativeTo: address)?.absoluteURL {
                    if best == nil || bandwidth > best!.bandwidth { best = (bandwidth, variant) }
                }
            }
            guard let best else { return }
            (text, address) = try await fetch(best.address, http)
        }
        guard text.contains("#EXTINF") else { return }
        for segment in session.mediaAddresses(Self.segmentCount) {
            await session.precache(segment, prefix: Self.segmentLimit)
        }
    }

    /// A playlist's text and the address it answered from.
    private static func fetch(_ url: URL, _ session: URLSession) async throws -> (String, URL) {
        let (data, response) = try await session.data(from: url)
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return (text, response.url ?? url)
    }
}

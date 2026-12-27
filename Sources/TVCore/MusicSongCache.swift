import CryptoKit
import Foundation

/// Songs played lately, kept on this device (#7151, #6007), apart from Downloads: playing one again starts at once
/// and works without a connection. A song that plays on from a channel for `playedSeconds` is fetched once more, whole,
/// over Wi-Fi only (never on cellular or in Low Data Mode, where it would double the data), into Caches; the songs played
/// longest ago go once the cache passes its size (Settings › Local Cache › Song Cache: off, 512 MB … 5 GB, 1 GB by
/// default). It counts as Cache on the storage card, Clear Local Cache empties it (`LocalCacheFiles`), and the system
/// may clear it too. A song saved for offline (`MusicDownloadLibrary`), a song of the listener's own server or folder
/// and a source's episode are never kept here; nor is a stream that isn't one whole file (a playlist).
@MainActor public final class MusicSongCache {
    public static let shared = MusicSongCache()
    /// The most the songs may take, in megabytes; 0 keeps none.
    public static let limitKey = "musicSongCacheMegabytes"
    public static let defaultMegabytes = 1024
    /// The sizes Settings offers.
    public static let choices = [0, 512, 1024, 2048, 5120]
    /// How long a song plays before it is kept: one skipped sooner isn't fetched.
    public static let playedSeconds: Double = 10
    /// A file bigger than this isn't kept (a long mix or a live recording).
    static let largestFile: Int64 = 300 << 20

    struct Entry: Codable, Equatable {
        var file: String
        var candidate: MusicCandidate
        var probe: MusicProbeResult
        var size: Int64
        /// When it last played: the oldest go first.
        var used: Date
        /// When the channels were asked for lossless and this lossy file was the best they had; nil when lossless wasn't
        /// asked for, and in entries saved before this was kept.
        var bestLossy: Date? = nil
    }

    /// How long a lossy copy stands in for lossless after the channels had none: until then playing the song again
    /// starts at once instead of asking every channel again (#7855); after it they are asked once more.
    static let bestLossyLasts: TimeInterval = 7 * 86400

    /// Whether the kept file is good enough for `preference`.
    private static func serves(_ entry: Entry, _ preference: MusicQualityPreference, now: Date = Date()) -> Bool {
        guard preference.wantsLossless, !entry.probe.format.isLossless else { return true }
        guard preference == .losslessPreferred, let found = entry.bestLossy else { return false }
        return now.timeIntervalSince(found) < bestLossyLasts
    }

    public nonisolated static var defaultRoot: URL { URL.cachesDirectory.appending(path: "YingxiaMusic-v1", directoryHint: .isDirectory) }
    let root: URL
    private let defaults: UserDefaults
    private let session: URLSession
    private(set) var entries: [String: Entry] = [:]
    /// The one song being fetched: a newer one replaces it.
    private var job: (id: String, task: Task<Void, Never>)?

    init(root: URL = MusicSongCache.defaultRoot, defaults: UserDefaults = .standard, session: URLSession? = nil) {
        self.root = root
        self.defaults = defaults
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 30
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.urlCache = nil
            // Wi-Fi only: the song already came over the network once to play.
            configuration.allowsExpensiveNetworkAccess = false
            configuration.allowsConstrainedNetworkAccess = false
            self.session = URLSession(configuration: configuration)
        }
        load()
    }

    /// The most the songs may take, in megabytes (`choices`); a smaller size drops the oldest at once, 0 drops them all.
    public var megabytes: Int {
        get { defaults.object(forKey: Self.limitKey) as? Int ?? Self.defaultMegabytes }
        set {
            defaults.set(newValue, forKey: Self.limitKey)
            if newValue <= 0 { job?.task.cancel(); job = nil }
            evict()
        }
    }

    /// Bytes the kept songs take.
    public var size: Int64 { entries.values.reduce(0) { $0 + $1.size } }
    public var count: Int { entries.count }

    /// The kept song as its channel, when it is here and good enough for `preference`: a lossy copy doesn't stand in
    /// for lossless the listener asked for unless the channels had nothing better lately (`bestLossy`), or `anyQuality`
    /// (no channel could play it, as when offline).
    public func selection(for track: MusicTrack, preference: MusicQualityPreference, anyQuality: Bool = false) -> MusicPlaybackSelection? {
        guard let entry = entries[track.id] else { return nil }
        let file = root.appending(path: entry.file)
        guard FileManager.default.fileExists(atPath: file.path) else {
            entries[track.id] = nil
            save()
            return nil
        }
        guard anyQuality || Self.serves(entry, preference) else { return nil }
        entries[track.id]?.used = Date()
        save()
        // AI Enhance: a lossy kept song plays its enhanced copy once that is made; until then it plays as kept
        // and the copy is made in the background for next time. Lossless is never enhanced.
        var play = file
        if AudioEnhanceModel.isOn, !entry.probe.format.isLossless {
            if let enhanced = AudioEnhanceModel.ready(file) { play = enhanced } else { AudioEnhanceModel.prepare(file) }
        }
        return MusicPlaybackSelection(track: track, candidate: entry.candidate, stream: ResolvedMusicStream(url: play), probe: entry.probe,
                                      degraded: preference.wantsLossless && !entry.probe.format.isLossless, attempts: [], untried: [])
    }

    /// Whether `selection(for:preference:)` has the song, without counting it as played.
    public func has(_ track: MusicTrack, preference: MusicQualityPreference) -> Bool {
        guard let entry = entries[track.id] else { return false }
        return Self.serves(entry, preference)
    }

    /// Fetches the song `selection` plays into the cache, unless it is there already, kept for offline, or not a song
    /// this cache keeps. Fails quietly: the song just isn't kept.
    public func keep(_ selection: MusicPlaybackSelection) {
        let track = selection.track, id = track.id
        // The channels had nothing better again: the copy already here stands in for lossless from now.
        let bestLossy = selection.degraded && !selection.stream.url.isFileURL ? Date() : nil
        if let bestLossy, let entry = entries[id], !entry.probe.format.isLossless {
            entries[id]?.bestLossy = bestLossy
            save()
        }
        guard megabytes > 0, !track.isOwn, track.source == nil, job?.id != id,
              let fileExtension = selection.precacheExtension,
              entries[id] == nil || selection.probe.format.isLossless && entries[id]?.probe.format.isLossless == false,
              MusicDownloadLibrary.shared.item(for: track)?.status != .completed else { return }
        job?.task.cancel()
        let request = Self.request(for: selection.stream)
        let session = session, root = root, name = Self.fileName(for: id, fileExtension: fileExtension)
        let candidate = selection.candidate, probe = selection.probe, largest = Self.largestFile
        let task = Task { [weak self] in
            let kept: Int64? = await Task.detached(priority: .utility) {
                guard let (temporary, response) = try? await session.download(for: request) else { return nil }
                defer { try? FileManager.default.removeItem(at: temporary) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value ?? 0
                guard (200..<300).contains(status), status != 206, size > 0, size <= largest, !Task.isCancelled else { return nil }
                let file = root.appending(path: name)
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: file)
                guard (try? FileManager.default.moveItem(at: temporary, to: file)) != nil else { return nil }
                return size
            }.value
            guard let self else { return }
            if self.job?.id == id { self.job = nil }
            guard let kept, !Task.isCancelled, self.megabytes > 0 else {
                if kept != nil { try? FileManager.default.removeItem(at: root.appending(path: name)) }
                return
            }
            self.entries[id] = Entry(file: name, candidate: candidate, probe: probe, size: kept, used: Date(), bestLossy: bestLossy)
            self.evict()
            self.save()
            Diagnostics.shared.record(.info, "music", "song kept in the cache: \(kept >> 10) KB, \(probe.format.label)")
            if !probe.format.isLossless { AudioEnhanceModel.prepare(root.appending(path: name)) }
        }
        job = (id, task)
    }

    nonisolated static func request(for stream: ResolvedMusicStream) -> URLRequest {
        var request = URLRequest(url: stream.url, timeoutInterval: 30)
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// The listener switched `track` to `candidate`: a copy kept from another channel goes, or it would play again next
    /// time, before the channel picked and before a download (#9948). The new one is kept once it has played a while.
    public func replace(_ track: MusicTrack, with candidate: MusicCandidate) {
        if job?.id == track.id { job?.task.cancel(); job = nil }
        guard let entry = entries[track.id], entry.candidate != candidate else { return }
        entries[track.id] = nil
        try? FileManager.default.removeItem(at: root.appending(path: entry.file))
        save()
    }

    /// The song being fetched, for tests to wait on.
    var fetching: Task<Void, Never>? { job?.task }

    /// Removes every kept song (Clear in Settings, Clear Local Cache).
    public func clear() {
        job?.task.cancel(); job = nil
        entries = [:]
        try? FileManager.default.removeItem(at: root)
        AudioEnhanceModel.removeAll()
    }

    /// Drops the songs played longest ago until the rest fit.
    func evict() {
        let limit = Int64(max(0, megabytes)) << 20
        var total = size
        guard total > limit else { return }
        for (id, entry) in entries.sorted(by: { $0.value.used < $1.value.used }) where total > limit {
            try? FileManager.default.removeItem(at: root.appending(path: entry.file))
            entries[id] = nil
            total -= entry.size
        }
        save()
    }

    /// Song IDs hold ":" and other characters a file name shouldn't: the name is a digest of the ID.
    nonisolated static func fileName(for id: String, fileExtension: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + "." + fileExtension
    }

    private var index: URL { root.appending(path: "songs.json") }

    private func load() {
        guard let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        // The system may have cleared some files (Caches): those songs are no longer kept.
        entries = saved.filter { FileManager.default.fileExists(atPath: root.appending(path: $0.value.file).path) }
        if entries.count != saved.count { save() }
    }

    private func save() {
        if entries.isEmpty { try? FileManager.default.removeItem(at: index); return }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: index, options: .atomic)
    }
}

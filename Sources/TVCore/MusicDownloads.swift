import CryptoKit
import Foundation
import Observation

/// A song kept for listening offline: the audio from the channel that played it best, with its
/// lyrics and its cover.
public struct MusicDownload: Codable, Identifiable, Hashable, Sendable {
    public let track: MusicTrack
    public let created: Date
    public internal(set) var status: DownloadItem.Status = .queued
    public internal(set) var failure: String?
    public internal(set) var received: Int64 = 0
    public internal(set) var expected: Int64?
    /// Where the audio came from and what it is, read from the file as for streaming.
    public internal(set) var candidate: MusicCandidate?
    public internal(set) var probe: MusicProbeResult?
    /// The audio file, relative to the song's folder.
    public internal(set) var media: String?
    /// Bytes on disk once finished.
    public internal(set) var size: Int64 = 0
    public internal(set) var finished: Date?

    public var id: String { track.id }
    /// 0...1 by bytes; 0 until the size is known.
    public var fraction: Double {
        if status == .completed { return 1 }
        guard let expected, expected > 0 else { return 0 }
        return min(1, Double(received) / Double(expected))
    }
    /// Why caching stopped, for the song's menu (#11042, #11047): the stored failure, trimmed, and
    /// only while the song stands failed, so a finished or retried song never shows a stale reason.
    /// Nil when no reason was stored; the menu then says only that caching failed.
    public var failureReason: String? {
        guard status == .failed else { return nil }
        let reason = failure?.trimmingCharacters(in: .whitespacesAndNewlines)
        return reason?.isEmpty == false ? reason : nil
    }
    public var isActive: Bool { status == .downloading || status == .finishing }
    /// Not finished: running, waiting or failed.
    public var isPending: Bool { status != .completed }
}

/// An album or playlist downloaded as a whole: its songs in their order, so Downloaded Songs can
/// list it again. A song kept by two of them is saved once.
public struct MusicDownloadedCollection: Codable, Identifiable, Hashable, Sendable {
    public internal(set) var collection: MusicCollection
    public internal(set) var trackIDs: [String]
    public internal(set) var added: Date
    public var id: String { collection.id }
}

/// Downloaded songs and the queue that fetches them, beside the episode downloads. Each song is
/// resolved as playing it would be (best channel, lossless first) and saved by the same transfer
/// as an episode, so a stopped download continues and an expired link is resolved again.
@MainActor @Observable public final class MusicDownloadLibrary {
    public static let shared = MusicDownloadLibrary()
    /// A song is one file, so a couple at a time is enough to keep the connection busy.
    static let simultaneous = 2

    public private(set) var items: [MusicDownload] = []
    /// Albums and playlists downloaded from their pages, most recent first.
    public private(set) var collections: [MusicDownloadedCollection] = []
    public let root: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var running: [String: (run: UUID, task: Task<Void, Never>, meter: DownloadMeter)] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var savedAt = Date.distantPast
    /// The songs' and albums' rows (`DownloadIndex`); nil keeps them in their JSON files.
    @ObservationIgnored private var indexFile: Database?
    /// A JSON list that couldn't be decoded at load and was set aside (`DamagedFile`): an empty list is not
    /// written back over where it lived until the library holds something again.
    @ObservationIgnored private var indexWasDamaged = false
    @ObservationIgnored private var collectionIndexWasDamaged = false
    @ObservationIgnored private let songRows = DownloadIndex.List<MusicDownload>("songs", id: \.id)
    @ObservationIgnored private let collectionRows = DownloadIndex.List<MusicDownloadedCollection>("collections", id: \.id)
    /// Called each time a download starts running. The iOS app uses it to keep downloads going in the background.
    @ObservationIgnored public var onStart: (@MainActor () -> Void)?
    /// Posted by `remove(_:)` with the removed song IDs under `removedIDsKey`, after their files are gone (#9913):
    /// a song playing from its saved file would otherwise play on from the deleted file. Not for a duplicate, whose song
    /// is still saved, nor for files that went away by themselves.
    public nonisolated static let removedNotification = Notification.Name("MusicDownloadLibrary.removed")
    public nonisolated static let removedIDsKey = "ids"
    /// Finds a song's channel; nil asks as playing would (`resolve`). Tests set it.
    @ObservationIgnored var resolver: ((MusicTrack) async throws -> Channel)?
    /// The channels the listener picked by hand while playing, by song ID: a download asks that one first. Asking anew,
    /// it saved the channel just turned away from, a version without the singer for one (#9948).
    @ObservationIgnored private(set) var picked: [String: MusicCandidate] = [:]
    /// How many times each song waited for the channels' request budgets (`budgetWait`).
    @ObservationIgnored private var budgetWaits: [String: Int] = [:]
    /// No song starts before this: the channels' request budgets are spent (`hold`).
    @ObservationIgnored private(set) var heldUntil: Date?
    @ObservationIgnored private var holdTask: Task<Void, Never>?

    /// The channels allow so many requests in five minutes (`MusicHealth.budgets`), and an album or playlist asks for one
    /// or more a song. Past them a song waits in the queue for the window to free up, up to all of it and a few times:
    /// no one is listening for it.
    static let budgetRetries = 4
    static let longestBudgetWait: TimeInterval = 6 * 60

    public init(root: URL = MusicDownloadLibrary.defaultRoot) {
        self.root = root
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var folder = root; try? folder.setResourceValues(values)
        #endif
        load()
        Task { @MainActor in self.schedule() }
    }

    /// Inside the episode downloads' folder, so the system keeps (or on tvOS clears) both alike.
    public nonisolated static var defaultRoot: URL { DownloadLibrary.defaultRoot.appending(path: "Music") }

    public var completed: [MusicDownload] { items.filter { $0.status == .completed } }
    public var pending: [MusicDownload] { items.filter(\.isPending) }
    /// Bytes the finished songs take.
    public var size: Int64 { completed.reduce(0) { $0 + $1.size } }

    public func item(for track: MusicTrack) -> MusicDownload? { item(id: track.id) }
    public func item(id: String) -> MusicDownload? { items.first { $0.id == id } }
    public func collection(id: String) -> MusicDownloadedCollection? { collections.first { $0.id == id } }
    /// An album's or playlist's songs that are saved or on their way, in its order.
    public func items(in collection: MusicDownloadedCollection) -> [MusicDownload] { collection.trackIDs.compactMap { item(id: $0) } }
    /// Songs on their way that are paused, and none running or waiting: Resume All rather than Pause All.
    public var isPaused: Bool {
        pending.contains { $0.status == .paused } && !pending.contains { $0.status == .queued || $0.isActive }
    }

    // MARK: Queue

    /// Queues the songs not saved yet, in order; failed and paused ones are tried again. Songs from an
    /// album's or playlist's page remember it, so Downloaded Songs lists it with them.
    public func download(_ tracks: [MusicTrack], from collection: MusicCollection? = nil) {
        if let collection {
            collections.removeAll { $0.id == collection.id }
            collections.insert(MusicDownloadedCollection(collection: collection, trackIDs: tracks.map(\.id), added: Date()), at: 0)
            saveCollections()
        }
        for track in tracks {
            if let existing = item(for: track) {
                if existing.status == .failed || existing.status == .paused { update(existing.id) { $0.status = .queued; $0.failure = nil } }
                continue
            }
            items.append(MusicDownload(track: track, created: Date()))
        }
        save(); schedule()
    }

    /// The listener switched `track` to `candidate`, and it plays.
    public func remember(_ candidate: MusicCandidate, for track: MusicTrack) { picked[track.id] = candidate }

    /// Puts a failed download back in the queue.
    public func retry(_ id: String) {
        guard let item = item(id: id), item.status == .failed || item.status == .paused else { return }
        update(id) { $0.status = .queued; $0.failure = nil }
        save(); schedule()
    }

    /// Stops and deletes songs, saved or not, with covers no other saved song shows.
    public func remove(_ ids: [String]) {
        delete(ids)
        NotificationCenter.default.post(name: Self.removedNotification, object: self, userInfo: [Self.removedIDsKey: ids])
    }

    private func delete(_ ids: [String]) {
        let covers = Set(items.filter { ids.contains($0.id) }.compactMap(\.track.artwork))
        var leaving: [URL] = []
        var stopped: [(id: String, task: Task<Void, Never>)] = []
        for id in ids {
            if let task = running[id]?.task { stopped.append((id, task)) }
            stop(id)
            if let folder = setAside(folder(id)) { leaving.append(folder) }
        }
        items.removeAll { ids.contains($0.id) }
        let kept = Set(items.compactMap(\.track.artwork))
        for cover in covers.subtracting(kept) { try? FileManager.default.removeItem(at: Self.artworkFile(for: cover)) }
        // An album or playlist goes once none of its songs is left.
        let removed = Set(ids)
        collections = collections.compactMap { entry in
            var entry = entry
            entry.trackIDs.removeAll { removed.contains($0) }
            return entry.trackIDs.isEmpty ? nil : entry
        }
        save(); saveCollections(); schedule()
        let deleting = Self.deleteFolders(leaving)
        guard !stopped.isEmpty else { return }
        Task { @MainActor [weak self] in
            await deleting?.value
            // A cancelled transfer may still be writing to its folder when setAside runs, as an
            // episode's could (#11055): wait for it to finish unwinding, then remove anything it
            // recreated — its folder, and a cover no song still kept shows. A song downloaded
            // again meanwhile is left alone.
            var trailing: [URL] = []
            for (id, task) in stopped {
                await task.value
                guard let self, self.item(id: id) == nil else { continue }
                if let folder = self.setAside(self.folder(id)) { trailing.append(folder) }
            }
            await Self.deleteFolders(trailing)?.value
            guard let self else { return }
            let stillKept = Set(self.items.compactMap(\.track.artwork))
            for cover in covers.subtracting(stillKept) { try? FileManager.default.removeItem(at: Self.artworkFile(for: cover)) }
        }
    }

    /// Moves a song's folder out of the way at once, for `deleteFolders` to empty off the main
    /// thread, as an episode's folder is moved (`DownloadLibrary`).
    private func setAside(_ folder: URL) -> URL? {
        let files = FileManager.default
        guard files.fileExists(atPath: folder.path) else { return nil }
        let target = leftovers.appending(path: UUID().uuidString)
        do {
            try files.createDirectory(at: leftovers, withIntermediateDirectories: true)
            try files.moveItem(at: folder, to: target)
            return target
        } catch {
            try? files.removeItem(at: folder)
            return nil
        }
    }
    /// Deleted songs whose files are still going. What the app was closed on goes at the next launch.
    private var leftovers: URL { root.appending(path: "Removed") }
    @discardableResult
    private nonisolated static func deleteFolders(_ folders: [URL]) -> Task<Void, Never>? {
        guard !folders.isEmpty else { return nil }
        return Task.detached(priority: .utility) {
            for folder in folders {
                Transfer.discardCopies(of: folder)
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
    /// What a launch before was closed on, and song folders outside the index (a cancelled
    /// transfer's, a crash's), as episodes are swept (#11055). Only with an index that could be
    /// read: without one, every song would look orphaned. A set-aside damaged list counts as
    /// unread too: its songs are the ones that would look orphaned.
    private func deleteLeftovers(indexReadable: Bool) {
        var stale = (try? FileManager.default.contentsOfDirectory(at: leftovers, includingPropertiesForKeys: nil)) ?? []
        if indexReadable, !DamagedFile.exists(beside: index), !DamagedFile.exists(beside: index, stem: "songs-rows") {
            let known = Set(items.map { folder($0.id).lastPathComponent })
            let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for url in entries where !known.contains(url.lastPathComponent)
                && url.lastPathComponent != "Artwork" && url.lastPathComponent != "Removed" {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true, let moved = setAside(url) {
                    stale.append(moved)
                }
            }
        }
        Self.deleteFolders(stale)
    }

    /// Removes an album or playlist with its songs, except those another saved one also keeps.
    public func remove(collection id: String) {
        guard let entry = collection(id: id) else { return }
        collections.removeAll { $0.id == id }
        let shared = Set(collections.flatMap(\.trackIDs))
        remove(entry.trackIDs.filter { !shared.contains($0) })
    }

    /// Forgets saved songs whose file is gone: deleted or moved away in Finder, or cleared by tvOS to
    /// free space. They play from the network again and can be downloaded again.
    public func forgetMissing() {
        let missing = items.filter { $0.status == .completed && !hasMedia($0) }.map(\.id)
        if !missing.isEmpty { delete(missing) }
    }

    /// Completed cached songs that duplicate another completed copy (same normalized title, artists, and version
    /// tags), keeping the largest file (and newest when sizes tie) in each group (#8875).
    public var duplicateIDs: [String] {
        duplicatePairs.map(\.remove)
    }

    private var duplicatePairs: [(remove: String, keep: String)] {
        var groups: [MusicDownloadDuplicateKey: [MusicDownload]] = [:]
        for item in completed {
            let key = MusicDownloadDuplicateKey(track: item.track)
            guard !key.title.isEmpty, !key.artists.isEmpty else { continue }
            groups[key, default: []].append(item)
        }
        var pairs: [(remove: String, keep: String)] = []
        for group in groups.values where group.count > 1 {
            let sorted = group.sorted { lhs, rhs in
                if lhs.size != rhs.size { return lhs.size > rhs.size }
                return (lhs.finished ?? lhs.created) > (rhs.finished ?? rhs.created)
            }
            // One artist can have two songs of the same name ("Intro"), so the lengths have to agree too.
            var kept: [MusicDownload] = []
            for item in sorted {
                if let keep = kept.first(where: { Self.sameLength($0.track, item.track) }) {
                    pairs.append((remove: item.id, keep: keep.id))
                } else {
                    kept.append(item)
                }
            }
        }
        return pairs
    }

    /// Within three seconds; a song of unknown length only matches one on the same album.
    private static func sameLength(_ a: MusicTrack, _ b: MusicTrack) -> Bool {
        if let a = a.duration, let b = b.duration, a > 0, b > 0 { return abs(a - b) <= 3 }
        guard let album = a.album, !album.isEmpty else { return false }
        return album == b.album
    }

    /// Removes completed duplicate songs, keeping the largest copy in each group and remapping saved album or
    /// playlist references to the kept copy (#8875).
    @discardableResult
    public func removeDuplicates() -> Int {
        let pairs = duplicatePairs
        guard !pairs.isEmpty else { return 0 }
        let replacement = Dictionary(uniqueKeysWithValues: pairs.map { ($0.remove, $0.keep) })
        collections = collections.map { entry in
            var entry = entry
            var seen: Set<String> = []
            entry.trackIDs = entry.trackIDs.compactMap { id in
                let mapped = replacement[id] ?? id
                return seen.insert(mapped).inserted ? mapped : nil
            }
            return entry
        }
        delete(pairs.map(\.remove))
        return pairs.count
    }

    /// Stops every song on its way and keeps it paused, also after a relaunch, until `resumeAll()`.
    public func pauseAll() {
        for item in items where item.status == .queued || item.isActive {
            stop(item.id)
            update(item.id) { $0.status = .paused }
        }
        save(); schedule()
    }

    /// Puts every failed song back in the queue.
    public func retryFailed() {
        for item in items where item.status == .failed { update(item.id) { $0.status = .queued; $0.failure = nil } }
        save(); schedule()
    }

    /// Puts paused songs back in the queue; they continue from where they stopped.
    public func resumeAll() {
        for item in items where item.status == .paused { update(item.id) { $0.status = .queued } }
        save(); schedule()
    }

    /// Stops running downloads without failing them, for when the app goes to the background:
    /// they continue from where they were on `wake()`.
    public func suspend() {
        for id in running.keys { stop(id); update(id) { $0.status = .queued } }
        save()
    }
    public func wake() { schedule() }

    private func schedule() {
        if let heldUntil, heldUntil > Date() {
            // Waiting for request budgets (`hold`): songs already running go on, no other starts.
        } else {
            heldUntil = nil
            for item in items where item.status == .queued {
                guard running.count < Self.simultaneous else { break }
                start(item.id)
            }
        }
        if running.isEmpty { ticker?.cancel(); ticker = nil }
        else if ticker == nil {
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.tick()
                }
            }
        }
    }

    private func start(_ id: String) {
        guard let track = item(id: id)?.track else { return }
        let run = UUID(), meter = DownloadMeter(), folder = folder(id)
        update(id) { $0.status = .downloading; $0.failure = nil }
        let transfer = Transfer(folder: folder, meter: meter, session: session, resolve: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.resolve(id, run: run)
        }, note: { [weak self] note in
            await self?.apply(note, to: id, run: run)
        })
        let task = Task { [weak self] in
            do {
                var media = try await transfer.run(), mergedMP3 = false
                // An HLS song whose segments are packed MP3 (labelled AAC in the playlist, #10483)
                // plays as silence from index.m3u8; merged into one MP3 it plays at once.
                if media == "index.m3u8", let merged = await Self.mergingPackedMP3(in: folder) {
                    media = merged; mergedMP3 = true
                    Self.dropPlaylist(in: folder)
                }
                // Lyrics and the cover are extras: the song is saved without them if they fail. Talk has no lyrics to look for.
                let platform = self?.item(id: id)?.candidate?.platform
                if track.source?.podcastKey == nil, let lyrics = await MusicLyricsLoader().lyrics(for: track, playing: platform), let data = try? JSONEncoder().encode(lyrics) {
                    try? data.write(to: folder.appending(path: "lyrics.json"), options: .atomic)
                }
                await Self.saveArtwork(track.artwork)
                let size = DownloadLibrary.allocatedSize(folder)
                self?.budgetWaits[id] = nil
                self?.finish(id, run: run) {
                    $0.status = .completed; $0.media = media; $0.size = size; $0.finished = Date(); $0.received = size
                    if mergedMP3 { $0.probe?.format.codec = .mp3 }
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                // Past the channels' request budgets the song waits in the queue, and no other starts meanwhile: each
                // song after it failed the same way at once, a whole album in seconds, though the channels answer again
                // within minutes.
                if let self, let wait = self.budgetWait(id, after: error) {
                    Diagnostics.shared.record(.info, "music", "download waiting \(Int(wait.rounded(.up)))s for request budgets")
                    self.hold(for: wait)
                    self.finish(id, run: run) { $0.status = .queued }
                    return
                }
                Diagnostics.shared.failure("music", "download failed", error)
                self?.finish(id, run: run) { $0.status = .failed; $0.failure = error.localizedDescription }
            }
        }
        running[id] = (run, task, meter)
        onStart?()
    }

    /// How long the song waits for the channels' request budgets after `error`, or nil when it failed.
    private func budgetWait(_ id: String, after error: Error) -> TimeInterval? {
        let waited = budgetWaits[id] ?? 0
        let wait = MusicQueue.budgetWait(after: MusicProviderError(error), retries: waited,
                                         limit: Self.budgetRetries, longest: Self.longestBudgetWait)
        budgetWaits[id] = wait == nil ? nil : waited + 1
        return wait
    }

    /// Starts no song for `wait` seconds, or longer if already held longer.
    private func hold(for wait: TimeInterval) {
        let until = Date().addingTimeInterval(wait)
        if let heldUntil, heldUntil >= until { return }
        heldUntil = until
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.heldUntil = nil
            self.schedule()
        }
    }

    /// Finds the song's channel now, as playing it would, and remembers which it was. The
    /// transfer asks again when the address expires.
    private func resolve(_ id: String, run: UUID) async throws -> Channel {
        guard let track = item(id: id)?.track else { throw CancellationError() }
        if let resolver {
            let channel = try await resolver(track)
            guard running[id]?.run == run else { throw CancellationError() }
            return channel
        }
        // A podcast episode downloads straight from its enclosure (#8140): no channel to find,
        // and the candidate/probe a downloaded song carries so playback can use the file.
        if let source = track.source, source.podcastKey != nil,
           let url = URL(string: source.address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            let codec: MusicCodec = switch url.pathExtension.lowercased() {
            case "mp3", "mpga": .mp3
            case "m4a", "m4b", "aac": .aac
            case "flac": .flac
            case "ogg", "oga", "opus": .vorbis
            case "wav": .wav
            default: .unknown
            }
            update(id) {
                $0.candidate = MusicCandidate(platform: .spider, songID: track.id, provider: MusicProviderID(rawValue: "podcast"))
                $0.probe = MusicProbeResult(format: MusicAudioFormat(codec: codec), duration: track.duration,
                                            completeness: .complete, evidence: [.header])
            }
            return Channel(name: track.title, url: url)
        }
        let preferences = MusicPreferences.load()
        // A song of the listener's own server downloads the original file from there.
        let resolver = MusicResolver(preferences: preferences), selection: MusicPlaybackSelection
        do {
            if let own = try await MusicOwnPlayback.selection(for: track, download: true) {
                selection = own
            } else if let choice = picked[id],
                      let chosen = try? await resolver.refresh(choice, track: track, preference: preferences.downloadPreference, cache: MusicStreamCache()) {
                selection = chosen
            } else {
                // Downloads follow their own quality setting when set (#8155), else the default.
                selection = try await resolver.select(track, preference: preferences.downloadPreference)
            }
        } catch MusicProviderError.noChannels where resolver.hasChannels {
            // LX Music sources were asked and had nothing for this song: said as the player says it, not as
            // "none of your subscriptions lists music channels", which sent listeners looking for a subscription (#5175).
            throw NoSourceCouldPlay()
        }
        guard running[id]?.run == run else { throw CancellationError() }
        update(id) { $0.candidate = selection.candidate; $0.probe = selection.probe }
        Diagnostics.shared.record(.info, "music", "download \(selection.candidate.provider.rawValue) \(selection.probe.format.label)")
        return Channel(name: track.title, url: selection.stream.url, headers: selection.stream.headers)
    }

    private struct NoSourceCouldPlay: LocalizedError {
        var errorDescription: String? { L10n.text("No LX Music source could play it.") }
    }

    private func apply(_ note: TransferNote, to id: String, run: UUID) {
        guard running[id]?.run == run else { return }
        switch note {
        case .prepared(let plan): update(id) { $0.expected = plan.expected }; tick()
        case .finishing: update(id) { $0.status = .finishing }
        }
    }

    private func finish(_ id: String, run: UUID, _ change: (inout MusicDownload) -> Void) {
        guard running[id]?.run == run else { return }
        tick()
        running[id] = nil
        update(id, change)
        save(); schedule()
    }

    private func stop(_ id: String) {
        running[id]?.task.cancel()
        running[id] = nil
    }

    private func tick() {
        for (id, entry) in running {
            let value = entry.meter.snapshot
            update(id) { item in
                item.received = value.received
                if let expected = value.expected { item.expected = expected }
            }
        }
        if Date().timeIntervalSince(savedAt) > 5 { save() }
    }

    private func update(_ id: String, _ change: (inout MusicDownload) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    // MARK: Playback

    /// A cached HLS song whose segments are packed MP3, merged into `media.mp3` in playlist
    /// order, or nil when it is anything else (#10483). The playlist may label the segments AAC;
    /// played as HLS they are silence until the player's window gives up and the song is resolved
    /// online again, every play. Encrypted (`#EXT-X-KEY`) and initialized (`#EXT-X-MAP`) lists are
    /// left as they are, and packed AAC is not merged: only MP3, whose frames concatenate as-is.
    nonisolated static func mergedPackedMP3(in folder: URL) -> String? {
        let manager = FileManager.default
        guard let text = try? String(contentsOf: folder.appending(path: "index.m3u8"), encoding: .utf8) else { return nil }
        var segments: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-MAP:") { return nil }
            if line.hasPrefix("#EXT-X-KEY:"), !line.contains("METHOD=NONE") { return nil }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard line.hasPrefix("parts/"), !line.contains("..") else { return nil }
            segments.append(line)
        }
        guard let first = segments.first,
              Self.isMP3(folder.appending(path: first)) else { return nil }
        let merged = folder.appending(path: "media.mp3"), partial = folder.appending(path: "media.mp3.partial")
        try? manager.removeItem(at: partial)
        guard manager.createFile(atPath: partial.path, contents: nil),
              let output = try? FileHandle(forWritingTo: partial) else { return nil }
        do {
            for segment in segments {
                let input = try FileHandle(forReadingFrom: folder.appending(path: segment))
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                    try output.write(contentsOf: chunk)
                }
                try input.close()
            }
            try output.close()
        } catch {
            try? output.close(); try? manager.removeItem(at: partial); return nil
        }
        try? manager.removeItem(at: merged)
        do { try manager.moveItem(at: partial, to: merged) } catch { try? manager.removeItem(at: partial); return nil }
        return "media.mp3"
    }

    private nonisolated static func mergingPackedMP3(in folder: URL) async -> String? {
        await Task.detached(priority: .utility) { mergedPackedMP3(in: folder) }.value
    }

    /// The playlist and its segments, once `media.mp3` stands in for them.
    nonisolated static func dropPlaylist(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: "index.m3u8"))
        try? FileManager.default.removeItem(at: folder.appending(path: "parts"))
    }

    /// MP3 rather than ADTS AAC, by the layer bits of the first frame. HLS starts packed segments of both kinds with an
    /// ID3 tag holding the time, so the frame is looked for after it.
    nonisolated static func isMP3(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard var head = try? handle.read(upToCount: 10).map({ [UInt8]($0) }) else { return false }
        if head.count == 10, head.starts(with: [0x49, 0x44, 0x33]) {
            let length = head[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) } + 10 + (head[5] & 0x10 != 0 ? 10 : 0)
            guard (try? handle.seek(toOffset: UInt64(length))) != nil, let frame = try? handle.read(upToCount: 3) else { return false }
            head = [UInt8](frame)
        }
        return head.count >= 3 && head[0] == 0xFF && head[1] & 0xE0 == 0xE0 && head[1] & 0x06 != 0
    }

    /// The saved file on this device, for exporting it.
    public func file(for item: MusicDownload) -> URL? {
        guard item.status == .completed, let media = item.media else { return nil }
        let file = folder(item.id).appending(path: media)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The saved file of a podcast episode (`MusicSourceEpisode.podcastKey`), when it is on this device.
    public func episodeFile(_ key: String) -> URL? {
        items.first { $0.status == .completed && $0.track.source?.podcastKey == key }.flatMap(file(for:))
    }

    /// The saved file as the song's channel, when it is on this device.
    public func localSelection(for track: MusicTrack) -> MusicPlaybackSelection? {
        guard let item = item(for: track), item.status == .completed, let media = item.media,
              let candidate = item.candidate, let probe = item.probe else { return nil }
        let file = folder(item.id).appending(path: media)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return MusicPlaybackSelection(track: track, candidate: candidate, stream: ResolvedMusicStream(url: file), probe: probe,
                                      degraded: !probe.format.isLossless, attempts: [], untried: [])
    }

    /// The lyrics saved with a song, if it had any.
    public func lyrics(for track: MusicTrack) -> MusicLyrics? {
        guard item(for: track)?.status == .completed,
              let data = try? Data(contentsOf: folder(track.id).appending(path: "lyrics.json")) else { return nil }
        return try? JSONDecoder().decode(MusicLyrics.self, from: data)
    }

    /// Where a saved song's cover is kept, by its address; the artwork loader looks here before
    /// the network. Songs of one album share it.
    public nonisolated static func artworkFile(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return defaultRoot.appending(path: "Artwork").appending(path: digest)
    }

    private nonisolated static func saveArtwork(_ url: URL?) async {
        guard let url else { return }
        let file = artworkFile(for: url)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let fetched: Data? = MusicOwnArtwork.handles(url) ? await MusicOwnArtwork.data(for: url) : try? await HTTPClient().get(url).0
        guard let data = fetched else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Persistence

    /// Song IDs hold ":"; the folder name keeps only letters and digits plain.
    func folder(_ id: String) -> URL { root.appending(path: id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id) }
    private var index: URL { root.appending(path: "music-downloads.json") }
    private var collectionIndex: URL { root.appending(path: "music-collections.json") }
    private func hasMedia(_ item: MusicDownload) -> Bool {
        guard let media = item.media else { return false }
        return FileManager.default.fileExists(atPath: folder(item.id).appending(path: media).path)
    }

    private func load() {
        let stored: [MusicDownload]
        var indexReadable = false
        if let database = DownloadIndex.open(root: root), let rows = try? database.write({ db in
            (try songRows.load(db, importing: index), try collectionRows.load(db, importing: collectionIndex))
        }) {
            indexFile = database
            collections = rows.1
            stored = rows.0
            indexReadable = true
        } else {
            if let data = try? Data(contentsOf: collectionIndex) {
                if let decoded = try? JSONDecoder().decode([MusicDownloadedCollection].self, from: data) {
                    collections = decoded
                } else {
                    DamagedFile.setAside(collectionIndex)
                    collectionIndexWasDamaged = true
                    Diagnostics.shared.record(.warning, "download", "music collections list can't be decoded; set aside")
                }
            } else {
                collectionIndexWasDamaged = DamagedFile.exists(beside: collectionIndex)
            }
            guard let data = try? Data(contentsOf: index) else {
                indexWasDamaged = DamagedFile.exists(beside: index)
                return
            }
            guard let decoded = try? JSONDecoder().decode([MusicDownload].self, from: data) else {
                DamagedFile.setAside(index)
                indexWasDamaged = true
                Diagnostics.shared.record(.warning, "download", "music downloads list can't be decoded; set aside")
                return
            }
            stored = decoded
            indexReadable = true
        }
        items = stored.compactMap { item in
            var item = item
            if item.status == .completed {
                // tvOS may have cleared the folder to free space, or the file was moved away.
                guard hasMedia(item) else { return nil }
            } else if item.isActive {
                item.status = .queued
            }
            return item
        }
        let kept = Set(items.map(\.id))
        collections = collections.compactMap { entry in
            var entry = entry
            entry.trackIDs.removeAll { !kept.contains($0) }
            return entry.trackIDs.isEmpty ? nil : entry
        }
        deleteLeftovers(indexReadable: indexReadable)
        mergeOldPackedMP3()
    }

    /// Songs cached before #10483 as packed-MP3 HLS, merged one after another away from the main thread: a large library
    /// is gigabytes to copy, which must not hold up the launch. The playlist goes only once the list names the new file.
    private func mergeOldPackedMP3() {
        let old = items.filter { $0.status == .completed && $0.media == "index.m3u8" }.map(\.id)
        guard !old.isEmpty else { return }
        Task { [weak self] in
            for id in old {
                guard let folder = self?.folder(id), let merged = await Self.mergingPackedMP3(in: folder) else { continue }
                guard let self, let index = self.items.firstIndex(where: { $0.id == id && $0.status == .completed && $0.media == "index.m3u8" }) else {
                    // Deleted while it merged: the merged file is not left behind as an orphan.
                    if let self, self.item(id: id) == nil { try? FileManager.default.removeItem(at: folder) }
                    continue
                }
                self.items[index].media = merged
                self.items[index].probe?.format.codec = .mp3
                self.save()
                Self.dropPlaylist(in: folder)
                let size = DownloadLibrary.allocatedSize(folder)
                self.items[index].size = size; self.items[index].received = size
                self.save()
            }
        }
    }

    /// The songs that changed since the last save, as rows; without the index file, the whole list as JSON.
    private func save() {
        savedAt = Date()
        if let database = DownloadIndex.current(&indexFile, root: root, lists: [songRows, collectionRows]) {
            return DownloadIndex.write([songRows.changes(items)], to: database)
        }
        guard !indexWasDamaged || !items.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(items) else { return }
        // The folder itself may have been deleted in Finder.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: index, options: .atomic)
        if !items.isEmpty { indexWasDamaged = false }
    }

    private func saveCollections() {
        if let database = DownloadIndex.current(&indexFile, root: root, lists: [songRows, collectionRows]) {
            return DownloadIndex.write([collectionRows.changes(collections)], to: database)
        }
        guard !collectionIndexWasDamaged || !collections.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(collections) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: collectionIndex, options: .atomic)
        if !collections.isEmpty { collectionIndexWasDamaged = false }
    }
}

private struct MusicDownloadDuplicateKey: Hashable {
    let title: String
    let artists: [String]
    let tags: Set<MusicVersionTag>

    init(track: MusicTrack) {
        title = Self.normalize(track.title)
        artists = track.artists.map(Self.normalize).filter { !$0.isEmpty }.sorted()
        tags = track.tags
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// The order Cached Songs lists its songs in (#10257, #10256).
public enum MusicDownloadSort: String, CaseIterable, Sendable {
    case recentlySaved, title, artist

    /// The downloads in this order, narrowed to those whose title, artist or album matches `query`
    /// (case and width folded, as search folds them). An empty query keeps them all.
    public func applied(to downloads: [MusicDownload], query: String = "") -> [MusicDownload] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = needle.isEmpty ? downloads : downloads.filter { download in
            let track = download.track
            return [track.title, track.artistLine, track.album ?? ""].contains {
                $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }
        }
        switch self {
        case .recentlySaved: return kept.sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) }
        case .title: return kept.sorted { $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending }
        case .artist:
            return kept.sorted {
                let order = $0.track.artistLine.localizedStandardCompare($1.track.artistLine)
                return order == .orderedSame
                    ? $0.track.title.localizedStandardCompare($1.track.title) == .orderedAscending
                    : order == .orderedAscending
            }
        }
    }
}

import Foundation
import Observation

/// A list of videos the viewer made and plays in its own order (#6024, #4690): whole titles, saved episodes and Cloud
/// Files videos, picked by hand instead of gathered by history. Its entries are favorite items (`FavoriteItem`), which
/// keep where a title is and never a playback address: a playlist entry plays the way a favorite does, from its source.
/// An entry need not be a favorite, and leaving the favorites keeps it here.
public struct VideoPlaylist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Playlists are listed in the order they were made.
    public var created: Date
    /// The entries in the order they play: added at the end, then moved by hand.
    public var items: [FavoriteItem]

    public init(id: String = UUID().uuidString, name: String, created: Date = Date(), items: [FavoriteItem] = []) {
        self.id = id; self.name = name; self.created = created; self.items = items
    }
}

/// Where a playlist started with Play stands (`VideoPlaylists.run`): the entry playing now, by its key, so moving or
/// adding entries while it plays doesn't lose the place. Kept only while the app runs.
public struct VideoPlaylistRun: Equatable, Sendable {
    public var playlistID: String
    public var itemKey: String
    /// New for every start, so work begun for an earlier start can tell it is stale.
    public var token: UUID

    public init(playlistID: String, itemKey: String, token: UUID = UUID()) {
        self.playlistID = playlistID; self.itemKey = itemKey; self.token = token
    }
}

/// What a playlist says when something it may be playing ends.
public enum VideoPlaylistStep: Equatable, Sendable {
    /// No playlist is playing, or what ended isn't the entry it was on (the viewer played something else): the usual end.
    case notPlaylist
    /// A whole title whose next episode plays first, the usual way.
    case withinItem
    /// The playlist's next entry.
    case next(FavoriteItem)
    /// That was the last entry: the playlist is done.
    case finished
}

public enum VideoPlaylistAddResult: Equatable, Sendable {
    case added
    /// It was there already; nothing changed.
    case alreadyThere
    /// The playlist holds `VideoPlaylists.maxItems` entries.
    case full
    /// A live channel or a song: those have their own lists.
    case unsupported
    /// No playlist has that id, or it could not be saved.
    case notSaved
}

extension FavoriteItem {
    /// Whether this entry is what `context` plays. A whole title is every episode of it, a saved episode that episode on
    /// any of the title's lines (the player may have switched the line), a Cloud Files file that file of its drive.
    public func plays(_ context: PlaybackHistoryContext) -> Bool {
        switch self {
        case .video(let video):
            return context.sourceKey != CloudFiles.sourceKey
                && context.id == EpisodeSkipSettings.scope(origin: video.origin, source: video.sourceKey, video: video.videoID)
        case .episode(let episode):
            return context.sourceKey != CloudFiles.sourceKey
                && context.id == EpisodeSkipSettings.scope(origin: episode.video.origin, source: episode.video.sourceKey, video: episode.video.videoID)
                && context.episodeName == episode.episodeName
        case .cloud(let file):
            return file.isFolder != true && context.sourceKey == CloudFiles.sourceKey && context.episodeFlag == file.driveKey && context.episodeID == file.fileID
        case .live, .music:
            return false
        }
    }
}

/// The viewer's video playlists, kept in user defaults beside the favorites, and so per profile, and in backups. Not synced
/// over iCloud yet. Bounded: at most `maxPlaylists` playlists of `maxItems` entries, names of `maxNameLength`.
@MainActor @Observable public final class VideoPlaylists {
    public private(set) var playlists: [VideoPlaylist] = []
    /// Why the last change could not be saved; the change was taken back. Nil once a change saves again.
    public private(set) var persistenceError: String?
    /// The playlist being played in order, while it plays (not saved).
    public private(set) var run: VideoPlaylistRun?

    nonisolated public static let maxPlaylists = 30
    nonisolated public static let maxItems = 200
    nonisolated public static let maxNameLength = 40
    nonisolated static let storageKey = "videoPlaylists"
    nonisolated static let compressedKey = "videoPlaylists.lzfse"
    /// A saved copy this build could not read whole (a damaged value, or an entry a newer build wrote): kept as it was,
    /// before the first save here replaces the list, so nothing it held is lost for good.
    nonisolated static let unreadableKey = "videoPlaylists.unreadable"
    /// The most the list may take: tvOS stops an app whose user defaults pass 1 MB (#6152).
    nonisolated static let jsonLimit = 1024 * 1024
    nonisolated static let compressedLimit = 256 * 1024

    #if os(tvOS)
    nonisolated public static let compressesByDefault = true
    #else
    nonisolated public static let compressesByDefault = false
    #endif

    private let defaults: UserDefaults
    private let compresses: Bool

    public init(defaults: UserDefaults = .standard, compresses: Bool = VideoPlaylists.compressesByDefault) {
        self.defaults = defaults
        self.compresses = compresses
        guard let data = Self.savedData(defaults) else { return }
        let read = Self.decode(data)
        playlists = read.playlists
        if !read.complete, defaults.object(forKey: Self.unreadableKey) == nil {
            // Packed where the list itself is: the whole of it would take most of what tvOS allows.
            let copy = compresses ? (try? (data as NSData).compressed(using: .lzfse) as Data) : data
            if let copy, copy.count <= (compresses ? Self.compressedLimit : Self.jsonLimit) { defaults.set(copy, forKey: Self.unreadableKey) }
            Diagnostics.shared.record(.warning, "playlists", "video playlists read in part; a copy is kept if it fits")
        }
    }

    // MARK: Reading

    public func playlist(id: String) -> VideoPlaylist? { playlists.first { $0.id == id } }

    public func contains(_ item: FavoriteItem, in id: String) -> Bool {
        playlist(id: id)?.items.contains { $0.key == item.key } == true
    }

    /// The playlists that hold `item`, in their order.
    public func holding(_ item: FavoriteItem) -> [VideoPlaylist] {
        playlists.filter { playlist in playlist.items.contains { $0.key == item.key } }
    }

    /// Whole titles, saved episodes and Cloud Files files: what a video playlist holds.
    public nonisolated static func accepts(_ item: FavoriteItem) -> Bool {
        switch item {
        case .video, .episode: true
        case .cloud(let file): file.isFolder != true
        case .live, .music: false
        }
    }

    // MARK: Changing

    /// A new playlist at the end, with `items` in it. A blank name becomes `fallback`, numbered when that name is taken.
    /// Nil when there are `maxPlaylists` already, or it could not be saved.
    @discardableResult
    public func create(named name: String, fallback: String, with items: [FavoriteItem] = [], now: Date = Date()) -> String? {
        guard playlists.count < Self.maxPlaylists else { return nil }
        let typed = Self.cleanName(name)
        let playlist = VideoPlaylist(name: typed.isEmpty ? unusedName(Self.cleanName(fallback)) : typed, created: now,
                                     items: Self.cleanItems(items))
        return commit(playlists + [playlist]) ? playlist.id : nil
    }

    /// A blank name keeps the old one.
    public func rename(_ id: String, to name: String) {
        let name = Self.cleanName(name)
        guard !name.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }), playlists[index].name != name else { return }
        var next = playlists
        next[index].name = name
        commit(next)
    }

    /// Removes the playlist; its entries stay wherever else they are (favorites, history). The run stops with it.
    public func delete(_ id: String) {
        let next = playlists.filter { $0.id != id }
        guard next.count != playlists.count, commit(next) else { return }
        if run?.playlistID == id { run = nil }
    }

    /// Adds `item` at the end of the playlist.
    @discardableResult
    public func add(_ item: FavoriteItem, to id: String) -> VideoPlaylistAddResult {
        guard Self.accepts(item) else { return .unsupported }
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return .notSaved }
        guard !playlists[index].items.contains(where: { $0.key == item.key }) else { return .alreadyThere }
        guard playlists[index].items.count < Self.maxItems else { return .full }
        var next = playlists
        next[index].items.append(item)
        return commit(next) ? .added : .notSaved
    }

    /// Takes the entry with this key out of the playlist.
    public func remove(_ key: String, from id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }), playlists[index].items.contains(where: { $0.key == key }) else { return }
        var next = playlists
        next[index].items.removeAll { $0.key == key }
        commit(next)
    }

    /// Moves the entry with this key to `position` (0 is the first; past the end is the last). Returns whether the
    /// order changed.
    @discardableResult
    public func move(_ key: String, in id: String, to position: Int) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }),
              let from = playlists[index].items.firstIndex(where: { $0.key == key }) else { return false }
        var items = playlists[index].items
        let item = items.remove(at: from)
        let to = min(max(position, 0), items.count)
        guard to != from else { return false }
        items.insert(item, at: to)
        var next = playlists
        next[index].items = items
        return commit(next)
    }

    /// Moves the entry one place earlier (`by: -1`) or later (`by: 1`).
    @discardableResult
    public func move(_ key: String, in id: String, by offset: Int) -> Bool {
        guard let from = playlist(id: id)?.items.firstIndex(where: { $0.key == key }) else { return false }
        return move(key, in: id, to: from + offset)
    }

    /// Puts a backup's playlists in place, merged by the caller. The run ends when its playlist is gone.
    public func restore(_ next: [VideoPlaylist]) {
        let kept = next.prefix(Self.maxPlaylists).map { playlist in
            var playlist = playlist
            let name = Self.cleanName(playlist.name)
            playlist.name = name.isEmpty ? "?" : name
            playlist.items = Self.cleanItems(playlist.items)
            return playlist
        }
        guard kept != playlists, commit(kept) else { return }
        if let run, playlist(id: run.playlistID) == nil { self.run = nil }
    }

    /// Titles and episodes of a subscription whose address changed (#982), under the new address, like the favorites;
    /// an entry that becomes the same as one already in the playlist is kept once.
    public func moveOrigin(from old: URL, to new: URL) {
        var changed = false
        func relocated(_ video: FavoriteVideo) -> FavoriteVideo {
            guard video.origin.absoluteString == old.absoluteString else { return video }
            changed = true
            var video = video
            video.origin = new
            return video
        }
        let next = playlists.map { playlist -> VideoPlaylist in
            var playlist = playlist
            playlist.items = Self.cleanItems(playlist.items.map { item in
                switch item {
                case .video(let video): return .video(relocated(video))
                case .episode(var episode): episode.video = relocated(episode.video); return .episode(episode)
                default: return item
                }
            })
            return playlist
        }
        guard changed else { return }
        // The run follows its entry under the new key.
        let runItem = run.flatMap { run in playlist(id: run.playlistID)?.items.first { $0.key == run.itemKey } }
        guard commit(next) else { return }
        if let runItem {
            let moved: FavoriteItem
            switch runItem {
            case .video(let video): moved = .video(relocated(video))
            case .episode(var episode): episode.video = relocated(episode.video); moved = .episode(episode)
            default: moved = runItem
            }
            run?.itemKey = moved.key
        }
    }

    /// `base`, or `base 2`, `base 3`… when a playlist has that name.
    public func unusedName(_ base: String) -> String {
        let taken = Set(playlists.map(\.name))
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: Playing in order

    /// Starts the playlist at entry `index`: the entry to play, nil when there is none.
    public func start(_ id: String, at index: Int = 0) -> FavoriteItem? {
        guard let item = playlist(id: id)?.items[safe: index] else { return nil }
        run = VideoPlaylistRun(playlistID: id, itemKey: item.key)
        return item
    }

    /// The viewer stopped playing the playlist in order.
    public func stop() { run = nil }

    /// Whether the run is still the one `token` started.
    public func isCurrent(_ token: UUID) -> Bool { run?.token == token }

    /// Whether `context` is the run's entry and that entry is one episode or file: then the player must not queue the
    /// title's next episode or the folder's next file, since the playlist's next entry comes after it.
    public func endsAtItem(_ context: PlaybackHistoryContext?) -> Bool {
        guard let context, let run, let item = playlist(id: run.playlistID)?.items.first(where: { $0.key == run.itemKey }),
              item.plays(context) else { return false }
        if case .video = item { return false }
        return true
    }

    /// What follows when `context` ended. The run moves to the next entry `isPlayable` lets play (an entry whose source
    /// is gone is passed over), and stops when the playlist is done or what ended wasn't its entry.
    public func step(afterEnding context: PlaybackHistoryContext?, hasNextEpisode: Bool,
                     isPlayable: (FavoriteItem) -> Bool = { _ in true }) -> VideoPlaylistStep {
        guard let run, let playlist = playlist(id: run.playlistID) else { return .notPlaylist }
        let result = Self.step(in: playlist, current: run.itemKey, ending: context, hasNextEpisode: hasNextEpisode, isPlayable: isPlayable)
        switch result {
        case .next(let item): self.run?.itemKey = item.key
        case .finished, .notPlaylist: self.run = nil
        case .withinItem: break
        }
        return result
    }

    /// `step(afterEnding:)` for one playlist, changing nothing.
    public nonisolated static func step(in playlist: VideoPlaylist, current key: String, ending context: PlaybackHistoryContext?,
                                        hasNextEpisode: Bool, isPlayable: (FavoriteItem) -> Bool = { _ in true }) -> VideoPlaylistStep {
        guard let context, let index = playlist.items.firstIndex(where: { $0.key == key }), playlist.items[index].plays(context) else {
            return .notPlaylist
        }
        if case .video = playlist.items[index], hasNextEpisode { return .withinItem }
        guard let next = playlist.items[(index + 1)...].first(where: isPlayable) else { return .finished }
        return .next(next)
    }

    // MARK: Saving

    /// Saves `next` as the playlists. When it can't be saved (too big for the device, or not encodable) nothing changes
    /// and `persistenceError` says so.
    @discardableResult
    private func commit(_ next: [VideoPlaylist]) -> Bool {
        guard let data = try? JSONEncoder().encode(next), data.count <= Self.jsonLimit else {
            persistenceError = L10n.text("The playlist is too large to save.")
            return false
        }
        if compresses {
            guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data, packed.count <= Self.compressedLimit else {
                persistenceError = L10n.text("The playlist is too large to save.")
                return false
            }
            defaults.set(packed, forKey: Self.compressedKey)
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(data, forKey: Self.storageKey)
        }
        playlists = next
        persistenceError = nil
        return true
    }

    nonisolated static func savedData(_ defaults: UserDefaults) -> Data? {
        if let packed = defaults.data(forKey: compressedKey), let data = try? (packed as NSData).decompressed(using: .lzfse) as Data {
            return data
        }
        return defaults.data(forKey: storageKey)
    }

    /// The saved playlists, entry by entry: an entry or a playlist that can't be read is passed over instead of costing
    /// the rest. `complete` is false when anything was passed over or cut to the limits.
    nonisolated static func decode(_ data: Data) -> (playlists: [VideoPlaylist], complete: Bool) {
        guard let rows = try? JSONDecoder().decode([Lossy<StoredPlaylist>].self, from: data) else { return ([], false) }
        var complete = true
        var seen = Set<String>()
        var result: [VideoPlaylist] = []
        for row in rows {
            guard let stored = row.value, seen.insert(stored.id).inserted else { complete = false; continue }
            guard result.count < maxPlaylists else { complete = false; break }
            let read = stored.items.compactMap(\.value)
            let items = cleanItems(read)
            let name = cleanName(stored.name)
            if read.count != stored.items.count || items.count != read.count || name != stored.name || name.isEmpty { complete = false }
            result.append(VideoPlaylist(id: stored.id, name: name.isEmpty ? "?" : name, created: stored.created, items: items))
        }
        return (result, complete)
    }

    /// Trimmed, on one line, without control characters, at most `maxNameLength` characters.
    nonisolated static func cleanName(_ name: String) -> String {
        let line = name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        return String(line.trimmingCharacters(in: .whitespaces).prefix(maxNameLength))
    }

    /// The entries a playlist can hold, each once, at most `maxItems`.
    nonisolated static func cleanItems(_ items: [FavoriteItem]) -> [FavoriteItem] {
        var seen = Set<String>()
        return Array(items.filter { accepts($0) && seen.insert($0.key).inserted }.prefix(maxItems))
    }
}

/// A playlist as saved, with its entries read one by one.
private struct StoredPlaylist: Decodable {
    var id: String
    var name: String
    var created: Date
    var items: [Lossy<FavoriteItem>]
}

/// A value read if it can be, else nil, so one bad element doesn't cost the whole list.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

import Foundation
import CoreGraphics
import Observation

/// The photo a playlist was given (#3552), kept in a file beside the playlists and drawn in place of the
/// first song's cover. The playlists themselves live in user defaults; a picture does not belong there.
public enum MusicPlaylistArtwork {
    static var root: URL {
        #if os(tvOS)
        // tvOS apps have no persistent Application Support; Caches is what they keep.
        URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MusicPlaylists", directoryHint: .isDirectory)
        #else
        URL.applicationSupportDirectory.appending(path: "com.tvbox.yingxia/MusicPlaylists", directoryHint: .isDirectory)
        #endif
    }
    public static func file(id: String) -> URL { root.appending(path: id + ".jpg") }

    /// The picked picture's data (JPEG, HEIC, PNG…) as a JPEG at most 512 pixels on its longer side;
    /// nil when it isn't an image.
    public static func prepare(_ data: Data) -> Data? { NovelBackgroundImage.prepare(data, maxPixels: 512) }

    public static func save(_ jpeg: Data, id: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try jpeg.write(to: file(id: id), options: .atomic)
    }

    /// The saved photo, decoded; nil when the playlist has none. Off the main thread by the caller.
    public static func load(id: String) -> CGImage? {
        guard let data = try? Data(contentsOf: file(id: id)) else { return nil }
        return NovelBackgroundImage.decode(data, maxPixels: 512)
    }

    public static func exists(id: String) -> Bool { FileManager.default.fileExists(atPath: file(id: id).path) }

    public static func remove(id: String) { try? FileManager.default.removeItem(at: file(id: id)) }
}

/// A playlist the listener made (#1568): a name and songs, in the order they were added.
public struct MusicPlaylist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var tracks: [MusicTrack]
    public var created: Date
    /// Made on another device whose songs were too many to send through iCloud (`MusicPlaylistSync`): only the name came,
    /// and the songs added here stay on this device. False for every playlist made here.
    public var songsElsewhere: Bool

    public init(id: String = UUID().uuidString, name: String, tracks: [MusicTrack] = [], created: Date = Date(), songsElsewhere: Bool = false) {
        self.id = id; self.name = name; self.tracks = tracks; self.created = created; self.songsElsewhere = songsElsewhere
    }

    private enum CodingKeys: String, CodingKey { case id, name, tracks, created, songsElsewhere }

    /// Playlists saved (or backed up) before `songsElsewhere` was kept decode as made here.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        tracks = try container.decode([MusicTrack].self, forKey: .tracks)
        created = try container.decode(Date.self, forKey: .created)
        songsElsewhere = try container.decodeIfPresent(Bool.self, forKey: .songsElsewhere) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(tracks, forKey: .tracks)
        try container.encode(created, forKey: .created)
        if songsElsewhere { try container.encode(true, forKey: .songsElsewhere) }
    }
}

/// The listener's own playlists, newest first, kept in user defaults beside the favorites (and so per profile).
@MainActor @Observable public final class MusicPlaylists {
    public private(set) var playlists: [MusicPlaylist] = []
    private let defaults: UserDefaults
    /// Called after the listener changes the playlists (not after `adopt`), for iCloud sync (#1982).
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    /// How the playlists are saved: as JSON, or (Apple TV) compressed (#6152): see `Storage`.
    private let compresses: Bool

    #if os(tvOS)
    nonisolated public static let compressesByDefault = true
    #else
    nonisolated public static let compressesByDefault = false
    #endif

    public init(defaults: UserDefaults = .standard, compresses: Bool = MusicPlaylists.compressesByDefault) {
        self.defaults = defaults
        self.compresses = compresses
        if let saved = Storage.load(defaults) { playlists = saved }
    }

    public func playlist(_ id: String) -> MusicPlaylist? { playlists.first { $0.id == id } }

    /// A new playlist at the top. A blank name becomes `fallback`, numbered when that name is taken.
    @discardableResult public func create(name: String, fallback: String, tracks: [MusicTrack] = []) -> MusicPlaylist {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // A set, not a scan: an imported playlist may bring thousands.
        var seen = Set<String>()
        let unique = tracks.filter { seen.insert($0.id).inserted }
        let playlist = MusicPlaylist(name: typed.isEmpty ? unused(fallback) : typed, tracks: unique)
        playlists.insert(playlist, at: 0)
        changed()
        return playlist
    }

    /// Adds the songs not already in the playlist, at its start, in their order (#6236). Returns how many were added.
    @discardableResult public func add(_ tracks: [MusicTrack], to id: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        var seen = Set(playlists[index].tracks.map(\.id))
        let fresh = tracks.filter { seen.insert($0.id).inserted }
        if !fresh.isEmpty {
            playlists[index].tracks.insert(contentsOf: fresh, at: 0)
            changed()
        }
        return fresh.count
    }

    public func remove(_ track: MusicTrack, from id: String) { remove([track.id], from: id) }

    /// Takes these songs (by ID) out of the playlist at once, as several picked in its edit mode (#2022).
    /// Returns how many left.
    @discardableResult public func remove(_ ids: Set<String>, from id: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        let before = playlists[index].tracks.count
        playlists[index].tracks.removeAll { ids.contains($0.id) }
        let removed = before - playlists[index].tracks.count
        if removed > 0 { changed() }
        return removed
    }

    /// Moves songs from one playlist to another (#2022): added at the other's start (once), and gone from this one.
    /// Returns how many were added there; songs it already held leave this playlist all the same.
    @discardableResult public func move(_ tracks: [MusicTrack], from source: String, to target: String) -> Int {
        guard source != target, playlist(source) != nil, playlist(target) != nil else { return 0 }
        let added = add(tracks, to: target)
        remove(Set(tracks.map(\.id)), from: source)
        return added
    }

    /// A blank name keeps the old one.
    public func rename(_ id: String, to name: String) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = typed
        changed()
    }

    public func delete(_ id: String) {
        playlists.removeAll { $0.id == id }
        MusicPlaylistArtwork.remove(id: id)
        changed()
    }

    /// `name`, or `name 2`, `name 3`… when playlists already use it.
    private func unused(_ name: String) -> String {
        let taken = Set(playlists.map(\.name))
        guard taken.contains(name) else { return name }
        var number = 2
        while taken.contains("\(name) \(number)") { number += 1 }
        return "\(name) \(number)"
    }

    /// The playlists a backup restored, in their order (#3049).
    public func restore(_ playlists: [MusicPlaylist]) {
        var seen = Set<String>()
        self.playlists = playlists.filter { seen.insert($0.id).inserted }
        changed()
    }

    private func changed() {
        save()
        onChange?()
    }

    fileprivate func save() { Storage.save(playlists, to: defaults, compressed: compresses) }

    /// The saved playlists. tvOS aborts an app whose user defaults pass 1 MB (an Apple TV simulator dies on a 1.1 MB
    /// value), and iCloud sync brings up to `MusicPlaylistSync.budget` (600 KB) of songs from the phone: an imported
    /// playlist of about 800 songs beside the rest of the defaults stopped the TV app at every launch, since every launch
    /// merged the playlist again (#6152). Apple TV keeps them compressed under their own key (songs compress about 4.5:1),
    /// and keeps the last copy that fitted rather than save one that would still be too big.
    enum Storage {
        static let storageKey = "musicPlaylists"
        /// Where Apple TV keeps them, LZFSE-compressed.
        static let compressedKey = "musicPlaylists.lzfse"
        /// The most the compressed playlists may take in Apple TV's defaults.
        static let compressedLimit = 384 * 1024

        static func load(_ defaults: UserDefaults) -> [MusicPlaylist]? {
            if let packed = defaults.data(forKey: compressedKey),
               let data = try? (packed as NSData).decompressed(using: .lzfse) as Data,
               let saved = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
                return saved
            }
            guard let data = defaults.data(forKey: storageKey) else { return nil }
            return try? JSONDecoder().decode([MusicPlaylist].self, from: data)
        }

        static func save(_ playlists: [MusicPlaylist], to defaults: UserDefaults, compressed: Bool) {
            guard let data = try? JSONEncoder().encode(playlists) else { return }
            guard compressed else { defaults.set(data, forKey: storageKey); return }
            guard let packed = try? (data as NSData).compressed(using: .lzfse) as Data else { return }
            // Synced songs alone come to about 130 KB compressed; only a vast list made on the TV itself gets here. The
            // last copy that fitted stays.
            guard packed.count <= compressedLimit else {
                Diagnostics.shared.record(.warning, "music", "playlists are \(packed.count) bytes compressed, over the \(compressedLimit) byte limit; not saved")
                return
            }
            defaults.set(packed, forKey: compressedKey)
            // The JSON copy an earlier version saved goes, so the two never take room together.
            defaults.removeObject(forKey: storageKey)
        }
    }
}

/// One playlist as iCloud sync carries it (#1982): its name, when it was made and its songs. `tracks` is nil when the songs
/// were left out to keep within iCloud's room (`MusicPlaylists.syncValues(budget:)`): the name still travels, and a device
/// that already holds the songs keeps them.
public struct MusicPlaylistSync: Codable, Equatable, Sendable {
    public var name: String
    public var created: Date
    public var tracks: [MusicTrack]?

    public init(name: String, created: Date, tracks: [MusicTrack]?) {
        self.name = name; self.created = created; self.tracks = tracks
    }

    /// How many bytes of songs (as JSON, before iCloud sync compresses them) all playlists may carry together. iCloud
    /// key-value storage holds 1 MB for everything the app syncs, and one key at most `CloudSync.valueLimit` (256 KB)
    /// compressed. Catalog songs compress about 4.5:1: 1,750 of them filled this and came to 132 KB.
    public static let budget = 600 * 1024
}

extension MusicTrack {
    /// The song as synced and kept in synced lists: without `evidence`, which only explains a merge in diagnostics.
    public var syncCopy: MusicTrack {
        var copy = self
        copy.evidence = []
        return copy
    }
}

extension MusicPlaylists {
    /// Every playlist by ID, for iCloud sync. Newest first, each playlist's songs go along while they fit in `budget`
    /// bytes; a playlist that doesn't fit goes with its name only (smaller, older ones after it may still fit). One made
    /// elsewhere whose songs never came here never sends songs: what it holds here is not the whole list.
    public func syncValues(budget: Int = MusicPlaylistSync.budget) -> [String: MusicPlaylistSync] {
        let encoder = JSONEncoder()
        var left = budget
        var values: [String: MusicPlaylistSync] = [:]
        for playlist in playlists {
            var tracks: [MusicTrack]?
            if !playlist.songsElsewhere {
                let copies = playlist.tracks.map(\.syncCopy)
                let size = (try? encoder.encode(copies).count) ?? Int.max
                if size <= left { tracks = copies; left -= size }
            }
            values[playlist.id] = MusicPlaylistSync(name: playlist.name, created: playlist.created, tracks: tracks)
        }
        return values
    }

    /// The playlists merged with other devices', newest made first. A playlist that came without its songs keeps the songs
    /// this device has for it; a new one is made empty and marked `songsElsewhere`.
    public func adopt(_ synced: [CloudSyncItem<MusicPlaylistSync>]) {
        let local = Dictionary(playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = synced.map { item -> MusicPlaylist in
            let value = item.value
            guard var playlist = local[item.id] else {
                return MusicPlaylist(id: item.id, name: value.name, tracks: value.tracks ?? [], created: value.created,
                                     songsElsewhere: value.tracks == nil)
            }
            playlist.name = value.name
            playlist.created = value.created
            if let tracks = value.tracks { playlist.tracks = tracks; playlist.songsElsewhere = false }
            return playlist
        }
        let kept = Set(merged.map(\.id))
        for playlist in playlists where !kept.contains(playlist.id) { MusicPlaylistArtwork.remove(id: playlist.id) }
        playlists = merged.sorted { ($0.created, $0.id) > ($1.created, $1.id) }
        save()
    }
}

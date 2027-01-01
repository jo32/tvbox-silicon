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

/// How a playlist's page lists its songs (#6236): in the playlist's own order (the default: songs added since #7862 go on
/// top, and the listener arranges them by hand), by the date they were added either way round (#11756: "Date Added"
/// alone never said which end was on top), or by title, artist or album (#10903).
/// Kept per playlist (`MusicPlaylists.order(for:)`); picking one never changes the stored order.
public enum MusicPlaylistOrder: String, CaseIterable, Codable, Sendable {
    case custom, added, addedOldest, title, artist, album

    public var name: String {
        switch self {
        case .custom: L10n.text("Custom Order")
        case .added: L10n.text("Date Added") + " · " + L10n.text("Newest First")
        case .addedOldest: L10n.text("Date Added") + " · " + L10n.text("Oldest First")
        case .title: L10n.text("Title")
        case .artist: L10n.text("Artist")
        case .album: L10n.text("Album")
        }
    }

    public var symbol: String {
        switch self {
        case .custom: "list.number"
        case .added, .addedOldest: "calendar"
        case .title: "textformat"
        case .artist: "music.mic"
        case .album: "square.stack"
        }
    }
}

/// A playlist the listener made (#1568): a name and songs in its own order: the newest added on top (#7862), unless the
/// listener arranged them. Playlists from before #7862 keep the order they had, oldest added first.
public struct MusicPlaylist: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var tracks: [MusicTrack]
    public var created: Date
    /// When each song (by ID) was added, to whole seconds (#6236). Songs added before this was kept have none.
    public var added: [String: Date]
    /// Made on another device whose songs were too many to send through iCloud (`MusicPlaylistSync`): only the name came,
    /// and the songs added here stay on this device. False for every playlist made here.
    public var songsElsewhere: Bool
    /// The share link it was imported from (#6234), so it can be imported again to pick up new songs. Nil for a
    /// playlist made here or imported from a file or a pasted list.
    public var importedFrom: String?

    public init(id: String = UUID().uuidString, name: String, tracks: [MusicTrack] = [], created: Date = Date(), songsElsewhere: Bool = false,
                added: [String: Date] = [:], importedFrom: String? = nil) {
        self.id = id; self.name = name; self.tracks = tracks; self.created = created; self.songsElsewhere = songsElsewhere
        self.added = added; self.importedFrom = importedFrom
    }

    private enum CodingKeys: String, CodingKey { case id, name, tracks, created, songsElsewhere, added, importedFrom }

    /// Playlists saved (or backed up) before `songsElsewhere` was kept decode as made here.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        tracks = try container.decode([MusicTrack].self, forKey: .tracks)
        created = try container.decode(Date.self, forKey: .created)
        songsElsewhere = try container.decodeIfPresent(Bool.self, forKey: .songsElsewhere) ?? false
        // Playlists saved before dates were kept: every song undated.
        added = try container.decodeIfPresent([String: Date].self, forKey: .added) ?? [:]
        // Playlists imported before the link was kept have none to sync from.
        importedFrom = try container.decodeIfPresent(String.self, forKey: .importedFrom)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(tracks, forKey: .tracks)
        try container.encode(created, forKey: .created)
        if songsElsewhere { try container.encode(true, forKey: .songsElsewhere) }
        if !added.isEmpty { try container.encode(added, forKey: .added) }
        if let importedFrom { try container.encode(importedFrom, forKey: .importedFrom) }
    }

    /// The songs as the page lists and plays them in `order`. Date Added, newest first, puts the songs added last
    /// first; oldest first (#11756) is its mirror. Songs added together keep their order among themselves either
    /// way. Songs from before dates were kept come after the dated ones newest first, the later-added first, and
    /// before them oldest first, in their stored order: back then the stored order was the order they were added
    /// in, oldest first. Title, Artist and
    /// Album (#10903) sort by that field as shown, then by the next fields, so songs sharing an artist or an album
    /// stay together in title order; a song with no album sorts after the ones that have one. Ties keep the
    /// playlist's own order.
    public func tracks(in order: MusicPlaylistOrder) -> [MusicTrack] {
        switch order {
        case .custom:
            return tracks
        case .added, .addedOldest:
            let newestFirst = order == .added
            var dated: [(index: Int, track: MusicTrack, date: Date)] = []
            for (index, track) in tracks.enumerated() {
                if let date = added[track.id] { dated.append((index, track, date)) }
            }
            dated.sort { a, b in
                if a.date == b.date { return a.index < b.index }
                return newestFirst ? a.date > b.date : a.date < b.date
            }
            let listed = dated.map(\.track)
            let undated = tracks.filter { added[$0.id] == nil }
            return newestFirst ? listed + undated.reversed() : undated + listed
        case .title, .artist, .album:
            // The names are read once: a long list compares them thousands of times.
            let keyed = tracks.enumerated().map { (offset: $0.offset, track: $0.element, keys: Self.sortKeys($0.element, for: order)) }
            return keyed.sorted { a, b in
                for (x, y) in zip(a.keys, b.keys) where x != y {
                    // No album (an empty key last) goes after every named album.
                    if x.isEmpty != y.isEmpty { return y.isEmpty }
                    let result = x.localizedStandardCompare(y)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return a.offset < b.offset
            }.map(\.track)
        }
    }

    /// The fields a Title/Artist/Album listing compares, in order (#10903).
    private static func sortKeys(_ track: MusicTrack, for order: MusicPlaylistOrder) -> [String] {
        switch order {
        case .title: [track.displayTitle, track.displayArtistLine, track.displayAlbum ?? ""]
        case .artist: [track.displayArtistLine, track.displayAlbum ?? "", track.displayTitle]
        case .album: [track.displayAlbum ?? "", track.displayArtistLine, track.displayTitle]
        case .custom, .added, .addedOldest: []
        }
    }
}

/// The listener's own playlists, newest first, kept in user defaults beside the favorites (and so per profile).
@MainActor @Observable public final class MusicPlaylists {
    public private(set) var playlists: [MusicPlaylist] = []
    /// The saved list couldn't be decoded at load and its bytes were set aside (`DamagedFile`): an empty list
    /// is not saved (or synced) over it until the listener makes a playlist again.
    @ObservationIgnored private var listWasDamaged = false
    /// Each playlist's sort on its page (#6236), when not its own order. A choice of this device, not synced.
    public private(set) var orders: [String: MusicPlaylistOrder] = [:]
    private let defaults: UserDefaults
    static let ordersKey = "musicPlaylistOrders"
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
        let loaded = Storage.load(defaults)
        playlists = loaded.playlists
        listWasDamaged = loaded.blocked
        if loaded.blocked { DamagedFile.damaged("musicPlaylists") }
        // Bytes that couldn't be decoded are set aside beside the playlists' artwork, not read as no
        // playlists: a readable copy beside them (the plain list under a damaged compressed one) still loads.
        for damaged in loaded.damaged {
            DamagedFile.preserve(damaged.data, as: damaged.name, in: MusicPlaylistArtwork.root)
            Diagnostics.shared.record(.warning, "music", "saved playlists can't be decoded; set aside")
        }
        let savedOrders = defaults.dictionary(forKey: Self.ordersKey) as? [String: String] ?? [:]
        orders = savedOrders.compactMapValues(MusicPlaylistOrder.init(rawValue:))
    }

    public func playlist(_ id: String) -> MusicPlaylist? { playlists.first { $0.id == id } }

    /// How the playlist's page lists (and plays) its songs: its own order unless the listener picked another.
    public func order(for id: String) -> MusicPlaylistOrder { orders[id] ?? .custom }

    public func setOrder(_ order: MusicPlaylistOrder, for id: String) {
        orders[id] = order == .custom ? nil : order
        saveOrders()
    }

    private func saveOrders() {
        if orders.isEmpty { defaults.removeObject(forKey: Self.ordersKey) } else { defaults.set(orders.mapValues(\.rawValue), forKey: Self.ordersKey) }
    }

    /// The moment a song is added, to whole seconds: a date to the second sorts the same and saves smaller.
    nonisolated static func stamp(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    /// The songs of tracks the playlist does not hold yet, in order (#10899): a song already there under
    /// another catalog entry is skipped too, whether the entries share a catalog ID or are the same recording
    /// by title, version, artist and length. Grouped by title first, so a playlist of thousands stays cheap.
    static func unique(_ tracks: [MusicTrack], excluding existing: [MusicTrack] = []) -> [MusicTrack] {
        func identityKeys(_ track: MusicTrack) -> Set<String> {
            var keys: Set<String> = [track.id]
            for (platform, songID) in track.ids { keys.insert(platform.rawValue + ":" + songID) }
            if let qqSongID = track.qqSongID { keys.insert("qqSongID:" + qqSongID) }
            return keys
        }
        func songKey(_ track: MusicTrack) -> String {
            MusicMatching.baseTitle(track.title) + "|" + track.tags.sorted().map(\.rawValue).joined(separator: ",")
        }
        var seen = Set(existing.flatMap(identityKeys))
        var bySong: [String: [MusicTrack]] = [:]
        for track in existing { bySong[songKey(track), default: []].append(track) }
        var unique: [MusicTrack] = []
        for track in tracks {
            let keys = identityKeys(track)
            if !keys.isDisjoint(with: seen) { continue }
            if bySong[songKey(track), default: []].contains(where: { MusicMatching.sameRecording($0, track) != nil }) {
                seen.formUnion(keys)
                continue
            }
            unique.append(track)
            seen.formUnion(keys)
            bySong[songKey(track), default: []].append(track)
        }
        return unique
    }

    /// A new playlist at the top. A blank name becomes `fallback`, numbered when that name is taken.
    @discardableResult public func create(name: String, fallback: String, tracks: [MusicTrack] = [], at date: Date = Date(),
                                          importedFrom: String? = nil) -> MusicPlaylist {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only the same entry twice: an imported list keeps every song it came with.
        var seen = Set<String>()
        let unique = tracks.filter { seen.insert($0.id).inserted }
        let stamp = Self.stamp(date)
        let playlist = MusicPlaylist(name: typed.isEmpty ? unused(fallback) : typed, tracks: unique,
                                     added: Dictionary(unique.map { ($0.id, stamp) }, uniquingKeysWith: { first, _ in first }),
                                     importedFrom: importedFrom)
        playlists.insert(playlist, at: 0)
        changed()
        return playlist
    }

    /// Adds the songs not already in the playlist, on top (#7862: the newest first, as the listener expects; it was the
    /// end before), noting when (#6236). Songs added together keep their order among themselves. Returns how many were
    /// added.
    @discardableResult public func add(_ tracks: [MusicTrack], to id: String, at date: Date = Date()) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        let stamp = Self.stamp(date)
        let new = Self.unique(tracks, excluding: playlists[index].tracks)
        guard !new.isEmpty else { return 0 }
        playlists[index].tracks.insert(contentsOf: new, at: 0)
        for track in new { playlists[index].added[track.id] = stamp }
        changed()
        return new.count
    }

    /// Moves these songs (by ID) of the playlist to `offset`, a place in its order as it was (0 is the top, the song
    /// count the end), keeping their order among themselves (#7862): Move to Top and Move to Bottom. Returns whether the
    /// order changed.
    @discardableResult public func move(_ songs: Set<String>, in id: String, toOffset offset: Int) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        let tracks = playlists[index].tracks
        let offset = min(max(offset, 0), tracks.count)
        let moving = tracks.filter { songs.contains($0.id) }
        let before = tracks[..<offset].filter { !songs.contains($0.id) }
        let after = tracks[offset...].filter { !songs.contains($0.id) }
        return arrange(id, as: (before + moving + after).map(\.id))
    }

    /// Puts the playlist's songs in this order (#7862), as the listener arranged them by hand. Songs it doesn't name (one
    /// added on another device meanwhile) stay on top, as new songs go; IDs the playlist doesn't hold are passed over.
    /// Returns whether the order changed.
    @discardableResult public func arrange(_ id: String, as songs: [String]) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        let tracks = playlists[index].tracks
        let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let named = songs.compactMap { song in seen.insert(song).inserted ? byID[song] : nil }
        let arranged = tracks.filter { !seen.contains($0.id) } + named
        guard arranged.map(\.id) != tracks.map(\.id) else { return false }
        playlists[index].tracks = arranged
        changed()
        return true
    }

    public func remove(_ track: MusicTrack, from id: String) { remove([track.id], from: id) }

    /// Takes these songs (by ID) out of the playlist at once, as several picked in its edit mode (#2022).
    /// Returns how many left.
    @discardableResult public func remove(_ ids: Set<String>, from id: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        let before = playlists[index].tracks.count
        playlists[index].tracks.removeAll { ids.contains($0.id) }
        for id in ids { playlists[index].added[id] = nil }
        let removed = before - playlists[index].tracks.count
        if removed > 0 { changed() }
        return removed
    }

    /// Moves songs from one playlist to another (#2022): added on top of the other (once, #7862), and gone from this one.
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
        if orders.removeValue(forKey: id) != nil { saveOrders() }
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
        if save() { onChange?() }
    }

    /// Whether the list was saved. Never an empty list over a damaged one: that would finish the loss the
    /// set-aside copy was kept from, and sync the empty list to the listener's other devices. A list with
    /// something in it saves as usual; deleting the last playlist on a readable list was never damaged, so
    /// that empty list saves (and syncs) too.
    @discardableResult fileprivate func save() -> Bool {
        guard !listWasDamaged || !playlists.isEmpty else { return false }
        Storage.save(playlists, to: defaults, compressed: compresses)
        if !playlists.isEmpty { listWasDamaged = false }
        return true
    }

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

        /// The playlists, the saved bytes that couldn't be decoded (to set aside), and whether an empty list
        /// must not be saved over them: it must not when nothing readable replaced the damaged bytes, nor
        /// when the readable copy beside them is itself empty.
        static func load(_ defaults: UserDefaults) -> (playlists: [MusicPlaylist], damaged: [(name: String, data: Data)], blocked: Bool) {
            var damaged: [(name: String, data: Data)] = []
            if let packed = defaults.data(forKey: compressedKey), !packed.isEmpty {
                if let data = try? (packed as NSData).decompressed(using: .lzfse) as Data,
                   let saved = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
                    return (saved, [], false)
                }
                damaged.append((name: "musicPlaylists-compressed", data: packed))
            }
            guard let data = defaults.data(forKey: storageKey) else { return ([], damaged, !damaged.isEmpty) }
            if let saved = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
                return (saved, damaged, saved.isEmpty && !damaged.isEmpty)
            }
            if !data.isEmpty { damaged.append((name: "musicPlaylists-list", data: data)) }
            return ([], damaged, !damaged.isEmpty)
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
    /// When the songs were added (#6236), with `tracks`. Absent from devices before dates were kept, which ignore it.
    public var added: [String: Date]?
    /// The link it was imported from (#6234). Absent from devices before links were kept, which ignore it.
    public var importedFrom: String?

    public init(name: String, created: Date, tracks: [MusicTrack]?, added: [String: Date]? = nil, importedFrom: String? = nil) {
        self.name = name; self.created = created; self.tracks = tracks; self.added = added; self.importedFrom = importedFrom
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
            var added: [String: Date]?
            if !playlist.songsElsewhere {
                let copies = playlist.tracks.map(\.syncCopy)
                let dates = playlist.added.isEmpty ? nil : playlist.added
                let size = ((try? encoder.encode(copies).count) ?? Int.max) + (dates.map { (try? encoder.encode($0).count) ?? 0 } ?? 0)
                if size <= left { tracks = copies; added = dates; left -= size }
            }
            values[playlist.id] = MusicPlaylistSync(name: playlist.name, created: playlist.created, tracks: tracks, added: added,
                                                     importedFrom: playlist.importedFrom)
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
                                     songsElsewhere: value.tracks == nil, added: value.tracks == nil ? [:] : value.added ?? [:], importedFrom: value.importedFrom)
            }
            playlist.name = value.name
            playlist.created = value.created
            playlist.importedFrom = value.importedFrom ?? playlist.importedFrom
            if let tracks = value.tracks {
                // The dates that came, over the ones kept here (a device before dates sends none), for the songs it holds.
                let ids = Set(tracks.map(\.id))
                playlist.added = playlist.added.merging(value.added ?? [:]) { _, synced in synced }.filter { ids.contains($0.key) }
                playlist.tracks = tracks; playlist.songsElsewhere = false
            }
            return playlist
        }
        let kept = Set(merged.map(\.id))
        for playlist in playlists where !kept.contains(playlist.id) { MusicPlaylistArtwork.remove(id: playlist.id) }
        playlists = merged.sorted { ($0.created, $0.id) > ($1.created, $1.id) }
        save()
    }
}

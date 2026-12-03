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

    public init(id: String = UUID().uuidString, name: String, tracks: [MusicTrack] = [], created: Date = Date()) {
        self.id = id; self.name = name; self.tracks = tracks; self.created = created
    }
}

/// The listener's own playlists, newest first, kept in user defaults beside the favorites (and so per profile).
@MainActor @Observable public final class MusicPlaylists {
    public private(set) var playlists: [MusicPlaylist] = []
    private let defaults: UserDefaults
    private static let storageKey = "musicPlaylists"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey), let saved = try? JSONDecoder().decode([MusicPlaylist].self, from: data) {
            playlists = saved
        }
    }

    public func playlist(_ id: String) -> MusicPlaylist? { playlists.first { $0.id == id } }

    /// A new playlist at the top. A blank name becomes `fallback`, numbered when that name is taken.
    @discardableResult public func create(name: String, fallback: String, tracks: [MusicTrack] = []) -> MusicPlaylist {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var unique: [MusicTrack] = []
        for track in tracks where !unique.contains(where: { $0.id == track.id }) { unique.append(track) }
        let playlist = MusicPlaylist(name: typed.isEmpty ? unused(fallback) : typed, tracks: unique)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    /// Adds the songs not already in the playlist, at its end. Returns how many were added.
    @discardableResult public func add(_ tracks: [MusicTrack], to id: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return 0 }
        var added = 0
        for track in tracks where !playlists[index].tracks.contains(where: { $0.id == track.id }) {
            playlists[index].tracks.append(track); added += 1
        }
        if added > 0 { save() }
        return added
    }

    public func remove(_ track: MusicTrack, from id: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].tracks.removeAll { $0.id == track.id }
        save()
    }

    /// A blank name keeps the old one.
    public func rename(_ id: String, to name: String) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = typed
        save()
    }

    public func delete(_ id: String) {
        playlists.removeAll { $0.id == id }
        MusicPlaylistArtwork.remove(id: id)
        save()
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
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(playlists) { defaults.set(data, forKey: Self.storageKey) }
    }
}
